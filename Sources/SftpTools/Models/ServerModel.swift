import Foundation
import Observation

@MainActor
@Observable
final class ServerModel {
    // System sshd
    var system = SystemSSHD()
    var publicIP: String?
    var localIP: String?
    var external: ExternalCheck = .unknown("не проверено")
    var checking = false
    var lastChecked: Date?

    // Own sshd
    let own: OwnSSHD
    var ownPort = "2222"
    var savingFolder: String

    let log: LogStore

    static let defaults = UserDefaults.standard
    private enum Keys {
        static let folder = "server.savingFolder"
        static let ownPort = "server.ownPort"
    }

    init() {
        let log = LogStore(name: "server")
        self.log = log
        self.own = OwnSSHD(log: log)
        let saved = Self.defaults.string(forKey: Keys.folder)
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory()
        self.savingFolder = (saved?.isEmpty == false ? saved! : downloads)
        self.ownPort = Self.defaults.string(forKey: Keys.ownPort) ?? "2222"
    }

    func saveDefaults() {
        Self.defaults.set(savingFolder, forKey: Keys.folder)
        Self.defaults.set(ownPort, forKey: Keys.ownPort)
    }

    /// Port this Mac currently serves SFTP on (own sshd first, then the system one).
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

    /// Status scan: system sshd, public/local address, external reachability of the listening port.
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
                if let ip = scan.publicIP, let port = scan.system.listenPorts.first {
                    scan.external = NetworkInfo.externalTCPCheck(host: ip, port: port)
                } else {
                    scan.external = .closed("сервер не запущен")
                }
                return scan
            }.value

            self.system = result.system
            self.publicIP = result.publicIP
            self.localIP = result.localIP
            self.external = result.external
            self.lastChecked = Date()
            self.checking = false
            let ports = self.system.listenPorts.map(String.init).joined(separator: ",")
            self.log.append("Проверка: sshd \(self.system.installed ? "есть" : "нет"), Remote Login \(self.system.remoteLoginEnabled ? "вкл" : "выкл"), порты \(ports.isEmpty ? "—" : ports)")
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

    /// External reachability probe of whatever port is serving SFTP right now.
    func checkExternal() {
        guard !checking else { return }
        guard let ip = publicIP else {
            external = .unknown("не удалось определить публичный IP")
            return
        }
        guard let port = activeListenPort else {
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
    var external: ExternalCheck = .unknown("не проверено")
}
