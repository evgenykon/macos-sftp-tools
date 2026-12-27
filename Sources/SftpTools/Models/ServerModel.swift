import Foundation
import Observation

@MainActor
@Observable
final class ServerModel {
    // System sshd
    var system = SystemSSHD()
    var localIP: String?
    var localReachable: Bool?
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

    /// Status scan: system sshd, local address, and whether the listening port answers in the local network.
    func refresh() {
        guard !checking else { return }
        checking = true
        Task {
            let result = await Task.detached { () -> ScanResult in
                var scan = ScanResult()
                scan.system = SSHDProbe.probe()
                scan.localIP = NetworkInfo.localIP()
                scan.localReachable = nil
                if let ip = scan.localIP, let port = scan.system.listenPorts.first {
                    scan.localReachable = NetworkInfo.localTCPCheck(host: ip, port: port)
                }
                return scan
            }.value

            self.system = result.system
            self.localIP = result.localIP
            self.localReachable = result.localReachable
            self.lastChecked = Date()
            self.checking = false
            let ports = self.system.listenPorts.map(String.init).joined(separator: ",")
            self.log.append("Проверка: sshd \(self.system.installed ? "есть" : "нет"), Remote Login \(self.system.remoteLoginEnabled ? "вкл" : "выкл"), порты \(ports.isEmpty ? "—" : ports)")
            if let ip = self.localIP {
                self.log.append("Локальный IP \(ip)" + (self.localReachable == true ? ", порт отвечает в сети" : ""))
            }
        }
    }

    /// Checks locally that the currently serving port accepts TCP connections.
    func checkPort() {
        guard !checking else { return }
        guard let ip = localIP, let port = activeListenPort else {
            localReachable = nil
            return
        }
        checking = true
        Task {
            let ok = await Task.detached { NetworkInfo.localTCPCheck(host: ip, port: port) }.value
            self.localReachable = ok
            self.checking = false
            self.log.append("Порт \(ip):\(port) " + (ok ? "отвечает" : "не отвечает"), level: ok ? .success : .error)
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
    var localIP: String?
    var localReachable: Bool?
}