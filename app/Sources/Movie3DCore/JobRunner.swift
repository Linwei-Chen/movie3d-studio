import Foundation
import Darwin

public struct ProgressUpdate: Sendable {
    public let framesDone: Int
    public let framesTotal: Int
    public let percent: Double
    public let fps: Double
    public let etaSeconds: Double
    public let elapsedSeconds: Double
}


public final class JobRunner {
    public enum Outcome {
        case done(output: String, warning: String?)
        case cancelled
        case failed(message: String)
    }

    public var onProgress: ((ProgressUpdate) -> Void)?
    public var onStage: ((String) -> Void)?
    public var onWarning: ((String) -> Void)?
    public var onOutcome: ((Outcome) -> Void)?

    private let job: Job
    private let settings: AppSettings
    private let python: String
    private let bridge: URL
    private let logURL: URL
    private let jobJSONURL: URL

    private var process: Process?
    public private(set) var processIdentifier: pid_t?
    private var stdinPipe: Pipe?
    private var stdoutBuffer = Data()
    private var finished = false
    public private(set) var cancelledByUser = false

    private var framesTotal = 0
    private var framesDone = 0
    private var fpsEMA = 0.0
    private var lastSampleAt: Date?
    private var lastSampleN = 0
    private var startDate: Date?
    private var pauseStarted: Date?
    private var pausedTotal: TimeInterval = 0
    private var cancelTask: DispatchWorkItem?
    private var killTask: DispatchWorkItem?

    public init(job: Job, settings: AppSettings, python: String,
                bridge: URL, logURL: URL, jobJSONURL: URL) {
        self.job = job
        self.settings = settings
        self.python = python
        self.bridge = bridge
        self.logURL = logURL
        self.jobJSONURL = jobJSONURL
    }

    public var isRunning: Bool { process?.isRunning ?? false }

