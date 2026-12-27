import Foundation
import Darwin

/// Local network facts only — call from background tasks. No external services, no router access.
enum NetworkInfo {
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

    /// Address of this Mac in the local network.
    static func localIP() -> String? {
        guard let iface = defaultInterface() else { return nil }
        let r = Shell.run("/usr/sbin/ipconfig", ["getifaddr", iface])
        let ip = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidIPv4(ip) ? ip : nil
    }

    static func isValidIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let n = Int(part), n >= 0, n <= 255, !part.isEmpty else { return false }
            return true
        }
    }

    /// TCP reachability inside the local network (plain socket connect, nothing leaves the LAN).
    static func localTCPCheck(host: String, port: Int, timeout: TimeInterval = 2) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        inet_pton(AF_INET, host, &addr.sin_addr)
        let result = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }
}
