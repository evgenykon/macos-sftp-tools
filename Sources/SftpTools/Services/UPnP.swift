import Foundation
import Darwin

/// Minimal UPnP IGD client: SSDP discovery + WANIPConnection SOAP calls (AddPortMapping / DeletePortMapping).
/// Works with any router exposing IGD (Keenetic, most home routers); no external dependencies.
struct UPnPDevice: Sendable {
    let location: String
    let controlURL: URL
    let serviceType: String
}

struct UPnPError: Error {
    let message: String
}

enum UPnP {
    // MARK: SSDP

    private static func ssdpSearch(st: String, timeout: TimeInterval) -> [String] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(1900).bigEndian
        addr.sin_addr.s_addr = inet_addr("239.255.255.250")

        let message = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: \(st)\r\n\r\n"
        let bytes = Array(message.utf8)
        let sent = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                sendto(fd, bytes, bytes.count, 0, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard sent > 0 else { return [] }

        var locations: [String] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            var from = sockaddr_in()
            var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    recvfrom(fd, &buffer, buffer.count, 0, sockPtr, &fromLen)
                }
            }
            if n <= 0 { break }
            let text = String(decoding: buffer[0..<n], as: UTF8.self)
            if let location = headerValue("LOCATION", in: text), !locations.contains(location) {
                locations.append(location)
            }
        }
        return locations
    }

    private static func headerValue(_ name: String, in response: String) -> String? {
        for line in response.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).uppercased() == name {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    // MARK: Description

    private static func firstTag(_ tag: String, in xml: String) -> String? {
        guard let start = xml.range(of: "<\(tag)>"),
              let end = xml.range(of: "</\(tag)>", range: start.upperBound..<xml.endIndex) else { return nil }
        return String(xml[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Finds an IGD exposing WANIPConnection (v1 or v2) or WANPPPConnection.
    static func discover() -> Result<UPnPDevice, UPnPError> {
        let locations = ssdpSearch(st: "urn:schemas-upnp-org:device:InternetGatewayDevice:1", timeout: 3)
            + ssdpSearch(st: "urn:schemas-upnp-org:device:InternetGatewayDevice:2", timeout: 2)
        guard !locations.isEmpty else {
            return .failure(UPnPError(message: "UPnP-роутер не найден (UPnP выключен или сеть без IGD)"))
        }

        for location in locations {
            let response = Shell.run("/usr/bin/curl", ["-sS", "-m", "6", location])
            guard response.ok else { continue }
            let xml = response.stdout

            var services: [(type: String, control: String)] = []
            var cursor = xml.startIndex
            while let open = xml.range(of: "<service>", range: cursor..<xml.endIndex),
                  let close = xml.range(of: "</service>", range: open.upperBound..<xml.endIndex) {
                let block = String(xml[open.upperBound..<close.lowerBound])
                let type = firstTag("serviceType", in: block) ?? ""
                let control = firstTag("controlURL", in: block) ?? ""
                if type.contains("WANIPConnection") || type.contains("WANPPPConnection") {
                    services.append((type, control))
                }
                cursor = close.upperBound
            }
            guard let service = services.first else { continue }
            // Prefer WANIPConnection over PPP when both exist.
            let chosen = services.first(where: { $0.type.contains("WANIPConnection") }) ?? service
            let base = baseURL(from: location)
            let control = chosen.control.hasPrefix("http")
                ? chosen.control
                : base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + chosen.control.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let url = URL(string: control) else { continue }
            return .success(UPnPDevice(location: location, controlURL: url, serviceType: chosen.type))
        }
        return .failure(UPnPError(message: "роутер не предоставил WANIPConnection (UPnP) сервис"))
    }

    private static func baseURL(from location: String) -> String {
        guard let url = URL(string: location),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return location }
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.string ?? location
    }

    // MARK: SOAP

    private static func soapCall(device: UPnPDevice,
                                 action: String,
                                 arguments: [(String, String)],
                                 timeout: TimeInterval = 8) -> Result<String, UPnPError> {
        let service = device.serviceType
        let args = arguments.map { "<\($0.0)>\(escapeXML($0.1))</\($0.0)>" }.joined()
        let body = """
        <?xml version="1.0"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
        <s:Body><u:\(action) xmlns:u="\(service)">\(args)</u:\(action)></s:Body>
        </s:Envelope>
        """
        let bodyURL = AppPaths.scratch.appendingPathComponent("soap-\(action).xml")
        do {
            try body.write(to: bodyURL, atomically: true, encoding: .utf8)
        } catch {
            return .failure(UPnPError(message: "не удалось записать SOAP-запрос: \(error.localizedDescription)"))
        }

        let header = "Content-Type: text/xml; charset=utf-8"
        let soapAction = "\"\(service)#\(action)\""
        let r = Shell.run(
            "/usr/bin/curl",
            ["-sS", "-m", "\(Int(timeout))", "-X", "POST",
             "-H", header, "-H", "SOAPAction: \(soapAction)",
             "--data-binary", "@\(bodyURL.path)", device.controlURL.absoluteString],
            timeout: timeout + 5
        )
        guard r.ok else {
            return .failure(UPnPError(message: "SOAP-запрос не выполнен: \(r.errorLine)"))
        }
        if let code = firstTag("errorCode", in: r.stdout) {
            return .failure(UPnPError(message: "роутер отклонил запрос: \(describe(code: code))"))
        }
        return .success(r.stdout)
    }

    private static func describe(code: String) -> String {
        switch code {
        case "718": return "порт уже проброшен на другое устройство (718)"
        case "725": return "роутер разрешает только постоянные правила (725)"
        case "728": return "на роутере нет свободных слотов проброса (728)"
        case "713": return "недопустимый параметр проброса (713)"
        case "714": return "такой проброс запрещён настройками роутера (714)"
        case "716": return "внешний порт занят (716)"
        default: return "код \(code)"
        }
    }

    private static func escapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func externalIP(device: UPnPDevice) -> String? {
        guard case .success(let xml) = soapCall(device: device, action: "GetExternalIPAddress", arguments: []) else {
            return nil
        }
        let ip = firstTag("NewExternalIPAddress", in: xml) ?? ""
        return NetworkInfo.isValidIPv4(ip) ? ip : nil
    }

    static func addPortMapping(device: UPnPDevice,
                               externalPort: Int,
                               internalPort: Int,
                               internalClient: String,
                               description: String = "SFTP Tools") -> Result<Void, UPnPError> {
        let args: [(String, String)] = [
            ("NewRemoteHost", ""),
            ("NewExternalPort", "\(externalPort)"),
            ("NewProtocol", "TCP"),
            ("NewInternalPort", "\(internalPort)"),
            ("NewInternalClient", internalClient),
            ("NewEnabled", "1"),
            ("NewPortMappingDescription", description),
            ("NewLeaseDuration", "0")
        ]
        switch soapCall(device: device, action: "AddPortMapping", arguments: args) {
        case .success:
            return .success(())
        case .failure(let error):
            return .failure(error)
        }
    }

    static func deletePortMapping(device: UPnPDevice, externalPort: Int) -> Result<Void, UPnPError> {
        let args: [(String, String)] = [
            ("NewRemoteHost", ""),
            ("NewExternalPort", "\(externalPort)"),
            ("NewProtocol", "TCP")
        ]
        switch soapCall(device: device, action: "DeletePortMapping", arguments: args) {
        case .success: return .success(())
        case .failure(let error): return .failure(error)
        }
    }
}
