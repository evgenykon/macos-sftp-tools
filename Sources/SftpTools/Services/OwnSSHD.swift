import Foundation
import Observation

/// What the system's own sshd / Remote Login looks like right now.
struct SystemSSHD: Sendable, Equatable {
    var sshdPath: String?
    var remoteLoginEnabled: Bool = false
    var listenPorts: [Int] = []

    var installed: Bool { sshdPath != nil }
    var online: Bool { installed && !listenPorts.isEmpty }
}

enum SSHDProbe {
    /// Blocking; call off the main actor.
    static func probe() -> SystemSSHD {
        var info = SystemSSHD()
        for candidate in ["/usr/sbin/sshd", "/opt/homebrew/sbin/sshd"] where FileManager.default.isExecutableFile(atPath: candidate) {
            info.sshdPath = candidate
            break
        }
        // Remote Login service is registered as com.openssh.sshd in launchd's system domain.
        let launch = Shell.run("/bin/launchctl", ["print", "system/com.openssh.sshd"], timeout: 8)
        info.remoteLoginEnabled = launch.ok

        // netstat works without root, unlike lsof for root-owned sshd sockets.
        let netstat = Shell.run("/usr/sbin/netstat", ["-an", "-p", "tcp"])
        var ports: Set<Int> = []
        for line in netstat.stdout.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 6, fields[5] == "LISTEN" else { continue }
            let local = String(fields[3])
            guard let portText = local.split(separator: ".").last, let port = Int(portText) else { continue }
            // sshd is the only service expected on 22; also catch its configured port via launchd
            if port == 22 { ports.insert(port) }
        }
        info.listenPorts = ports.sorted()

        // If Remote Login is on but 22 did not show up, ask sshd for its configured port.
        if info.remoteLoginEnabled && info.listenPorts.isEmpty, let sshd = info.sshdPath {
            let probe = Shell.run(sshd, ["-T"], timeout: 6)
            for line in probe.stdout.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                if parts.first == "port", parts.count > 1, let port = Int(parts[1]) {
                    ports.insert(port)
                }
            }
            info.listenPorts = ports.sorted()
        }
        return info
    }
}

