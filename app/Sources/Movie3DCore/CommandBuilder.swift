import Foundation

public enum CommandBuilder {
    public static let forbiddenExtraArgs: Set<String> = [
        "-i", "--input", "-o", "--output", "-r", "--recursive",
    ]

    /// Build the argument list handed to iw3 (without the executable).
    public static func iw3Arguments(options: ConversionOptions,
                                    input: String,
                                    output: String,
                                    sourceWidth: Int?) -> [String] {
        var args: [String] = [
            "-i", input,
            "-o", output,
            "--yes",
            "--depth-model", options.depthModel,
            "--method", options.method,
            "--synthetic-view", "right",
            "--divergence", number(options.divergence),
            "--convergence", number(options.convergence),
            "--batch-size", String(options.batchSize),
            "--max-fps", number(options.maxFPS),
            "--crf", String(options.crf),
            "--preset", options.encoderPreset,
        ]
        if options.emaNormalize { args.append("--ema-normalize") }
        if options.sceneDetect { args.append("--scene-detect") }
        if options.tta { args.append("--tta") }
        if let resolution = options.resolution {
            args += ["--resolution", String(resolution)]
        }
        switch options.outputLayout {
        case .sbs: break
        case .halfSBS: args.append("--half-sbs")
        case .tb: args.append("--tb")
        case .halfTB: args.append("--half-tb")
        case .anaglyph: args += ["--anaglyph", "dubois"]
        case .vr180: args.append("--vr180")
        }
        if let start = options.startTime, !start.isEmpty {
            args += ["--start-time", start]
        }
        if let end = options.endTime, !end.isEmpty {
            args += ["--end-time", end]
        }
        switch options.videoCodec {
        case .auto:
            if (sourceWidth ?? 0) >= 3000 {
                args += ["-vc", "hevc_videotoolbox"]
            }
        case .libx264, .hevc_videotoolbox, .h264_videotoolbox:
            args += ["-vc", options.videoCodec.rawValue]
        }
        args += splitArguments(options.extraArgs)
        return args
    }

    /// Returns human readable validation errors; empty means valid.
    public static func validate(_ options: ConversionOptions,
                                sourceMeta: VideoMeta? = nil) -> [String] {
        var errors: [String] = []
        if !(0...3).contains(options.divergence) {
            errors.append("3D 强度需在 0–3 之间")
        }
        if !(0...1).contains(options.convergence) {
            errors.append("屏幕平面需在 0–1 之间")
        }
        if !(0...51).contains(options.crf) {
            errors.append("CRF 需在 0–51 之间")
        }
        if !(1...64).contains(options.batchSize) {
            errors.append("批大小需在 1–64 之间")
        }
        if !(1...240).contains(options.maxFPS) {
            errors.append("最大帧率需在 1–240 之间")
        }
        if let r = options.resolution, !(240...4320).contains(r) {
            errors.append("分辨率需在 240–4320 之间")
        }
        for (name, value) in [("开始时间", options.startTime), ("结束时间", options.endTime)] {
            if let value, !value.isEmpty, !validTime(value) {
                errors.append("\(name)格式应为 HH:MM:SS 或秒数")
            }
        }
        let extra = splitArguments(options.extraArgs)
        for token in extra where forbiddenExtraArgs.contains(token) {
            errors.append("专家参数不允许覆盖 \(token)")
        }
        if let meta = sourceMeta, let r = options.resolution, r > meta.height {
            errors.append("输出分辨率高于源片高度（\(meta.height)p）")
        }
        return errors
    }

    /// 允许 "90"、"01:30"、"1:02:03"，以及带小数的秒。
    static func validTime(_ string: String) -> Bool {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return false }
        return parts.allSatisfy { part in
            guard let value = Double(part) else { return false }
            return !part.isEmpty && value >= 0
        }
    }

    public static func splitArguments(_ string: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        for ch in string {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && quote != nil {
                escaped = true
                continue
            }
            if let q = quote {
                if ch == q { quote = nil } else { current.append(ch) }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == " " || ch == "\t" || ch == "\n" {
                if !current.isEmpty { result.append(current); current = "" }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    static func number(_ value: Double) -> String {
        if value == value.rounded() { return String(Int(value)) }
        return String(value)
    }
}
