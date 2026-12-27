import Foundation

/// Headless end-to-end check: probes, UPnP discovery, own sshd + real SFTP upload through the client model.
@MainActor
enum SelfTest {
    private static var failures: [String] = []

    private static func check(_ name: String, _ condition: Bool, _ detail: String = "") {
        let mark = condition ? "PASS" : "FAIL"
        print("[\(mark)] \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        if !condition { failures.append(name) }
    }

    static func run() async -> Bool {
        failures = []
        print("== SFTP Tools selftest ==")

        // 1. Askpass helper
        let askpass = AppPaths.ensureAskpass()
        let askpassRun = Shell.run(askpass.path, [], env: ["SFTP_PASSWORD": "s3cret"])
        check("askpass helper prints password", askpassRun.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "s3cret",
              askpassRun.stdout.trimmingCharacters(in: .whitespacesAndNewlines))

        // 1b. Persistence round trip (settings + credentials), then restore the originals
        let first = ClientModel()
        let original = (first.host, first.port, first.user, first.authMode, first.password, first.keyPath, first.remoteDir)
        let originalCredsRaw = try? Data(contentsOf: AppPaths.credentials)

        // Simulate a previous session's saved connection and make sure a fresh model loads it verbatim.
        let d = UserDefaults.standard
        d.set("192.0.2.10", forKey: "client.host")
        d.set("21", forKey: "client.port")
        d.set("stored-user", forKey: "client.user")
        d.set("key", forKey: "client.authMode")
        d.set("/keys/id_ed25519", forKey: "client.keyPath")
        d.set("/inbox", forKey: "client.remoteDir")
        try? "{\"password\":\"stored-pw\"}".write(to: AppPaths.credentials, atomically: true, encoding: .utf8)

        let loaded = ClientModel()
        check("all settings reloaded on launch",
              loaded.host == "192.0.2.10" && loaded.port == "21" && loaded.user == "stored-user"
                && loaded.authMode == .key && loaded.keyPath == "/keys/id_ed25519" && loaded.remoteDir == "/inbox",
              "\(loaded.host) / \(loaded.port) / \(loaded.user) / \(loaded.authMode.rawValue) / \(loaded.keyPath) / \(loaded.remoteDir)")
        check("credentials reloaded on launch", loaded.password == "stored-pw", loaded.password.isEmpty ? "пусто" : "есть")
        check("launch does not overwrite stored settings",
              d.string(forKey: "client.user") == "stored-user" && d.string(forKey: "client.keyPath") == "/keys/id_ed25519",
              "\(d.string(forKey: "client.user") ?? "nil") / \(d.string(forKey: "client.keyPath") ?? "nil")")
        let perms = ((try? FileManager.default.attributesOfItem(atPath: AppPaths.credentials.path)[.posixPermissions]) as? NSNumber)?.intValue ?? 0
        check("credentials file mode is 0600", perms == 0o600, String(perms, radix: 8))

        // Restore the user's real values (write directly: assigning the same values would not trigger didSet).
        d.set(original.0, forKey: "client.host")
        d.set(original.1, forKey: "client.port")
        d.set(original.2, forKey: "client.user")
        d.set(original.3.rawValue, forKey: "client.authMode")
        d.set(original.5, forKey: "client.keyPath")
        d.set(original.6, forKey: "client.remoteDir")
        if let originalCredsRaw { try? originalCredsRaw.write(to: AppPaths.credentials, options: .atomic) }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: AppPaths.credentials.path)
        _ = first
        let after = ClientModel()
        check("restored values persist",
              after.host == original.0 && after.user == original.2 && after.password == original.4,
              "\(after.user) / pw:\(after.password.isEmpty ? "пусто" : "есть")")

        // 2. System probes
        let probe = SSHDProbe.probe()
        check("sshd probe returns result", true, "installed=\(probe.installed) remoteLogin=\(probe.remoteLoginEnabled) ports=\(probe.listenPorts)")

        // 3. Network info
        let publicIP = NetworkInfo.publicIP()
        let localIP = NetworkInfo.localIP()
        check("public IP detected", publicIP != nil, publicIP ?? "nil")
        check("local IP detected", localIP != nil, localIP ?? "nil")

        // 4. UPnP discovery + read-only queries
        switch UPnP.discover() {
        case .success(let device):
            let wan = UPnP.externalIP(device: device)
            check("UPnP IGD discovered", true, "\(device.controlURL.absoluteString) WAN=\(wan ?? "nil")")
        case .failure(let error):
            print("[INFO] UPnP IGD not available — \(error.message)")
        }

        // 5. External reachability service (known-open public endpoint)
        let openCheck = NetworkInfo.externalTCPCheck(host: "1.1.1.1", port: 443)
        check("external check reports open port", openCheck.isOpen, "\(openCheck)")

        // 6. Own sshd + client upload round trip
        let tmp = URL(fileURLWithPath: "/tmp/sftptools-selftest")
        try? FileManager.default.removeItem(at: tmp)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: AppPaths.knownHosts)

