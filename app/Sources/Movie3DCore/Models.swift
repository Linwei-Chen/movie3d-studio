import Foundation

// MARK: - Job state

public enum JobState: String, Codable, CaseIterable, Sendable {
    case queued, running, paused, done, failed, canceled, interrupted, skipped

    public var displayName: String {
        switch self {
        case .queued: return "排队中"
        case .running: return "转换中"
        case .paused: return "已暂停"
        case .done: return "已完成"
        case .failed: return "失败"
        case .canceled: return "已取消"
        case .interrupted: return "已中断"
        case .skipped: return "已跳过"
        }
    }

    public var isTerminal: Bool {
        switch self {
        case .done, .failed, .canceled, .interrupted, .skipped: return true
        default: return false
        }
    }

    public var isActive: Bool { self == .running || self == .paused }
}

// MARK: - Options

public enum OutputLayout: String, Codable, CaseIterable, Sendable {
    case sbs, halfSBS, tb, halfTB, anaglyph, vr180

    public var displayName: String {
        switch self {
        case .sbs: return "左右全宽 SBS"
        case .halfSBS: return "左右半宽 Half SBS"
        case .tb: return "上下全高 TB"
        case .halfTB: return "上下半高 Half TB"
        case .anaglyph: return "红蓝 Anaglyph"
        case .vr180: return "VR180"
        }
    }
}

public enum VideoCodecChoice: String, Codable, CaseIterable, Sendable {
    case auto, hevc_videotoolbox, libsvtav1, libx264, h264_videotoolbox

    public var displayName: String {
        switch self {
        case .auto: return "自动（4K 用 HEVC）"
        case .hevc_videotoolbox: return "HEVC（硬件，4K 推荐）"
        case .libsvtav1: return "AV1（软件，体积最小）"
        case .libx264: return "H.264（软件，兼容最好）"
        case .h264_videotoolbox: return "H.264（硬件，画质一般）"
        }
    }
}

public struct ConversionOptions: Codable, Equatable, Sendable {
    public var divergence: Double = 2.0
    public var convergence: Double = 0.5
    public var depthModel: String = "Any_V2_S"
    public var method: String = "row_flow"
    public var crf: Int = 20
    public var batchSize: Int = 16
    public var maxFPS: Double = 60
    public var resolution: Int? = nil
    /// 成片总宽度上限（SBS 会算上左右两眼的宽度）。
    /// nil = 跟随设置；0 = 不限制；>0 = 超过时先缩放到一半宽度再转换。
    public var maxOutputWidth: Int? = nil
    public var videoCodec: VideoCodecChoice = .auto
    public var encoderPreset: String = "medium"
    public var emaNormalize: Bool = true
    public var sceneDetect: Bool = false
    public var tta: Bool = false
    public var outputLayout: OutputLayout = .sbs
    public var startTime: String? = nil
    public var endTime: String? = nil
    public var extraArgs: String = ""
    /// Output goes to the Quest stream directory and stays fragmented for live playback.
    public var stream: Bool = false

    public init() {}

    public var depthModelChoices: [String] {
        ["Any_V2_S", "Distill_Any_S", "Any_V3_Mono", "VDA_Stream_S"]
    }

    public var methodChoices: [String] {
        ["row_flow", "row_flow_v3", "row_flow_sym", "mlbw_l4"]
    }
}

// MARK: - Media metadata

public struct VideoMeta: Codable, Equatable, Sendable {
    public var duration: Double
    public var width: Int
    public var height: Int
    public var fps: Double
    public var videoCodec: String
    public var audioCodecs: [String]
    public var sizeBytes: Int64
    public var frameCount: Int?

    public init(duration: Double, width: Int, height: Int, fps: Double,
                videoCodec: String, audioCodecs: [String], sizeBytes: Int64,
                frameCount: Int? = nil) {
        self.duration = duration
        self.width = width
        self.height = height
        self.fps = fps
        self.videoCodec = videoCodec
        self.audioCodecs = audioCodecs
        self.sizeBytes = sizeBytes
        self.frameCount = frameCount
    }

    public var resolutionText: String {
        if width >= 3000 { return "4K+ \(width)×\(height)" }
        if height >= 2000 { return "1440p \(width)×\(height)" }
        if height >= 1000 { return "1080p \(width)×\(height)" }
        return "\(width)×\(height)"
    }

