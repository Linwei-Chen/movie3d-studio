import Foundation

public enum CommandBuilder {
    public static let forbiddenExtraArgs: Set<String> = [
        "-i", "--input", "-o", "--output", "-r", "--recursive",
        // 这些由界面/预设控制，专家参数覆盖会绕过显存和输出上限保护。
        "--batch-size", "--resolution",
        "--max-output-width", "--max-output-height",
    ]

    /// 专家参数里是否出现了受保护的 flag，兼容 `--flag value` 和 `--flag=value`。
    static func forbiddenExtraArg(in token: String) -> String? {
        if forbiddenExtraArgs.contains(token) { return token }
        return forbiddenExtraArgs.first { token.hasPrefix($0 + "=") }
    }

    /// Build the argument list handed to iw3 (without the executable).
    ///
    /// - Parameter maxOutputWidth: 成片总宽度上限。SBS 是左右并排，所以
    ///   会先把源片缩到上限的一半再交给深度模型；缩放用 ffmpeg 的
    ///   Lanczos（解码时完成，不额外写中间文件）。0 或 nil 表示不限制。
    public static func iw3Arguments(options: ConversionOptions,
                                    input: String,
                                    output: String,
                                    sourceWidth: Int?,
                                    sourceHeight: Int? = nil,
                                    maxOutputWidth: Int? = nil) -> [String] {
        var args: [String] = [
            "-i", input,
            "-o", output,
            "--yes",
            "--depth-model", options.depthModel,
            "--method", options.method,
            "--synthetic-view", "right",
            "--divergence", number(options.divergence),
            "--convergence", number(options.convergence),
            "--batch-size", String(effectiveBatchSize(options.batchSize,
                                                      options: options,
                                                      sourceWidth: sourceWidth,
                                                      sourceHeight: sourceHeight,
                                                      maxOutputWidth: maxOutputWidth)),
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
        if let maxOutputWidth, maxOutputWidth > 0 {
            // 预缩放后的成片通常正好在上限内；这里保留 iw3 的后置上限，
            // 兜住 VR180 等投影后尺寸可能变化的格式。
            args += ["--max-output-width", String(maxOutputWidth)]
            args += ["--max-output-height", String(outputHeightLimit(maxOutputWidth))]
            args.append("--keep-aspect-ratio")
        }
        switch options.videoCodec {
        case .auto:
            if (sourceWidth ?? 0) >= 3000 {
                args += ["-vc", "hevc_videotoolbox"]
            }
        case .libx264, .hevc_videotoolbox, .h264_videotoolbox, .libsvtav1:
            args += ["-vc", options.videoCodec.rawValue]
        }
        let scaleFilter = prescaleFilter(options: options,
                                         sourceWidth: sourceWidth,
                                         sourceHeight: sourceHeight,
                                         maxOutputWidth: maxOutputWidth)
        args += mergingVideoFilter(into: splitArguments(options.extraArgs),
                                   scaleFilter: scaleFilter)
        return args
    }

    /// 批大小硬上限，防止 Depth Anything 的全局注意力矩阵撑爆显存。
    ///
    /// 深度模型把输入缩到 `--resolution` 指定的短边，token 数约为
    /// (短边/14)×(长边/14)。1080p 16:9 约 1.08 万 token，单帧单头
    /// 注意力矩阵约 232 MB（fp16），6 个头合计约 1.4 GB；iw3 默认还做
    /// 水平翻转增强，实际一次前向是 2 份，单帧约 2.8 GB。batch=16 时
    /// 光注意力矩阵就 45 GB 起，正好能到 50–70 GB。成片是 4K 还是 8K
    /// 并不影响这部分，因为深度模型只看 1080p。
    ///
    /// 所以 1080p 深度输入把批大小压到 1；720p 及以下 token 数少得多，
    /// 保留用户设置。另有大尺寸成片（8K SBS / 4K TB）的合成批上限 4。
    static let highResolutionDepthBatchLimit = 1
    static let highResolutionDepthThreshold = 1080
    static let largeOutputBatchLimit = 4
    static let largeOutputThreshold = 4096

    static func effectiveBatchSize(_ requested: Int,
                                   options: ConversionOptions,
                                   sourceWidth: Int?,
                                   sourceHeight: Int?,
                                   maxOutputWidth: Int?) -> Int {
        guard requested > 0 else { return requested }
        var limit = requested
        if let resolution = options.resolution {
            // iw3 会把短边向上取整到 14 的倍数；1079 实际也会变成 1092。
            let rounded = ((resolution + 13) / 14) * 14
            if rounded >= highResolutionDepthThreshold {
                limit = min(limit, highResolutionDepthBatchLimit)
            }
        }
        guard let sourceWidth, sourceWidth > 0,
              let sourceHeight, sourceHeight > 0 else { return limit }
        let size = outputSize(options: options,
                              sourceWidth: sourceWidth,
                              sourceHeight: sourceHeight,
                              maxOutputWidth: maxOutputWidth)
        if max(size.width, size.height) > largeOutputThreshold {
            limit = min(limit, largeOutputBatchLimit)
        }
        return limit
    }

    /// 8K/6K/4K 这一档宽度对应的解码高度上限（16:9 包围盒）。
    static func outputHeightLimit(_ maxOutputWidth: Int) -> Int {
        let height = maxOutputWidth * 9 / 16
        return max(16, height - height % 2)
    }

    /// 输出格式对宽高的倍数：SBS/VR180 宽度翻倍，TB 高度翻倍。
    static func layoutMultipliers(_ layout: OutputLayout) -> (width: Int, height: Int) {
        switch layout {
        case .sbs, .vr180: return (2, 1)
        case .halfSBS, .halfTB, .anaglyph: return (1, 1)
        case .tb: return (1, 2)
        }
    }

    /// 为避免超宽/超高，源片需要的缩放比（只缩不放）。
    static func outputScale(options: ConversionOptions,
                            sourceWidth: Int,
                            sourceHeight: Int,
                            maxOutputWidth: Int?) -> Double {
        guard let maxOutputWidth, maxOutputWidth > 0,
              sourceWidth > 0, sourceHeight > 0 else { return 1 }
        let multipliers = layoutMultipliers(options.outputLayout)
        let widthScale = Double(maxOutputWidth) / Double(sourceWidth * multipliers.width)
        let heightScale = Double(outputHeightLimit(maxOutputWidth))
            / Double(sourceHeight * multipliers.height)
        return min(1.0, widthScale, heightScale)
    }

    /// 缩放后真正送进编码器的单眼尺寸（偶数）。
    static func scaledSourceSize(options: ConversionOptions,
                                 sourceWidth: Int,
                                 sourceHeight: Int,
                                 maxOutputWidth: Int?) -> (width: Int, height: Int) {
        let scale = outputScale(options: options,
                                sourceWidth: sourceWidth,
                                sourceHeight: sourceHeight,
                                maxOutputWidth: maxOutputWidth)
        var width = Int((Double(sourceWidth) * scale).rounded())
        var height = Int((Double(sourceHeight) * scale).rounded())
        width -= width % 2
        height -= height % 2
        return (max(16, width), max(16, height))
    }

    /// 成片总尺寸（SBS 宽度是单眼的两倍）。
    static func outputSize(options: ConversionOptions,
                           sourceWidth: Int,
                           sourceHeight: Int,
                           maxOutputWidth: Int?) -> (width: Int, height: Int) {
        let scaled = scaledSourceSize(options: options,
                                      sourceWidth: sourceWidth,
                                      sourceHeight: sourceHeight,
                                      maxOutputWidth: maxOutputWidth)
        let multipliers = layoutMultipliers(options.outputLayout)
        return (scaled.width * multipliers.width, scaled.height * multipliers.height)
    }

    /// 源片太宽或太高时生成 ffmpeg 缩放滤镜。
    /// 按“成片宽度上限 + 16:9 包围盒高度”取最小缩放比。
    /// 用 Lanczos 和 accurate rounding，缩放后仍保持锐利；只缩不放。
    static func prescaleFilter(options: ConversionOptions,
                               sourceWidth: Int?,
                               sourceHeight: Int?,
                               maxOutputWidth: Int?) -> String? {
        guard let maxOutputWidth, maxOutputWidth > 0,
              let sourceWidth, sourceWidth > 0,
              let sourceHeight, sourceHeight > 0 else { return nil }
        let scale = outputScale(options: options,
                                sourceWidth: sourceWidth,
                                sourceHeight: sourceHeight,
                                maxOutputWidth: maxOutputWidth)
        guard scale < 0.999 else { return nil }
        let size = scaledSourceSize(options: options,
                                    sourceWidth: sourceWidth,
                                    sourceHeight: sourceHeight,
                                    maxOutputWidth: maxOutputWidth)
        return "scale=\(size.width):\(size.height):flags=lanczos+accurate_rnd"
    }

    /// 硬件编码器（VideoToolbox）不认 CRF，只能按码率工作。
    /// 这里把 CRF 折算成每像素比特数，再乘实际成片分辨率和帧率：
    /// 8K30 + CRF20 约 17 Mbps，CRF 每 +6 码率约减半，最高 30 Mbps。
    /// 不传这个值时 VideoToolbox 会按分辨率给一个很高的默认码率
    /// （实测 7680×2160 达到 54 Mbps）。
    public static func hardwareVideoBitrate(options: ConversionOptions,
                                            sourceWidth: Int,
                                            sourceHeight: Int,
                                            maxOutputWidth: Int?,
                                            fps: Double) -> Int? {
        guard sourceWidth > 0, sourceHeight > 0, fps > 0 else { return nil }
        let size = outputSize(options: options,
                              sourceWidth: sourceWidth,
                              sourceHeight: sourceHeight,
                              maxOutputWidth: maxOutputWidth)
        let bitsPerPixel = 0.035 * pow(2.0, (20.0 - Double(options.crf)) / 6.0)
        let clamped = min(max(bitsPerPixel, 0.012), 0.08)
        let effectiveFPS = min(fps, options.maxFPS)
        let rate = Double(size.width) * Double(size.height) * effectiveFPS * clamped
        return Int(min(max(rate, 2_000_000), 30_000_000).rounded())
    }

    /// 专家参数里可能已经有 --vf；把它和缩放滤镜合并，避免后者覆盖前者。
    static func mergingVideoFilter(into tokens: [String], scaleFilter: String?) -> [String] {
        guard let scaleFilter else { return tokens }
        var tokens = tokens
        // 专家参数以孤立的 --vf 结尾时，直接把缩放滤镜补成它的值。
        if tokens.last == "--vf" {
            tokens.append(scaleFilter)
            return tokens
        }
        var index = tokens.count - 1
        while index >= 0 {
            if tokens[index] == "--vf", index + 1 < tokens.count {
                let existing = tokens[index + 1]
                tokens[index + 1] = existing.isEmpty ? scaleFilter : existing + "," + scaleFilter
                return tokens
            }
            if tokens[index].hasPrefix("--vf=") {
                let existing = String(tokens[index].dropFirst(5))
                tokens[index] = "--vf"
                tokens.insert(existing.isEmpty ? scaleFilter : existing + "," + scaleFilter,
                              at: index + 1)
                return tokens
            }
            index -= 1
        }
        tokens += ["--vf", scaleFilter]
        return tokens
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
        for token in extra {
            if let flag = forbiddenExtraArg(in: token) {
                errors.append("专家参数不允许覆盖 \(flag)")
            }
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
