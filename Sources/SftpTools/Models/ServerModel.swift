import Foundation
import Observation

@MainActor
@Observable
final class ServerModel {
    enum ForwardTarget: String, CaseIterable, Identifiable {
        case system
        case own
        var id: String { rawValue }
    }

    // System sshd
    var system = SystemSSHD()
    var publicIP: String?
    var routerWANIP: String?
    var localIP: String?
    var external: ExternalCheck = .unknown("не проверено")
    var checking = false
    var lastChecked: Date?

    // Own sshd
    let own: OwnSSHD
    var ownPort = "2222"
    var savingFolder: String

    // Port forwarding
    var externalPort = "2222"
    var forwardTarget: ForwardTarget = .system
    var mappingStatus: String?
    var mappingOK = false
    var mappingBusy = false

    let log: LogStore
    private var device: UPnPDevice?

    static let defaults = UserDefaults.standard
    private enum Keys {
        static let folder = "server.savingFolder"
        static let ownPort = "server.ownPort"
        static let externalPort = "server.externalPort"
        static let forwardTarget = "server.forwardTarget"
    }

    init() {
        let log = LogStore(name: "server")
        self.log = log
        self.own = OwnSSHD(log: log)
        let saved = Self.defaults.string(forKey: Keys.folder)
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory()
        self.savingFolder = (saved?.isEmpty == false ? saved! : downloads)
        self.ownPort = Self.defaults.string(forKey: Keys.ownPort) ?? "2222"
        self.externalPort = Self.defaults.string(forKey: Keys.externalPort) ?? "2222"
        self.forwardTarget = ForwardTarget(rawValue: Self.defaults.string(forKey: Keys.forwardTarget) ?? "") ?? .system
    }

    func saveDefaults() {
        Self.defaults.set(savingFolder, forKey: Keys.folder)
        Self.defaults.set(ownPort, forKey: Keys.ownPort)
        Self.defaults.set(externalPort, forKey: Keys.externalPort)
        Self.defaults.set(forwardTarget.rawValue, forKey: Keys.forwardTarget)
    }

    var targetPort: Int? {
        switch forwardTarget {
        case .system: return system.listenPorts.first ?? 22
        case .own: return Int(ownPort.trimmingCharacters(in: .whitespaces)) ?? own.port
        }
    }

    var activeListenPort: Int? {
        if let own = own.port { return own }
        return system.listenPorts.first
    }

    var isOnline: Bool { activeListenPort != nil }

    var sshUser: String { NSUserName() }