    public var durationText: String {
        let s = Int(duration.rounded())
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%d:%02d", m, sec)
    }

    public var fpsText: String {
        let v = (fps * 100).rounded() / 100
        return v.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f fps", v) : String(format: "%.2f fps", v)
    }

    public var sizeText: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

// MARK: - Progress

public struct JobProgress: Codable, Equatable, Sendable {
    public var framesDone: Int = 0
    public var framesTotal: Int = 0
    public var fps: Double = 0
    public var etaSeconds: Double = 0
    public var elapsedSeconds: Double = 0
    public var outputBytes: Int64 = 0

    public init() {}

    public var percent: Double {
        guard framesTotal > 0 else { return 0 }
        return min(100, Double(framesDone) / Double(framesTotal) * 100)
    }

    public var percentText: String { String(format: "%.0f%%", percent) }

    public var etaText: String {
        guard etaSeconds.isFinite, etaSeconds > 0, etaSeconds < 86400 * 4 else { return "—" }
        let s = Int(etaSeconds.rounded())
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%02d:%02d", m, sec)
    }
}

// MARK: - Job

public struct Job: Identifiable, Codable, Equatable {
    public var id: UUID = UUID()
    public var sourcePath: String
    public var outputPath: String
    public var tempPath: String
    public var meta: VideoMeta?
    public var options: ConversionOptions
    public var presetName: String?
    public var state: JobState = .queued
    public var progress = JobProgress()
    public var createdAt: Date = Date()
    public var startedAt: Date?
    public var finishedAt: Date?
    public var errorMessage: String?
    public var warningMessage: String?
    public var logPath: String
    public var attempts: Int = 0

    public init(sourcePath: String, outputPath: String, tempPath: String,
                options: ConversionOptions, presetName: String?, logPath: String) {
        self.sourcePath = sourcePath
        self.outputPath = outputPath
        self.tempPath = tempPath
        self.options = options
        self.presetName = presetName
        self.logPath = logPath
    }

    public var sourceURL: URL { URL(fileURLWithPath: sourcePath) }
    public var outputURL: URL { URL(fileURLWithPath: outputPath) }
    public var displayName: String { sourceURL.lastPathComponent }

    public var statusDetail: String {
        switch state {
        case .queued: return "等待开始"
        case .running: return progress.percentText + " · " + String(format: "%.1f fps", progress.fps)
        case .paused: return "已暂停 · " + progress.percentText
        case .done: return "输出 " + ByteCountFormatter.string(fromByteCount: progress.outputBytes, countStyle: .file)
        case .failed: return errorMessage ?? "转换失败"
        case .canceled: return "已取消"
        case .interrupted: return "上次退出时中断"
        case .skipped: return "已跳过（输出已存在）"
        }
    }

    public var metaLine: String {
        guard let m = meta else { return "读取信息…" }
        return "\(m.resolutionText) · \(m.durationText) · \(m.fpsText) · \(m.sizeText)"
    }
}

// MARK: - Presets

public struct Preset: Identifiable, Codable, Equatable {
    public var id: String
    public var name: String
    public var builtin: Bool
    public var options: ConversionOptions

    public init(id: String, name: String, builtin: Bool, options: ConversionOptions) {
        self.id = id
        self.name = name
        self.builtin = builtin
        self.options = options
    }

    public static var builtins: [Preset] {
        var standard = ConversionOptions()
        standard.divergence = 2.0
        standard.crf = 20
        standard.batchSize = 16

        var immersive = standard
        immersive.divergence = 2.5
        immersive.convergence = 0.45

        var gentle = standard
        gentle.divergence = 1.5
        gentle.convergence = 0.55

        var animation = standard
        animation.divergence = 2.2
        animation.crf = 18

        var preview = standard
        preview.crf = 26
        preview.resolution = 1080
        // 1080p 深度模型的注意力矩阵单帧约 2.8 GB，16 帧批会到 45 GB 以上。
        // 只限批大小，不降成片分辨率；预览仍跟随全局 8K 上限。
        preview.batchSize = 1
        preview.endTime = "00:05:00"

        var quality = standard
        quality.depthModel = "VDA_Stream_S"
        quality.crf = 16
        quality.batchSize = 4
        quality.sceneDetect = true

        var stream = standard
        stream.divergence = 2.2
        stream.stream = true

        return [
            Preset(id: "standard", name: "标准电影", builtin: true, options: standard),
            Preset(id: "immersive", name: "强沉浸", builtin: true, options: immersive),
            Preset(id: "gentle", name: "柔和自然", builtin: true, options: gentle),
            Preset(id: "animation", name: "动画 / CG", builtin: true, options: animation),
            Preset(id: "preview", name: "快速预览（前 5 分钟）", builtin: true, options: preview),
            Preset(id: "quality", name: "高质量收藏（慢）", builtin: true, options: quality),
            Preset(id: "stream", name: "Quest 边转边播", builtin: true, options: stream),
        ]
    }
}

// MARK: - Settings

public enum OutputDirMode: String, Codable, CaseIterable, Sendable {
    case sameFolder, fixedFolder

