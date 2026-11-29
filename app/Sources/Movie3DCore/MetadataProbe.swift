import Foundation

public enum ProbeError: LocalizedError {
    case toolMissing(String)
    case failed(String)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .toolMissing(let path): return "找不到 ffprobe：\(path)"
        case .failed(let message): return message
        case .invalid(let message): return message
        }
    }
}

public enum MetadataProbe {
    public static func probe(path: String, ffprobe: String) throws -> VideoMeta {
        guard FileManager.default.isExecutableFile(atPath: ffprobe) else {
            throw ProbeError.toolMissing(ffprobe)
        }
        let result = ProcessUtils.run(
            executable: ffprobe,
            arguments: ["-v", "error", "-print_format", "json",
                        "-show_format", "-show_streams", path],
            timeout: 90
        )
        guard result.code == 0 else {
            let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ProbeError.failed(message.isEmpty ? "ffprobe 退出码 \(result.code)" : message)
        }
        guard let data = result.stdout.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProbeError.invalid("无法解析 ffprobe 输出")
        }
        let format = root["format"] as? [String: Any] ?? [:]
        let streams = root["streams"] as? [[String: Any]] ?? []
        guard let video = streams.first(where: { ($0["codec_type"] as? String) == "video" }) else {
            throw ProbeError.invalid("文件里没有视频流")
        }

        var duration = double(format["duration"]) ?? 0
        if duration <= 0 {
            duration = streams.compactMap { double($0["duration"]) }.max() ?? 0
        }
        let width = int(video["width"]) ?? 0
        let height = int(video["height"]) ?? 0
        let fps = rational(video["avg_frame_rate"] as? String)
            ?? rational(video["r_frame_rate"] as? String) ?? 0
        let videoCodec = video["codec_name"] as? String ?? "unknown"
        let audioCodecs = streams
            .filter { ($0["codec_type"] as? String) == "audio" }
            .compactMap { $0["codec_name"] as? String }
        var size = int64(format["size"]) ?? 0
        if size <= 0,
           let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let number = attrs[.size] as? NSNumber {
            size = number.int64Value
        }
        let frames = int(video["nb_frames"])
        return VideoMeta(duration: duration, width: width, height: height,
                         fps: fps, videoCodec: videoCodec,
                         audioCodecs: audioCodecs, sizeBytes: size,
                         frameCount: frames)
    }

    private static func double(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    private static func int(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func int64(_ value: Any?) -> Int64? {
        if let i = value as? Int64 { return i }
        if let n = value as? NSNumber { return n.int64Value }
        if let s = value as? String { return Int64(s) }
        return nil
    }

    private static func rational(_ string: String?) -> Double? {
        guard let string, !string.isEmpty else { return nil }
        let parts = string.split(separator: "/")
        if parts.count == 2,
           let n = Double(parts[0]), let d = Double(parts[1]), d != 0 {
            return n / d
        }
        return Double(string)
    }
}