    var authorizedKeysPath: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".ssh/authorized_keys")
    }

    var authorizedKeysCount: Int {
        guard let text = try? String(contentsOfFile: authorizedKeysPath, encoding: .utf8) else { return 0 }
        return text.split(whereSeparator: \.isNewline)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("#") }
            .count
    }

    // MARK: Actions

    /// Full status scan: system sshd, public/CGNAT addresses, UPnP router info, external reachability.
    func refresh() {
        guard !checking else { return }
        checking = true
        external = .unknown("проверяется…")
        Task {
            let result = await Task.detached { () -> ScanResult in
                var scan = ScanResult()
                scan.system = SSHDProbe.probe()
                scan.publicIP = NetworkInfo.publicIP()
                scan.localIP = NetworkInfo.localIP()
                if case .success(let device) = UPnP.discover() {
                    scan.device = device
                    scan.routerWANIP = UPnP.externalIP(device: device)
                }
                if let ip = scan.publicIP, scan.system.online {
                    let listenPort = scan.system.listenPorts.first ?? 22
                    scan.external = NetworkInfo.externalTCPCheck(host: ip, port: listenPort)
                } else {
                    scan.external = .closed("сервер не запущен")
                }
                return scan
            }.value

            self.system = result.system
            self.publicIP = result.publicIP
            self.localIP = result.localIP
            self.routerWANIP = result.routerWANIP
            self.device = result.device
            self.external = result.external
            self.lastChecked = Date()
            self.checking = false
            self.log.append("Проверка: sshd \(self.system.installed ? "есть" : "нет"), Remote Login \(self.system.remoteLoginEnabled ? "вкл" : "выкл"), порты \(self.system.listenPorts.map(String.init).joined(separator: ",").isEmpty ? "—" : self.system.listenPorts.map(String.init).joined(separator: ","))")
            if let ip = self.publicIP {
                let ext: String
                switch self.external {
                case .open(let detail): ext = "доступен снаружи (\(detail))"
                case .closed(let detail): ext = "недоступен снаружи (\(detail))"
                case .unknown(let detail): ext = "неизвестно (\(detail))"
                }
                self.log.append("Публичный IP \(ip) — \(ext)")
            }
        }
    }

    /// Only the external reachability probe for the currently selected target port.
    func checkExternal() {
        guard !checking else { return }
        guard let ip = publicIP else {
            external = .unknown("не удалось определить публичный IP")
            return
        }
        guard let port = targetPort, isOnline else {
            external = .closed("сервер не запущен")
            return
        }
        checking = true
        external = .unknown("проверяется…")
        Task {
            let result = await Task.detached { NetworkInfo.externalTCPCheck(host: ip, port: port) }.value
            self.external = result
            self.checking = false
            switch result {
            case .open(let detail): self.log.append("Снаружи \(ip):\(port) — доступен (\(detail))", level: .success)
            case .closed(let detail): self.log.append("Снаружи \(ip):\(port) — недоступен (\(detail))", level: .error)
            case .unknown(let detail): self.log.append("Проверка \(ip):\(port) не удалась: \(detail)", level: .error)
            }
        }
    }

    /// Opens a port on the router (UPnP IGD) pointing at the local sshd.
    func openPort() {
        guard !mappingBusy else { return }
        guard let extPort = Int(externalPort.trimmingCharacters(in: .whitespaces)), extPort > 0, extPort <= 65535 else {
            mappingOK = false
            mappingStatus = "Некорректный внешний порт"
            return
        }
        guard let internalPort = targetPort else {
            mappingOK = false
            mappingStatus = "Не выбран целевой сервер"
            return
        }
        guard let clientIP = localIP ?? NetworkInfo.localIP() else {
            mappingOK = false
            mappingStatus = "Не удалось определить локальный IP"
            return
        }
        saveDefaults()
        mappingBusy = true
        mappingStatus = "Проброс \(extPort) → \(clientIP):\(internalPort) через UPnP…"

        let existingDevice = device
        Task {
            let outcome = await Task.detached { () -> (Bool, String, UPnPDevice?) in
                let device: UPnPDevice
                if let existing = existingDevice {
                    device = existing
                } else {
                    switch UPnP.discover() {
                    case .success(let found): device = found
                    case .failure(let error): return (false, error.message, nil)
                    }
                }
                switch UPnP.addPortMapping(device: device, externalPort: extPort, internalPort: internalPort, internalClient: clientIP) {
                case .success:
                    return (true, "Проброс создан: \(extPort) → \(clientIP):\(internalPort)", device)
                case .failure(let error):
                    return (false, error.message, device)
                }
            }.value

            self.device = outcome.2 ?? self.device
            self.mappingOK = outcome.0
            self.mappingStatus = outcome.1
            self.mappingBusy = false
            self.log.append(outcome.1, level: outcome.0 ? .success : .error)
            if outcome.0 { self.checkExternal() }
        }
    }

    func closePort() {
        guard !mappingBusy else { return }
        guard let extPort = Int(externalPort.trimmingCharacters(in: .whitespaces)), extPort > 0 else { return }
        mappingBusy = true
        mappingStatus = "Удаление проброса…"
        let existingDevice = device
        Task {
            let outcome = await Task.detached { () -> (Bool, String, UPnPDevice?) in
                let device: UPnPDevice
                if let existing = existingDevice {
                    device = existing
                } else {
                    switch UPnP.discover() {
                    case .success(let found): device = found
                    case .failure(let error): return (false, error.message, nil)
                    }
                }
                switch UPnP.deletePortMapping(device: device, externalPort: extPort) {
                case .success: return (true, "Проброс порта \(extPort) удалён", device)
                case .failure(let error): return (false, error.message, device)
                }
            }.value
            self.device = outcome.2 ?? self.device
            self.mappingOK = outcome.0
            self.mappingStatus = outcome.1
            self.mappingBusy = false
            self.log.append(outcome.1, level: outcome.0 ? .info : .error)
        }
    }

    func startOwnServer() {
        saveDefaults()
        let port = Int(ownPort.trimmingCharacters(in: .whitespaces)) ?? 0
        own.start(port: port, folder: savingFolder, user: sshUser)
    }

    func stopOwnServer() {
        own.stop()
    }

    func stopAll() {
        own.stop()
    }

    /// Appends a public key line to ~/.ssh/authorized_keys (creating file/dir if needed).
    func addAuthorizedKey(_ keyText: String) -> String? {
        let trimmed = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Пустой ключ" }
        let path = authorizedKeysPath
        let fm = FileManager.default
        let dir = (path as NSString).deletingLastPathComponent
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let existing = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        if existing.contains(trimmed) { return nil }
        let separator = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
        let updated = existing + separator + trimmed + "\n"
        do {
            try updated.write(toFile: path, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir)
            log.append("Публичный ключ добавлен в authorized_keys", level: .success)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

private struct ScanResult: Sendable {
    var system = SystemSSHD()
    var publicIP: String?
    var localIP: String?
    var routerWANIP: String?
    var device: UPnPDevice?
    var external: ExternalCheck = .unknown("не проверено")
}