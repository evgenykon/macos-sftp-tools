import Foundation

/// All files the app owns live under ~/Library/Application Support/SFTP Tools.
enum AppPaths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("SFTP Tools", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static let knownHosts = support.appendingPathComponent("known_hosts")
    static let askpass = support.appendingPathComponent("askpass.sh")
    static let debugLog = support.appendingPathComponent("debug.log")
    static let credentials = support.appendingPathComponent("credentials.json")

    static let sshdDir = support.appendingPathComponent("sshd", isDirectory: true)
    static var sshdConfig: URL { sshdDir.appendingPathComponent("sshd_config") }
    static var sshdHostKey: URL { sshdDir.appendingPathComponent("ssh_host_ed25519_key") }
    static var sshdPID: URL { sshdDir.appendingPathComponent("sshd.pid") }
    static var sshdLog: URL { sshdDir.appendingPathComponent("sshd.log") }

    static let scratch: URL = {
        let dir = support.appendingPathComponent("scratch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Writes the SSH_ASKPASS helper that feeds the password from the child environment.
    static func ensureAskpass() -> URL {
        let script = "#!/bin/sh\nprintf '%s\\n' \"$SFTP_PASSWORD\"\n"
        let fm = FileManager.default
        if !fm.fileExists(atPath: askpass.path) || (try? String(contentsOf: askpass, encoding: .utf8)) != script {
            try? script.write(to: askpass, atomically: true, encoding: .utf8)
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: askpass.path)
        return askpass
    }

    /// Thread-safe debug log (works without Screen Recording).
    static func log(_ message: String) {
        let line = "\(ISO8601DateFormatter.local.string(from: Date())) \(message)\n"
        debugQueue.async {
            let url = debugLog
            if let data = line.data(using: .utf8) {
                if let fh = try? FileHandle(forWritingTo: url) {
                    fh.seekToEndOfFile()
                    fh.write(data)
                    try? fh.close()
                } else {
                    try? data.write(to: url, options: .atomic)
                }
            }
        }
    }

    private static let debugQueue = DispatchQueue(label: "sftptools.debuglog", qos: .utility)
}

extension ISO8601DateFormatter {
    static let local: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}
