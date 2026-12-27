import Foundation
import Observation

@MainActor
@Observable
final class ClientModel {
    enum AuthMode: String, CaseIterable, Identifiable {
        case password
        case key
        var id: String { rawValue }
        var title: String { self == .password ? "Пароль" : "Ключ" }
    }

    enum Phase: Equatable {
        case idle
        case connecting
        case connected
        case failed(String)

        var isConnected: Bool { self == .connected }
    }

    var host = "" { didSet { if host != oldValue { saveDefaults() } } }
    var port = "22" { didSet { if port != oldValue { saveDefaults() } } }
    var user = NSUserName() { didSet { if user != oldValue { saveDefaults() } } }
    var authMode: AuthMode = .password { didSet { if authMode != oldValue { saveDefaults() } } }
    var password = "" { didSet { if password != oldValue { savePassword() } } }
    var keyPath = "" { didSet { if keyPath != oldValue { saveDefaults() } } }
    var remoteDir = "" { didSet { if remoteDir != oldValue { saveDefaults() } } }

    var phase: Phase = .idle
    var uploading = false
    var lastUpload: String?
    var currentUploadName: String?

    let log = LogStore(name: "client")

    /// Snapshots and selftests turn persistence off so they never overwrite real settings.
    var persist = true

    private var process: StreamingProcess?
    private var uploadProcess: StreamingProcess?
    private var sessionLines: [String] = []
    private var uploadQueue: [URL] = []
    private var batchTotal = 0
    private var batchDone = 0

    private enum Keys {
        static let host = "client.host"
        static let port = "client.port"
        static let user = "client.user"
        static let authMode = "client.authMode"
        static let keyPath = "client.keyPath"
        static let remoteDir = "client.remoteDir"
    }

    init() {
        // With @Observable, didSet fires even for assignments inside init, and saveDefaults() writes
        // every field — so persistence must be muted until all fields have been loaded.
        persist = false
        defer { persist = true }
        let defaults = UserDefaults.standard
        host = defaults.string(forKey: Keys.host) ?? ""
        port = defaults.string(forKey: Keys.port) ?? "22"
        user = defaults.string(forKey: Keys.user) ?? NSUserName()
        authMode = AuthMode(rawValue: defaults.string(forKey: Keys.authMode) ?? "") ?? .password
        keyPath = defaults.string(forKey: Keys.keyPath) ?? ""
        remoteDir = defaults.string(forKey: Keys.remoteDir) ?? ""
        password = Self.loadPassword()
        if ProcessInfo.processInfo.environment["SFTPTOOLS_SUPPRESS_INIT_LOG"] == nil {
            AppPaths.log("[client] init: host=\(host.isEmpty ? "—" : host) port=\(port) user=\(user.isEmpty ? "—" : user) auth=\(authMode.rawValue) pw=\(password.isEmpty ? "нет" : "есть") dir=\(remoteDir.isEmpty ? "—" : remoteDir)")
        }
    }

