import Foundation

struct ShellResult: Sendable {
    let status: Int32
    let stdout: String
    let stderr: String

    var ok: Bool { status == 0 }

    /// First meaningful line of stderr for user-facing error text.
    var errorLine: String {
        let lines = (stderr + "\n" + stdout)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if let hit = lines.first(where: {
            $0.contains("Permission denied") || $0.contains("Connection") || $0.contains("No such file")
                || $0.contains("refused") || $0.contains("timed out") || $0.contains("Couldn't")
        }) {
            return hit
        }
        return lines.last ?? "код завершения \(status)"
    }
}

final class ValueBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) { self.value = value }

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    var get: T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Data()

    func append(_ chunk: Data) {
        lock.lock()
        value.append(chunk)
        lock.unlock()
    }

    func take() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

enum Shell {
    static let searchPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    static func cleanEnv(_ extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath
        env["HOME"] = NSHomeDirectory()
        env["LANG"] = "en_US.UTF-8"
        env["LC_ALL"] = "en_US.UTF-8"
        for (key, value) in extra { env[key] = value }
        return env
    }

    /// Blocking run with captured output. Call from a background task, never on the main actor.
    static func run(_ path: String,
                    _ args: [String],
                    env: [String: String] = [:],
                    stdin: String? = nil,
                    timeout: TimeInterval = 20) -> ShellResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.environment = cleanEnv(env)

        let outPipe = Pipe()
        let errPipe = Pipe()
        let inPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = inPipe

        do {
            try process.run()
        } catch {
            return ShellResult(status: -1, stdout: "", stderr: "\(path): \(error.localizedDescription)")
        }

        let input = Data((stdin ?? "").utf8)
        DispatchQueue.global(qos: .userInitiated).async {
            if !input.isEmpty { inPipe.fileHandleForWriting.write(input) }
            try? inPipe.fileHandleForWriting.close()
        }

        let outBox = DataBox()
        let errBox = DataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.append(outPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.append(errPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        let watchdog = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)

        group.wait()
        process.waitUntilExit()
        watchdog.cancel()

        return ShellResult(
            status: process.terminationStatus,
            stdout: String(decoding: outBox.take(), as: UTF8.self),
            stderr: String(decoding: errBox.take(), as: UTF8.self)
        )
    }

    static func which(_ name: String) -> String? {
        for dir in searchPath.split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }
}

/// Long-running child (sftp, sshd) with live line-buffered output.
final class StreamingProcess: @unchecked Sendable {
    let process = Process()
    private let outPipe = Pipe()
    private let errPipe = Pipe()
    private let inPipe = Pipe()
    private let lock = NSLock()
    private var outBuffer = Data()
    private var errBuffer = Data()

    var onLine: (@Sendable (String) -> Void)?
    var onExit: (@Sendable (Int32) -> Void)?

    func start(_ path: String,
               _ args: [String],
               env: [String: String] = [:],
               stdinString: String? = nil) throws {
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.environment = Shell.cleanEnv(env)
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = inPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.drain(handle, isErr: false)
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.drain(handle, isErr: true)
        }
        process.terminationHandler = { [weak self] proc in
            guard let self else { return }
            self.outPipe.fileHandleForReading.readabilityHandler = nil
            self.errPipe.fileHandleForReading.readabilityHandler = nil
            self.flushRemainders()
            self.onExit?(proc.terminationStatus)
        }

        try process.run()

        if let string = stdinString {
            try? inPipe.fileHandleForWriting.write(contentsOf: Data(string.utf8))
            try? inPipe.fileHandleForWriting.close()
        }
    }

    func terminate() {
        if process.isRunning { process.terminate() }
    }

    private func drain(_ handle: FileHandle, isErr: Bool) {
        let data = handle.availableData
        if data.isEmpty {
            handle.readabilityHandler = nil
            return
        }
        lock.lock()
        if isErr { errBuffer.append(data) } else { outBuffer.append(data) }
        let lines = extractLines(isErr: isErr)
        lock.unlock()
        for line in lines { onLine?(line) }
    }

    private func extractLines(isErr: Bool) -> [String] {
        var buffer = isErr ? errBuffer : outBuffer
        var lines: [String] = []
        var current = Data()
        for byte in buffer {
            if byte == 0x0A || byte == 0x0D {
                if !current.isEmpty {
                    lines.append(String(decoding: current, as: UTF8.self))
                    current = Data()
                }
            } else {
                current.append(byte)
            }
        }
        buffer = current
        if isErr { errBuffer = buffer } else { outBuffer = buffer }
        return lines
    }

    private func flushRemainders() {
        lock.lock()
        var lines: [String] = []
        if !outBuffer.isEmpty { lines.append(String(decoding: outBuffer, as: UTF8.self)); outBuffer = Data() }
        if !errBuffer.isEmpty { lines.append(String(decoding: errBuffer, as: UTF8.self)); errBuffer = Data() }
        lock.unlock()
        for line in lines { onLine?(line) }
    }
}