    public var displayName: String {
        switch self {
        case .sameFolder: return "与源文件同目录"
        case .fixedFolder: return "统一输出目录"
        }
    }
}

public enum CollisionPolicy: String, Codable, CaseIterable, Sendable {
    case autoRename, skip, overwrite

    public var displayName: String {
        switch self {
        case .autoRename: return "自动改名（推荐）"
        case .skip: return "跳过"
        case .overwrite: return "覆盖（需确认）"
        }
    }
}

public enum FailurePolicy: String, Codable, CaseIterable, Sendable {
    case skip, stop

    public var displayName: String {
        switch self {
        case .skip: return "跳过失败项，继续队列"
        case .stop: return "失败后停止队列"
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var pythonPath: String = AppSettings.defaultPython
    public var nunifPath: String = AppSettings.defaultNunif
    public var ffmpegPath: String = AppSettings.defaultFFmpeg
    public var ffprobePath: String = AppSettings.defaultFFprobe
    public var adbPath: String = AppSettings.defaultADB

    public var outputDirMode: OutputDirMode = .sameFolder
    public var outputDir: String = AppSettings.defaultOutputDir
    public var namingTemplate: String = "{name}_3D_SBS.mp4"
    public var collisionPolicy: CollisionPolicy = .autoRename

    public var defaultPresetID: String = "standard"
    /// 成片最大宽度。nil 表示旧状态文件，加载时会迁移成 7680；
    /// 0 表示不限制；>0 表示超过时先缩放再转换。
    public var maxOutputWidth: Int? = nil
    public var failurePolicy: FailurePolicy = .skip
    public var preventSleep: Bool = true
    /// 平均 GPU 占用比例（0.01–1.0）。nil 表示旧状态文件，按 100% 处理。
    public var gpuShare: Double?
    /// 前台优先模式：使用其他应用时自动降速，空闲时逐步恢复全速。
    public var gpuAuto: Bool?

    public var streamPort: Int = 8090
    public var streamDir: String = AppSettings.defaultStreamDir
    public var streamBindLAN: Bool = true
    public var streamAutoStart: Bool = true

    public init() {}

    /// 实际使用的 GPU 占用比例，兼容没有该字段的旧状态。
    public var gpuShareFraction: Double {
        let value = gpuShare ?? 1.0
        return min(max(value, 0.01), 1.0)
    }

    public var gpuAutoEnabled: Bool { gpuAuto ?? false }

    public static var defaultPython: String {
        NSHomeDirectory() + "/miniforge3/envs/iw3/bin/python"
    }
    public static var defaultNunif: String { NSHomeDirectory() + "/tools/nunif" }
    public static var defaultFFmpeg: String {
        NSHomeDirectory() + "/miniforge3/envs/iw3/bin/ffmpeg"
    }
    public static var defaultFFprobe: String {
        NSHomeDirectory() + "/miniforge3/envs/iw3/bin/ffprobe"
    }
    public static var defaultADB: String { NSHomeDirectory() + "/tools/platform-tools/adb" }
    public static var defaultOutputDir: String { NSHomeDirectory() + "/Movies/Movie3D" }
    public static var defaultStreamDir: String {
        NSHomeDirectory() + "/Movies/Movie3D Studio/Stream"
    }
}

// MARK: - Small helpers

public enum TimeFormat {
    public static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let s = Int(seconds.rounded())
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, sec) }
        return String(format: "%02d:%02d", m, sec)
    }
}
