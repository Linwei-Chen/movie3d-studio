import Foundation

public enum PathRules {
    public static let videoExtensions: Set<String> = [
        "mp4", "mkv", "mov", "m4v", "avi", "webm", "ts", "m2ts",
        "mpg", "mpeg", "wmv", "flv", "3gp", "ogv",
    ]

    public static func expand(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    /// 只根据文件名判断，不访问磁盘。批量扫描文件夹时先用这个快速过滤，
    /// 已由 DirectoryEnumerator 确认是普通文件的 URL 不必再 fileExists。
    public static func isCandidateName(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard !name.hasPrefix(".") else { return false }
        let lower = name.lowercased()
        guard !lower.contains("_3d_sbs"), !lower.contains("[3d_sbs]"),
              !lower.contains(".part."), !lower.contains(".remux."),
              !lower.hasSuffix(".done"), !lower.hasSuffix(".log") else { return false }
        return videoExtensions.contains(url.pathExtension.lowercased())
    }

    public static func isCandidate(_ url: URL) -> Bool {
        guard isCandidateName(url) else { return false }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
              !isDir.boolValue else { return false }
        return true
    }

    public static func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    public static func outputURL(for source: URL,
                                 settings: AppSettings,
                                 presetName: String?,
                                 existing: Set<String> = []) -> URL? {
        let baseName = source.deletingPathExtension().lastPathComponent
        var dir: URL
        switch settings.outputDirMode {
        case .sameFolder:
            dir = source.deletingLastPathComponent()
        case .fixedFolder:
            dir = URL(fileURLWithPath: expand(settings.outputDir))
        }
        let template = settings.namingTemplate.isEmpty ? "{name}_3D_SBS.mp4" : settings.namingTemplate
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        var name = template
            .replacingOccurrences(of: "{name}", with: baseName)
            .replacingOccurrences(of: "{preset}", with: presetName ?? "preset")
            .replacingOccurrences(of: "{date}", with: formatter.string(from: Date()))
        if (name as NSString).pathExtension.isEmpty {
            name += ".mp4"
        }
        let candidate = dir.appendingPathComponent(name)
        let exists: (URL) -> Bool = { url in
            FileManager.default.fileExists(atPath: url.path) || existing.contains(url.path)
        }
        switch settings.collisionPolicy {
        case .skip:
            return exists(candidate) ? nil : candidate
        case .overwrite:
            return candidate
        case .autoRename:
            if !exists(candidate) { return candidate }
            let dir = candidate.deletingLastPathComponent()
            let base = candidate.deletingPathExtension().lastPathComponent
            let ext = candidate.pathExtension
            var index = 1
            while index <= 999 {
                let newURL = dir.appendingPathComponent("\(base) (\(index)).\(ext)")
                if !exists(newURL) { return newURL }
                index += 1
            }
            return nil
        }
    }

    public static func tempURL(for output: URL) -> URL {
        let stem = output.deletingPathExtension().lastPathComponent
        return output.deletingLastPathComponent()
            .appendingPathComponent(stem + ".part.mp4")
    }

    /// Very cheap completion check used before deciding to skip a queued file.
    public static func looksComplete(_ url: URL, minBytes: Int64 = 1_000_000) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return false }
        return size.int64Value >= minBytes
    }
}