    /// The password is kept in a 0600 file next to the app's other data.
    private static func loadPassword() -> String {
        guard let data = try? Data(contentsOf: AppPaths.credentials),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return "" }
        return json["password"] ?? ""
    }

    private func savePassword() {
        guard persist else { return }
        let json: [String: String] = ["password": password]
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: AppPaths.credentials.path) {
            fm.createFile(atPath: AppPaths.credentials.path, contents: data, attributes: [.posixPermissions: 0o600])
        } else {
            try? data.write(to: AppPaths.credentials, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: AppPaths.credentials.path)
        }
    }

    func saveDefaults() {
        guard persist else { return }
        let defaults = UserDefaults.standard
        defaults.set(host, forKey: Keys.host)
        defaults.set(port, forKey: Keys.port)
        defaults.set(user, forKey: Keys.user)
        defaults.set(authMode.rawValue, forKey: Keys.authMode)
        defaults.set(keyPath, forKey: Keys.keyPath)
        defaults.set(remoteDir, forKey: Keys.remoteDir)
    }

    // MARK: Auth / arguments

    private struct AuthContext {
        var args: [String]
        var env: [String: String]
    }

    private func authContext() -> AuthContext? {
        var args: [String] = [
            "-o", "ConnectTimeout=10",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "UserKnownHostsFile=\(AppPaths.knownHosts.path)",
            "-o", "LogLevel=ERROR"
        ]
        var env: [String: String] = [:]
        switch authMode {
        case .password:
            args += [
                "-o", "PreferredAuthentications=password,keyboard-interactive",
                "-o", "PubkeyAuthentication=no",
                "-o", "NumberOfPasswordPrompts=1",
                "-o", "BatchMode=no"
            ]
            env["SSH_ASKPASS"] = AppPaths.ensureAskpass().path
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["SFTP_PASSWORD"] = password
            env["DISPLAY"] = ":0"
        case .key:
            args += [
                "-o", "PreferredAuthentications=publickey",
                "-o", "BatchMode=yes",
                "-o", "IdentitiesOnly=yes",
                "-i", keyPath
            ]
        }
        return AuthContext(args: args, env: env)
    }

    private func validate() -> (host: String, port: Int, user: String)? {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let u = user.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else {
            log.append("Укажите адрес сервера", level: .error)
            return nil
        }
        guard let p = Int(port.trimmingCharacters(in: .whitespaces)), p > 0, p <= 65535 else {
            log.append("Некорректный порт", level: .error)
            return nil
        }
        guard !u.isEmpty else {
            log.append("Укажите имя пользователя", level: .error)
            return nil
        }
        switch authMode {
        case .password:
            guard !password.isEmpty else {
                log.append("Введите пароль", level: .error)
                return nil
            }
        case .key:
            guard !keyPath.isEmpty, FileManager.default.fileExists(atPath: keyPath) else {
                log.append("Укажите существующий файл ключа", level: .error)
                return nil
            }
        }
        return (h, p, u)
    }

    // MARK: Connect

    func connect() {
        guard phase != .connecting else { return }
        guard let target = validate(), let auth = authContext() else { return }
        saveDefaults()
        phase = .connecting
        sessionLines.removeAll()
        log.append("Подключение к \(target.user)@\(target.host):\(target.port) …")

        let proc = StreamingProcess()
        proc.onLine = { [weak self] line in
            Task { @MainActor in
                guard let self else { return }
                let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { return }
                self.sessionLines.append(clean)
                if self.sessionLines.count > 40 { self.sessionLines.removeFirst() }
                if !clean.hasPrefix("sftp>") {
                    self.log.append(clean, level: .raw)
                }
            }
        }
        proc.onExit = { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                self.process = nil
                if status == 0 {
                    self.phase = .connected
                    let dir = self.remoteDir.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.log.append("Подключено: \(target.user)@\(target.host):\(target.port)" + (dir.isEmpty ? "" : ", папка \(dir)"), level: .success)
                } else {
                    let message = self.sessionLines.last { !$0.hasPrefix("sftp>") } ?? "код \(status)"
                    self.phase = .failed(message)
                    self.log.append("Не удалось подключиться: \(message)", level: .error)
                }
            }
        }

        process = proc
        let commands = "pwd\nls\nbye\n"
        let args = ["-P", String(target.port)] + auth.args + ["\(target.user)@\(target.host)"]
        do {
            try proc.start("/usr/bin/sftp", args, env: auth.env, stdinString: commands)
        } catch {
            process = nil
            phase = .failed(error.localizedDescription)
            log.append("Не удалось запустить sftp: \(error.localizedDescription)", level: .error)
        }
    }

    func disconnect() {
        uploadProcess?.terminate()
        uploadProcess = nil
        uploading = false
        process?.terminate()
        process = nil
        if phase.isConnected || phase == .connecting {
            log.append("Отключено")
        }
        phase = .idle
    }

    // MARK: Upload via drop zone

    private func escape(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func remotePath(for name: String) -> String {
        let dir = remoteDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if dir.isEmpty || dir == "/" { return "/" + name }
        return (dir.hasSuffix("/") ? dir : dir + "/") + name
    }

    func upload(_ url: URL) {
        upload([url])
    }

    /// Queues one or more dropped files; they are uploaded one after another.
    func upload(_ urls: [URL]) {
        guard phase.isConnected else {
            log.append("Сначала подключитесь к серверу", level: .error)
            return
        }
        guard validate() != nil, authContext() != nil else { return }
        var accepted: [URL] = []
        for url in urls {
            guard FileManager.default.fileExists(atPath: url.path) else {
                log.append("Файл не найден: \(url.path)", level: .error)
                continue
            }
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            if isDirectory.boolValue {
                log.append("Папки не поддерживаются — перетащите файлы: \(url.lastPathComponent)", level: .error)
                continue
            }
            accepted.append(url)
        }
        guard !accepted.isEmpty else { return }
        if !uploading { batchDone = 0; batchTotal = accepted.count }
        else { batchTotal += accepted.count }
        uploadQueue.append(contentsOf: accepted)
        if !uploading { startNextUpload() }
        else { log.append("В очереди на загрузку: \(uploadQueue.count + 1)") }
    }

    private func startNextUpload() {
        guard !uploadQueue.isEmpty else {
            uploading = false
            currentUploadName = nil
            return
        }
        guard phase.isConnected, let target = validate(), let auth = authContext() else {
            uploadQueue.removeAll()
            uploading = false
            currentUploadName = nil
            return
        }
        let url = uploadQueue.removeFirst()
        currentUploadName = url.lastPathComponent
        let destination = remotePath(for: url.lastPathComponent)
        let script = "put \"\(escape(url.path))\" \"\(escape(destination))\"\nbye\n"
        log.append("Загрузка: \(url.lastPathComponent) → \(destination)")

        uploading = true
        let failure = ValueBox<String?>(nil)
        let proc = StreamingProcess()
        proc.onLine = { [weak self] line in
            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            if clean.contains("No such file") || clean.contains("not found") || clean.contains("Permission denied")
                || clean.contains("Failure") || clean.contains("Couldn't") || clean.contains("remote open") {
                failure.set(clean)
            }
            Task { @MainActor in
                guard let self else { return }
                if clean.contains("No such file") || clean.contains("not found") || clean.contains("Permission denied")
                    || clean.contains("Failure") || clean.contains("Couldn't") || clean.contains("remote open") {
                    self.log.append(clean, level: .error)
                } else if clean.hasPrefix("sftp>") || clean.allSatisfy({ $0.isNumber || $0 == "%" || $0 == "." || $0 == " " }) {
                    // prompt / progress noise — skip
                } else {
                    self.log.append(clean, level: .raw)
                }
            }
        }
        proc.onExit = { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                self.uploadProcess = nil
                self.batchDone += 1
                if status == 0 && failure.get == nil {
                    self.lastUpload = url.lastPathComponent
                    self.log.append("Файл загружен: \(url.lastPathComponent) → \(destination)", level: .success)
                } else {
                    let message = failure.get ?? "код \(status)"
                    self.log.append("Загрузка не удалась: \(message)", level: .error)
                }
                if self.batchDone >= self.batchTotal && self.uploadQueue.isEmpty {
                    if self.batchTotal > 1 {
                        self.log.append("Загрузка завершена: \(self.batchDone) файл(ов)", level: .success)
                    }
                }
                if self.uploadQueue.isEmpty {
                    self.uploading = false
                    self.currentUploadName = nil
                } else {
                    self.startNextUpload()
                }
            }
        }
        uploadProcess = proc
        let args = ["-P", String(target.port)] + auth.args + ["\(target.user)@\(target.host)"]
        do {
            try proc.start("/usr/bin/sftp", args, env: auth.env, stdinString: script)
        } catch {
            uploading = false
            uploadProcess = nil
            uploadQueue.removeAll()
            currentUploadName = nil
            log.append("Не удалось запустить sftp: \(error.localizedDescription)", level: .error)
        }
    }

    var uploadQueueIsEmpty: Bool { uploadQueue.isEmpty }

    /// Drop-zone status text.
    var dropHint: String {
        let dir = remoteDir.trimmingCharacters(in: .whitespaces).isEmpty ? "/" : remoteDir
        guard phase.isConnected else { return "Сначала подключитесь к серверу" }
        if uploading {
            let total = max(batchTotal, 1)
            let index = min(batchDone + 1, total)
            let name = currentUploadName ?? ""
            let queued = uploadQueue.count
            let tail = queued > 0 ? ", в очереди ещё \(queued)" : ""
            return total > 1 ? "Загрузка \(index) из \(total): \(name)\(tail)" : "Загрузка: \(name)\(tail)"
        }
        if let last = lastUpload {
            return "Перетащите файлы сюда — загрузятся в \(dir). Последний: \(last)"
        }
        return "Перетащите один или несколько файлов — загрузятся в \(dir)"
    }
}