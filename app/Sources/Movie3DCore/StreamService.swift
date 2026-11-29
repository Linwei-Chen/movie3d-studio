import Foundation

import Darwin


public final class StreamService {
    public private(set) var running = false
    public private(set) var port: Int = 8090
    public private(set) var lanURL: String?
    public private(set) var adbMessage: String = "未检测"
    public private(set) var errorMessage: String?
    public private(set) var streamDirectory: String = ""

    private let serverURL: URL
    private var process: Process?
    private var logHandle: FileHandle?

    public init(serverURL: URL) {
        self.serverURL = serverURL
    }

    public var localURL: String { "http://localhost:\(port)/" }

    public func start(directory: String, port: Int, bindLAN: Bool, adbPath: String) {
        stop(adbPath: nil, removeReverse: false)
        self.port = port
        self.streamDirectory = PathRules.expand(directory)
        errorMessage = nil
        let dir = URL(fileURLWithPath: streamDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let logURL = dir.appendingPathComponent("server.log")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: logURL) else {
            errorMessage = "无法写入串流日志"
            return
        }
        handle.seekToEndOfFile()
        logHandle = handle

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [serverURL.path, dir.path, String(port), bindLAN ? "0.0.0.0" : "127.0.0.1"]
        process.currentDirectoryURL = dir
        process.standardOutput = handle
        process.standardError = handle
        do {
            try process.run()
        } catch {
            errorMessage = "串流服务启动失败：\(error.localizedDescription)"
            return
        }
        self.process = process
        if bindLAN, let ip = Self.localIP() {
            lanURL = "http://\(ip):\(port)/"
        } else {
            lanURL = nil
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            if process.isRunning {
                self.running = true
                self.errorMessage = nil
                self.refreshADB(adbPath: adbPath)
            } else {
                self.running = false
                self.errorMessage = "串流服务未能保持运行（端口 \(port) 可能已被占用）"
            }
        }
    }

    public func stop(adbPath: String?, removeReverse: Bool = true) {
        if let process, process.isRunning {
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
        process = nil
        running = false
        try? logHandle?.close()
        logHandle = nil
        if removeReverse, let adbPath, FileManager.default.isExecutableFile(atPath: adbPath) {
            let port = self.port
            DispatchQueue.global().async {
                _ = ProcessUtils.run(executable: adbPath,
                                     arguments: ["reverse", "--remove", "tcp:\(port)"],
                                     timeout: 8)
            }
        }
    }

    public func refreshADB(adbPath: String) {
        guard FileManager.default.isExecutableFile(atPath: adbPath) else {
            adbMessage = "未找到 adb"
            return
        }
        let port = self.port
        runningCheck()
        DispatchQueue.global(qos: .utility).async { [weak self, adbPath, port] in
            let devices = ProcessUtils.run(executable: adbPath,
                                           arguments: ["devices"], timeout: 10)
            let connected = devices.stdout.split(separator: "\n").contains { line in
                line.hasSuffix("\tdevice") || line.hasSuffix(" device")
            }
            let message: String
            if connected {
                let reverse = ProcessUtils.run(executable: adbPath,
                                               arguments: ["reverse", "tcp:\(port)", "tcp:\(port)"],
                                               timeout: 10)
                message = reverse.ok ? "USB 已连接，端口已映射到头显" : "USB 已连接，但不允许 adb reverse"
            } else {
                message = "未检测到 USB 设备（可走局域网）"
            }
            DispatchQueue.main.async {
                self?.adbMessage = message
            }
        }
    }

    private func runningCheck() {
        if let process, !process.isRunning {
            running = false
            errorMessage = "串流服务已退出"
        }
    }

    public static func localIP() -> String? {
        for iface in ["en0", "en1"] {
            let result = ProcessUtils.run(executable: "/usr/sbin/ipconfig",
                                          arguments: ["getifaddr", iface], timeout: 3)
            let ip = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ip.isEmpty { return ip }
        }
        return nil
    }
}