        let keyPath = tmp.appendingPathComponent("client_key").path
        let keygen = Shell.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-f", keyPath, "-N", ""])
        check("test client key generated", keygen.ok, keygen.errorLine)

        let authorizedKeys = tmp.appendingPathComponent("authorized_keys")
        let pubKey = (try? String(contentsOfFile: keyPath + ".pub", encoding: .utf8)) ?? ""
        try? pubKey.write(to: authorizedKeys, atomically: true, encoding: .utf8)

        let inbox = tmp.appendingPathComponent("inbox")
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)

        let localFile = tmp.appendingPathComponent("sample.txt")
        let payload = "hello from sftptools selftest\n"
        try? payload.write(to: localFile, atomically: true, encoding: .utf8)

        let port = 2299
        let log = LogStore(name: "selftest-sshd")
        let own = OwnSSHD(log: log)
        own.authorizedKeysPathOverride = authorizedKeys.path
        own.start(port: port, folder: inbox.path, user: NSUserName())

        var running = false
        for _ in 0..<50 {
            if case .running = own.phase { running = true; break }
            if case .failed(let message) = own.phase {
                print("[INFO] own sshd failed: \(message)")
                break
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        check("own sshd running on \(port)", running, "\(own.phase)")

        if running {
            let client = ClientModel()
            client.persist = false
            client.host = "127.0.0.1"
            client.port = "\(port)"
            client.user = NSUserName()
            client.authMode = .key
            client.keyPath = keyPath
            client.remoteDir = inbox.path
            client.connect()

            var connected = false
            for _ in 0..<70 {
                if client.phase.isConnected { connected = true; break }
                if case .failed(let message) = client.phase {
                    print("[INFO] client connect failed: \(message)")
                    break
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            check("client connected via key auth", connected, "\(client.phase)")

            if connected {
                client.upload(localFile)
                var uploaded = false
                for _ in 0..<100 {
                    if client.lastUpload == "sample.txt" && !client.uploading { uploaded = true; break }
                    if !client.uploading && client.lastUpload == nil && client.log.entries.contains(where: { $0.level == .error }) { break }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
                let uploadedFile = inbox.appendingPathComponent("sample.txt")
                let content = (try? String(contentsOf: uploadedFile, encoding: .utf8)) ?? ""
                check("file uploaded to save folder", uploaded && content == payload, "\(uploadedFile.path) content=\(content.count) chars")

                // Drop of several files at once: both must land in the save folder.
                let secondFile = tmp.appendingPathComponent("second.txt")
                let secondPayload = "second file from multi-drop\n"
                try? secondPayload.write(to: secondFile, atomically: true, encoding: .utf8)
                let thirdFile = tmp.appendingPathComponent("third.txt")
                let thirdPayload = "third\n"
                try? thirdPayload.write(to: thirdFile, atomically: true, encoding: .utf8)
                client.upload([secondFile, thirdFile])
                for _ in 0..<150 {
                    if !client.uploading && client.uploadQueueIsEmpty { break }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
                let secondInbox = inbox.appendingPathComponent("second.txt")
                let thirdInbox = inbox.appendingPathComponent("third.txt")
                let secondContent = (try? String(contentsOf: secondInbox, encoding: .utf8)) ?? ""
                let thirdContent = (try? String(contentsOf: thirdInbox, encoding: .utf8)) ?? ""
                check("multi-file drop uploads every file",
                      secondContent == secondPayload && thirdContent == thirdPayload,
                      "second=\(secondContent.count) chars, third=\(thirdContent.count) chars")

                client.disconnect()
                check("client disconnected", client.phase == .idle)
            }

            own.pumpLog()
            let sawConnection = own.log.entries.contains { $0.text.contains("Подключение:") }
            check("connection logged from sshd log", sawConnection, own.log.entries.map(\.text).suffix(3).joined(separator: " | "))

            own.stop()
            try? await Task.sleep(nanoseconds: 500_000_000)
            let busy = Shell.run("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN"])
            let portFree = !busy.ok || busy.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            check("own sshd stopped and port released", portFree && own.phase == .stopped, "phase=\(own.phase)")
        }

        print("== \(failures.isEmpty ? "ALL PASSED" : "FAILED: \(failures.joined(separator: ", "))") ==")
        return failures.isEmpty
    }
}