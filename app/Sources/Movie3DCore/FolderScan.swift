import Foundation

/// 文件夹导入的枚举逻辑。放在 Core 里，便于单测，也避免 App 主线程直接遍历大目录。
public enum FolderScan {
    public static func candidates(in url: URL, recursive: Bool) -> [URL] {
        let options: FileManager.DirectoryEnumerationOptions = recursive
            ? [.skipsHiddenFiles]
            : [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.isRegularFileKey], options: options) else {
            return []
        }

        var found: [URL] = []
        for case let file as URL in enumerator {
            guard PathRules.isCandidateName(file) else { continue }
            // 枚举时已经请求了 isRegularFile，这里读缓存值，避免再次 fileExists。
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            found.append(file)
        }
        found.sort {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        return found
    }
}
