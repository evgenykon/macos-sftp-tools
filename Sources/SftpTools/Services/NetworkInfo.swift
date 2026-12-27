import Foundation
import Darwin

/// Network lookups that shell out to system tools — call from background tasks.
enum NetworkInfo {
    /// Public address as seen from the internet.
    static func publicIP() -> String? {
        for url in ["https://api.ipify.org", "https://ifconfig.me/ip"] {
            let r = Shell.run("/usr/bin/curl", ["-4", "-sS", "-m", "6", url])
            let ip = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if r.ok, let first = ip.split(whereSeparator: \.isNewline).first.map(String.init),
               isValidIPv4(first) {
                return first
            }
        }
        return nil
    }

    /// Interface that carries the default route (en0, en1, …).
    static func defaultInterface() -> String? {
        let r = Shell.run("/sbin/route", ["-n", "get", "default"])
        for line in r.stdout.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("interface:") {
                return text.replacingOccurrences(of: "interface:", with: "")
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    static func localIP() -> String? {
        guard let iface = defaultInterface() else { return nil }
        let r = Shell.run("/usr/sbin/ipconfig", ["getifaddr", iface])
        let ip = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidIPv4(ip) ? ip : nil
    }

    static func defaultGateway() -> String? {
        let r = Shell.run("/sbin/route", ["-n", "get", "default"])
        for line in r.stdout.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("gateway:") {
                let gw = text.replacingOccurrences(of: "gateway:", with: "")
                    .trimmingCharacters(in: .whitespaces)
                return isValidIPv4(gw) ? gw : nil
            }
        }
        return nil
    }

    static func isValidIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let n = Int(part), n >= 0, n <= 255, !part.isEmpty else { return false }
            return true
        }
    }

    /// Is <ip>:<port> reachable from the outside? Asks check-host.net nodes to open a TCP connection.
    static func externalTCPCheck(host: String, port: Int) -> ExternalCheck {
        let headers = ["-H", "Accept: application/json", "-H", "User-Agent: SftpTools/1.0"]
        // check-host.net occasionally throttles: retry the submit a couple of times.
        var requestID: String?
        for attempt in 0..<3 {
            let request = Shell.run(
                "/usr/bin/curl",
                ["-sS", "-m", "12"] + headers + ["https://check-host.net/check-tcp?host=\(host):\(port)&max_nodes=3"]
            )
            if request.ok,
               let requestData = request.stdout.data(using: .utf8),
               let requestJSON = try? JSONSerialization.jsonObject(with: requestData) as? [String: Any],
               let id = requestJSON["request_id"] as? String {
                requestID = id
                break
            }
            if attempt < 2 { Thread.sleep(forTimeInterval: 1.5) }
        }
        guard let requestID else {
            return .unknown("сервис проверки недоступен")
        }

        var lastNodes: [String: Any] = [:]
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 1.5)
            let poll = Shell.run(
                "/usr/bin/curl",
                ["-sS", "-m", "10"] + headers + ["https://check-host.net/check-result/\(requestID)"]
            )
            guard poll.ok,
                  let data = poll.stdout.data(using: .utf8),
                  let nodes = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  !nodes.isEmpty else { continue }
            lastNodes = nodes
            var openTimes: [Double] = []
            var errors: [String] = []
            var pending = false
            for (_, value) in nodes {
                guard let entries = value as? [[String: Any]] else { pending = true; continue }
                for entry in entries {
                    if let time = entry["time"] as? Double {
                        openTimes.append(time)
                    } else if let error = entry["error"] as? String {
                        errors.append(error)
                    }
                }
            }
            if let best = openTimes.min() {
                return .open(String(format: "%.0f мс", best * 1000))
            }
            if !pending && !errors.isEmpty {
                return .closed(errors.first ?? "порт закрыт")
            }
        }
        if lastNodes.isEmpty { return .unknown("нет ответа от сервиса проверки") }
        return .unknown("проверка не завершилась")
    }
}

enum ExternalCheck: Sendable, Equatable {
    case unknown(String)
    case open(String)
    case closed(String)

    var isOpen: Bool {
        if case .open = self { return true }
        return false
    }
}