    public func start() throws {
        let nunif = PathRules.expand(settings.nunifPath)
        let output = job.outputPath
        let temp = job.options.stream ? output : job.tempPath
        // 任务级覆盖优先；nil 表示跟随全局设置。
        let maxOutputWidth = job.options.maxOutputWidth ?? settings.maxOutputWidth ?? 0
        let args = CommandBuilder.iw3Arguments(
            options: job.options,
            input: job.sourcePath,
            output: temp,
            sourceWidth: job.meta?.width,
            sourceHeight: job.meta?.height,
            maxOutputWidth: maxOutputWidth
        )
        let payload: [String: Any] = [
            "input": job.sourcePath,
            "output": output,
            "temp_output": temp,
            "log": logURL.path,
            "stream": job.options.stream,
            "nunif": nunif,
            "ffmpeg": PathRules.expand(settings.ffmpegPath),
            "ffprobe": PathRules.expand(settings.ffprobePath),
            "duration": job.meta?.duration ?? 0,
            "throttle": settings.gpuAutoEnabled ? 1.0 : settings.gpuShareFraction,
            // App 内置了运行中可切换的 GPU 预算，必须串行提交才能保证限速准确。
            "throttle_managed": true,
            "video_bitrate": CommandBuilder.hardwareVideoBitrate(
                options: job.options,
                sourceWidth: job.meta?.width ?? 0,
                sourceHeight: job.meta?.height ?? 0,
                maxOutputWidth: maxOutputWidth,
                fps: job.meta?.fps ?? 30
            ) ?? 0,
            "video_crf": job.options.crf,
            "video_preset": job.options.encoderPreset,
            "args": args,
        ]
        try? FileManager.default.createDirectory(
            at: jobJSONURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted])
        try data.write(to: jobJSONURL)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = [bridge.path, "--job", jobJSONURL.path]
        process.currentDirectoryURL = URL(fileURLWithPath: nunif)
        var env = ProcessInfo.processInfo.environment
        let pyDir = URL(fileURLWithPath: python).deletingLastPathComponent().path
        env["PATH"] = pyDir + ":" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        env["PYTHONUNBUFFERED"] = "1"
        process.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        self.stdinPipe = stdinPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor [weak self] in
                self?.consume(data)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: data, encoding: .utf8) {
                FileHandle.standardError.write(text.data(using: .utf8) ?? Data())
            }
        }
        process.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            Task { @MainActor [weak self] in
                self?.processExited(status)
            }
        }

        try process.run()
        self.process = process
        self.processIdentifier = process.processIdentifier
        startDate = Date()
        lastSampleAt = Date()
        lastSampleN = 0
    }

    public func pause() {
        guard !finished, pauseStarted == nil else { return }
        pauseStarted = Date()
        send("pause")
        onStage?("已暂停")
    }

    public func resume() {
        guard !finished else { return }
        if let started = pauseStarted {
            pausedTotal += Date().timeIntervalSince(started)
            pauseStarted = nil
        }
        lastSampleAt = Date()
        lastSampleN = framesDone
        send("resume")
        onStage?("继续转换")
    }

    public func cancel() {
        guard !finished else { return }
        cancelledByUser = true
        send("cancel")
        let terminate = DispatchWorkItem { [weak self] in
            guard let self, let process = self.process, process.isRunning else { return }
            process.terminate()
        }
        let killItem = DispatchWorkItem { [weak self] in
            guard let self, let process = self.process, process.isRunning else { return }
            kill(process.processIdentifier, SIGKILL)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: terminate)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: killItem)
        cancelTask = terminate
        killTask = killItem
    }

    public func hardStop() {
        cancelledByUser = true
        send("cancel")
        if let process, process.isRunning {
            process.terminate()
        }
    }

    /// 运行中调整平均 GPU 占用（0.01–1.0），桥接进程会在下一帧生效。
    public func setThrottle(_ fraction: Double) {
        let value = min(max(fraction, 0.01), 1.0)
        send(["cmd": "throttle", "ratio": value])
    }

    private func send(_ command: String) {
        send(["cmd": command])
    }

    private func send(_ payload: [String: Any]) {
        guard let pipe = stdinPipe,
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return }
        try? pipe.fileHandleForWriting.write(contentsOf: Data((text + "\n").utf8))
    }

    private func consume(_ data: Data) {
        stdoutBuffer.append(data)
        while let index = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = stdoutBuffer[stdoutBuffer.startIndex..<index]
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...index)
            guard !line.isEmpty else { continue }
            if let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] {
                handleEvent(object)
            }
        }
    }

    private func handleEvent(_ object: [String: Any]) {
        guard let type = object["type"] as? String else { return }
        switch type {
        case "ready":
            onStage?("加载模型…")
        case "stage":
            let stage = object["stage"] as? String ?? ""
            let detail = object["detail"] as? String ?? ""
            switch stage {
            case "loading": onStage?(detail.isEmpty ? "加载模型…" : detail)
            case "finalizing": onStage?("整理输出文件…")
            case "analyzing": onStage?(detail.isEmpty ? "分析画面…" : detail)
            default: onStage?(detail.isEmpty ? stage : detail)
            }
        case "bar_init":
            framesTotal = intValue(object["total"]) ?? 0
            framesDone = 0
            startDate = Date()
            lastSampleAt = Date()
            lastSampleN = 0
            fpsEMA = 0
            emitProgress()
        case "progress":
            if let total = intValue(object["total"]), total > 0 {
                framesTotal = total
            }
            let n = intValue(object["n"]) ?? framesDone
            framesDone = max(framesDone, n)
            updateRate(framesDone)
            emitProgress()
        case "warning":
            if let message = object["message"] as? String, !message.isEmpty {
                onWarning?(message)
            }
        case "done":
            finished = true
            framesDone = framesTotal
            emitProgress()
            let output = object["output"] as? String ?? job.outputPath
            let warning = object["warning"] as? String
            cancelPendingKills()
            onOutcome?(.done(output: output, warning: warning))
        case "cancelled":
            finished = true
            cancelPendingKills()
            onOutcome?(.cancelled)
        case "error":
            finished = true
            cancelPendingKills()
            let message = object["message"] as? String ?? "未知错误"
            onOutcome?(.failed(message: message))
        default:
            break
        }
    }

    private func updateRate(_ n: Int) {
        guard pauseStarted == nil else { return }
        let now = Date()
        guard let last = lastSampleAt else {
            lastSampleAt = now
            lastSampleN = n
            return
        }
        let dt = now.timeIntervalSince(last)
        guard dt >= 0.2 else { return }
        let dn = Double(max(0, n - lastSampleN))
        let instant = dn / dt
        fpsEMA = fpsEMA == 0 ? instant : fpsEMA * 0.7 + instant * 0.3
        lastSampleAt = now
        lastSampleN = n
    }

    private func emitProgress() {
        let now = Date()
        var elapsed = now.timeIntervalSince(startDate ?? now) - pausedTotal
        if let pauseStarted {
            elapsed -= now.timeIntervalSince(pauseStarted)
        }
        elapsed = max(0, elapsed)
        let percent = framesTotal > 0
            ? min(100, Double(framesDone) / Double(framesTotal) * 100) : 0
        let eta: Double
        if fpsEMA > 0.1, framesTotal > framesDone {
            eta = Double(framesTotal - framesDone) / fpsEMA
        } else {
            eta = 0
        }
        onProgress?(ProgressUpdate(framesDone: framesDone,
                                   framesTotal: framesTotal,
                                   percent: percent,
                                   fps: fpsEMA,
                                   etaSeconds: eta,
                                   elapsedSeconds: elapsed))
    }

    private func processExited(_ status: Int32) {
        cancelPendingKills()
        guard !finished else { return }
        finished = true
        if cancelledByUser {
            onOutcome?(.cancelled)
            return
        }
        var message = "引擎意外退出（code \(status)）"
        let tail = logTail()
        if !tail.isEmpty {
            message += "\n" + tail
        }
        onOutcome?(.failed(message: message))
    }

    private func cancelPendingKills() {
        cancelTask?.cancel()
        killTask?.cancel()
        cancelTask = nil
        killTask = nil
    }

    private func logTail(_ lines: Int = 12) -> String {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return "" }
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .suffix(lines).joined(separator: "\n")
    }

    private func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }
}
