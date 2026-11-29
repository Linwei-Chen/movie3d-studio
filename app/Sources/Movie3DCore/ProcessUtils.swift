import Foundation
import Darwin

public struct ProcessResult {
    public let code: Int32
    public let stdout: String
    public let stderr: String

    public var ok: Bool { code == 0 }
}

public enum ProcessUtils {
    /// Blocking helper for short-lived tools (ffprobe, git, python -c).
    /// Do not use this for long conversions; use JobRunner for those.
    public static func run(executable: String,
                           arguments: [String],
                           cwd: String? = nil,
                           environment: [String: String]? = nil,
                           timeout: TimeInterval = 30) -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd {
            process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }
        var env = ProcessInfo.processInfo.environment
        if let environment {
            for (k, v) in environment { env[k] = v }
        }
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let lock = NSLock()
        var outData = Data()
        var errData = Data()
        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            lock.lock(); outData.append(data); lock.unlock()
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            lock.lock(); errData.append(data); lock.unlock()
        }

        do {
            try process.run()
        } catch {
            return ProcessResult(code: -1, stdout: "", stderr: error.localizedDescription)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            usleep(50_000)
        }
        var timedOut = false
        if process.isRunning {
            timedOut = true
            process.terminate()
            usleep(400_000)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        process.waitUntilExit()
        usleep(80_000) // let readability handlers drain

        lock.lock()
        let stdout = String(data: outData, encoding: .utf8) ?? ""
        let stderr = String(data: errData, encoding: .utf8) ?? ""
        lock.unlock()

        if timedOut {
            return ProcessResult(code: -2, stdout: stdout,
                                 stderr: stderr.isEmpty ? "命令超时" : stderr + "\n（命令超时）")
        }
        return ProcessResult(code: process.terminationStatus, stdout: stdout, stderr: stderr)
    }

    public static func which(_ name: String) -> String? {
        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        for dir in envPath.split(separator: ":") {
            let path = String(dir) + "/" + name
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        for dir in ["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/usr/local/bin"] {
            let path = dir + "/" + name
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }
}