/// Our own sshd instance, launched as the current user on a high port (no root needed, pubkey auth only).
@MainActor
@Observable
final class OwnSSHD {
    enum Phase: Equatable {
        case stopped
        case starting
        case running(Int)
        case failed(String)

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }
    }

    var phase: Phase = .stopped
    let log: LogStore

    /// Selftest hook: use a throwaway authorized_keys file instead of ~/.ssh/authorized_keys.
    var authorizedKeysPathOverride: String?

    private var process: StreamingProcess?
    private var tailTimer: Timer?
    private var logOffset: UInt64 = 0
    private var configPath: String?

    init(log: LogStore) {
        self.log = log
    }

    var port: Int? {
        if case .running(let port) = phase { return port }
        return nil
    }

    func start(port: Int, folder: String, user: String) {
        guard phase != .running(port) && phase != .starting else { return }
        guard port >= 1024 && port <= 65535 else {
            phase = .failed("Нужен порт 1024–65535: sshd без root не может слушать привилегированные порты")
            return
        }
        guard FileManager.default.fileExists(atPath: "/usr/sbin/sshd") else {
            phase = .failed("В системе нет /usr/sbin/sshd")
            return
        }

        let fm = FileManager.default
        try? fm.createDirectory(at: AppPaths.sshdDir, withIntermediateDirectories: true)

        // Port already busy?
        let busy = Shell.run("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN"])
        if busy.ok && !busy.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            phase = .failed("Порт \(port) уже занят другим процессом")
            return
        }

        // Host key (generated once, reused).
        if !fm.fileExists(atPath: AppPaths.sshdHostKey.path) {
            let keygen = Shell.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-f", AppPaths.sshdHostKey.path, "-N", "", "-C", "sftp-tools-sshd"])
            if !keygen.ok {
                phase = .failed("Не удалось создать ключ хоста: \(keygen.errorLine)")
                return
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: AppPaths.sshdHostKey.path)
        }

        let authorizedKeys = authorizedKeysPathOverride ?? (NSHomeDirectory() as NSString).appendingPathComponent(".ssh/authorized_keys")
        let cleanFolder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderArg = cleanFolder.isEmpty ? NSHomeDirectory() : cleanFolder
        let config = """
        # Generated by SFTP Tools — own sshd instance (current user, no root)
        Port \(port)
        ListenAddress 0.0.0.0
        HostKey "\(AppPaths.sshdHostKey.path)"
        PidFile "\(AppPaths.sshdPID.path)"
        AuthorizedKeysFile "\(authorizedKeys)"
        PubkeyAuthentication yes
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        UsePAM no
        StrictModes no
        PermitRootLogin no
        UseDNS no
        PrintMotd no
        LogLevel VERBOSE
        Subsystem sftp internal-sftp -d "\(folderArg)"

        """
        do {
            try config.write(to: AppPaths.sshdConfig, atomically: true, encoding: .utf8)
        } catch {
            phase = .failed("Не удалось записать sshd_config: \(error.localizedDescription)")
            return
        }
        configPath = AppPaths.sshdConfig.path
        logOffset = 0
        try? fm.removeItem(at: AppPaths.sshdLog)

        let test = Shell.run("/usr/sbin/sshd", ["-t", "-f", AppPaths.sshdConfig.path])
        if !test.ok {
            phase = .failed("sshd_config не прошёл проверку: \(test.errorLine)")
            return
        }

        phase = .starting
        let proc = StreamingProcess()
        proc.onLine = { [weak self] line in
            Task { @MainActor in
                self?.handle(line: line)
            }
        }
        proc.onExit = { [weak self] status in
            Task { @MainActor in
                self?.handleExit(status: status)
            }
        }
        do {
            try proc.start("/usr/sbin/sshd", ["-D", "-f", AppPaths.sshdConfig.path, "-E", AppPaths.sshdLog.path])
        } catch {
            phase = .failed("Не удалось запустить sshd: \(error.localizedDescription)")
            return
        }
        process = proc
        log.append("Запуск sshd на порту \(port), папка \(folderArg)")

        // Wait for "Server listening" (or an early exit) before reporting running.
        Task { await self.waitForStartup(port: port) }
    }

    private func waitForStartup(port: Int) async {
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            pumpLog()
            if phase == .running(port) { return }
            if case .failed = phase { return }
            if let proc = process, !proc.process.isRunning { return }
        }
        if phase == .starting {
            phase = .failed("sshd не подтвердил запуск (см. лог)")
        }
    }

    func stop() {
        tailTimer?.invalidate()
        tailTimer = nil
        if let proc = process {
            proc.terminate()
            process = nil
        }
        if let pid = pidFromFile() {
            kill(pid, SIGTERM)
        }
        if phase.isRunning || phase == .starting {
            log.append("sshd остановлен")
        }
        phase = .stopped
    }

    private func pidFromFile() -> pid_t? {
        guard let text = try? String(contentsOf: AppPaths.sshdPID, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func handle(line raw: String) {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        if line.contains("Server listening on") {
            if let port = extractPort(fromListeningLine: line) {
                phase = .running(port)
                log.append("sshd слушает порт \(port)", level: .success)
                startTailTimerIfNeeded()
            } else {
                log.append(line, level: .info)
            }
            return
        }
        // sshd -E writes to the log file; stderr usually only has startup errors.
        if line.contains("error") || line.contains("fatal") || line.contains("Bind") {
            log.append(line, level: .error)
        }
    }

    private func extractPort(fromListeningLine line: String) -> Int? {
        // "Server listening on 0.0.0.0 port 2222."
        guard let range = line.range(of: "port ") else { return nil }
        let digits = line[range.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }

    private func startTailTimerIfNeeded() {
        guard tailTimer == nil else { return }
        tailTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pumpLog() }
        }
    }

    /// Reads new bytes from sshd's -E log file and turns connection lines into readable entries.
    func pumpLog() {
        let url = AppPaths.sshdLog
        guard let fh = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        if size < logOffset { logOffset = 0 }
        try? fh.seek(toOffset: logOffset)
        let data = fh.readDataToEndOfFile()
        logOffset += UInt64(data.count)
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            handleLogFileLine(String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private func handleLogFileLine(_ line: String) {
        guard !line.isEmpty else { return }
        // Skip noisy lines that say nothing about connections.
        let noise = ["BSM audit", "User child is on pid", "Starting session:", "Received disconnect",
                     "Postponed publickey", "srclimit_penalise", "Close session", "session_pty_req",
                     "subsystem request", "SIGHUP", "starting session", "Accepted key "]
        if noise.contains(where: { line.contains($0) }) { return }

        if line.contains("Server listening") {
            log.append(line, level: .success)
            if phase == .starting, let port = extractPort(fromListeningLine: line) {
                phase = .running(port)
                startTailTimerIfNeeded()
            }
        } else if line.contains("Accepted publickey for") || line.contains("Accepted password for")
                    || line.contains("Accepted keyboard-interactive") {
            log.append("Подключение: \(prettyAccepted(line))", level: .success)
        } else if line.contains("Connection from ") {
            log.append("Входящее соединение: \(line.replacingOccurrences(of: "Connection from ", with: ""))", level: .info)
        } else if line.contains("Failed ") || line.contains("Invalid user") || line.contains("Connection closed by") || line.contains("Connection reset") {
            log.append(line, level: .error)
        } else {
            log.append(line, level: .raw)
        }
    }

    private func prettyAccepted(_ line: String) -> String {
        // "Accepted publickey for evgenykon from 1.2.3.4 port 5555 ssh2: ED25519 SHA256:…"
        let parts = line.split(separator: " ").map(String.init)
        guard let userIndex = parts.firstIndex(of: "for"), userIndex + 1 < parts.count,
              let fromIndex = parts.firstIndex(of: "from"), fromIndex + 1 < parts.count,
              let portIndex = parts.firstIndex(of: "port"), portIndex + 1 < parts.count else {
            return line
        }
        let method = parts.count > 1 ? parts[1] : ""
        let user = parts[userIndex + 1]
        let host = parts[fromIndex + 1]
        let port = parts[portIndex + 1]
        return "\(user)@\(host):\(port) (\(method))"
    }

    private func handleExit(status: Int32) {
        tailTimer?.invalidate()
        tailTimer = nil
        pumpLog()
        process = nil
        if case .failed = phase {
            return
        }
        if phase.isRunning || phase == .starting {
            if status == 0 {
                phase = .stopped
            } else {
                phase = .failed("sshd завершился с кодом \(status)")
                log.append("sshd завершился с кодом \(status)", level: .error)
            }
        }
    }
}
