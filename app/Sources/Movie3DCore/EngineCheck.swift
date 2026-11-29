import Foundation

public enum CheckStatus: String, Sendable {
    case ok, warn, fail
}

public struct CheckItem: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let status: CheckStatus
    public let fix: String?

    public init(id: String, title: String, detail: String,
                status: CheckStatus, fix: String? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.status = status
        self.fix = fix
    }
}

public struct EngineReport: Sendable {
    public let items: [CheckItem]

    public var canRun: Bool { !items.contains { $0.status == .fail } }
    public var hasWarnings: Bool { items.contains { $0.status == .warn } }
    public var failedTitles: [String] {
        items.filter { $0.status == .fail }.map(\.title)
    }
}

public enum EngineCheck {
    public static let expectedCommit = "b1286b2"

    public static func run(settings: AppSettings) -> EngineReport {
        var items: [CheckItem] = []
        let fm = FileManager.default
        let python = PathRules.expand(settings.pythonPath)
        let nunif = PathRules.expand(settings.nunifPath)
        let ffmpeg = PathRules.expand(settings.ffmpegPath)
        let ffprobe = PathRules.expand(settings.ffprobePath)
        let adb = PathRules.expand(settings.adbPath)

        // Python
        if fm.isExecutableFile(atPath: python) {
            let version = ProcessUtils.run(executable: python, arguments: ["--version"], timeout: 10)
            let text = (version.stdout + version.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            items.append(CheckItem(id: "python", title: "Python 环境",
                                   detail: text.isEmpty ? python : text,
                                   status: .ok))
        } else {
            items.append(CheckItem(id: "python", title: "Python 环境",
                                   detail: "找不到 \(python)", status: .fail,
                                   fix: "在“设置 → 环境”中选择 conda iw3 环境的 python"))
        }

        // Engine
        let iw3Dir = nunif + "/iw3"
        if fm.fileExists(atPath: iw3Dir) {
            items.append(CheckItem(id: "engine", title: "iw3 引擎",
                                   detail: nunif, status: .ok))
        } else {
            items.append(CheckItem(id: "engine", title: "iw3 引擎",
                                   detail: "找不到 \(iw3Dir)", status: .fail,
                                   fix: "在“设置 → 环境”中选择 nunif 仓库目录"))
        }

        // ffmpeg / ffprobe
        for (id, title, path) in [("ffmpeg", "FFmpeg", ffmpeg),
                                  ("ffprobe", "FFprobe", ffprobe)] {
            if fm.isExecutableFile(atPath: path) {
                items.append(CheckItem(id: id, title: title, detail: path, status: .ok))
            } else {
                items.append(CheckItem(id: id, title: title,
                                       detail: "找不到 \(path)", status: .fail,
                                       fix: "路径通常与 Python 在同一 bin 目录"))
            }
        }

        // Runtime import + MPS
        if fm.isExecutableFile(atPath: python), fm.fileExists(atPath: iw3Dir) {
            let script = """
            import os, sys
            sys.path.insert(0, os.environ["M3D_NUNIF"])
            import torch
            print("MPS=" + ("1" if torch.backends.mps.is_available() else "0"))
            import av
            print("AV=" + av.__version__)
            import iw3
            print("IW3=ok")
            """
            let pyDir = URL(fileURLWithPath: python).deletingLastPathComponent().path
            let envPath = pyDir + ":" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")
            let result = ProcessUtils.run(
                executable: python,
                arguments: ["-c", script],
                cwd: nunif,
                environment: ["M3D_NUNIF": nunif, "PATH": envPath],
                timeout: 90
            )
            if result.code == 0, result.stdout.contains("MPS=1"), result.stdout.contains("IW3=ok") {
                let avVersion = result.stdout
                    .split(separator: "\n")
                    .first(where: { $0.hasPrefix("AV=") })?
                    .replacingOccurrences(of: "AV=", with: "") ?? "av"
                items.append(CheckItem(id: "mps", title: "GPU / MPS",
                                       detail: "Metal 加速可用 · PyAV \(avVersion)",
                                       status: .ok))
            } else {
                let tail = (result.stderr.isEmpty ? result.stdout : result.stderr)
                    .split(separator: "\n").suffix(3).joined(separator: " ")
                items.append(CheckItem(id: "mps", title: "GPU / MPS",
                                       detail: "Python 运行时检查失败：\(tail)", status: .fail,
                                       fix: "确认 iw3 环境依赖完整（torch / av / iw3），可在终端运行 setup.sh"))
            }
        }

        // Patches
        let utilsPath = nunif + "/iw3/utils.py"
        let processorPath = nunif + "/nunif/utils/video/processor.py"
        let utilsText = (try? String(contentsOfFile: utilsPath, encoding: .utf8)) ?? ""
        let processorText = (try? String(contentsOfFile: processorPath, encoding: .utf8)) ?? ""
        let fragOK = utilsText.contains("frag_keyframe+empty_moov")
        let inplaceOK = processorText.contains("write in place")
        if fragOK && inplaceOK {
            items.append(CheckItem(id: "patches", title: "引擎补丁",
                                   detail: "分片 MP4 + 原地写入已应用", status: .ok))
        } else {
            items.append(CheckItem(id: "patches", title: "引擎补丁",
                                   detail: "缺少补丁（边转边播/半成品处理会受影响）",
                                   status: .warn,
                                   fix: "在 video3d 目录运行 patches/apply.sh"))
        }

        // Commit
        if fm.isExecutableFile(atPath: "/usr/bin/git") {
            let r = ProcessUtils.run(executable: "/usr/bin/git",
                                     arguments: ["-C", nunif, "rev-parse", "--short", "HEAD"],
                                     timeout: 10)
            let commit = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if commit.isEmpty {
                items.append(CheckItem(id: "commit", title: "引擎版本",
                                       detail: "无法读取 git commit", status: .warn))
            } else if commit == expectedCommit {
                items.append(CheckItem(id: "commit", title: "引擎版本",
                                       detail: "nunif \(commit)", status: .ok))
            } else {
                items.append(CheckItem(id: "commit", title: "引擎版本",
                                       detail: "nunif \(commit)（预期 \(expectedCommit)）",
                                       status: .warn,
                                       fix: "升级过引擎？请先跑一遍 patches/apply.sh 和基准测试"))
            }
        }

        // adb (optional)
        if fm.isExecutableFile(atPath: adb) {
            items.append(CheckItem(id: "adb", title: "ADB（Quest USB）",
                                   detail: adb, status: .ok))
        } else {
            items.append(CheckItem(id: "adb", title: "ADB（Quest USB）",
                                   detail: "未找到 adb，局域网观看不受影响",
                                   status: .warn))
        }

        // Disk
        let outPath = settings.outputDirMode == .fixedFolder
            ? PathRules.expand(settings.outputDir) : NSHomeDirectory()
        let outURL = URL(fileURLWithPath: outPath)
        if let values = try? outURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let free = values.volumeAvailableCapacityForImportantUsage {
            let text = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            if free < 3_000_000_000 {
                items.append(CheckItem(id: "disk", title: "磁盘空间",
                                       detail: "仅剩 \(text)", status: .fail,
                                       fix: "清理磁盘或更换输出目录"))
            } else if free < 20_000_000_000 {
                items.append(CheckItem(id: "disk", title: "磁盘空间",
                                       detail: "剩余 \(text)，4K 长片可能不够", status: .warn))
            } else {
                items.append(CheckItem(id: "disk", title: "磁盘空间",
                                       detail: "剩余 \(text)", status: .ok))
            }
        }

        // Models
        let modelsDir = nunif + "/iw3/pretrained_models"
        if fm.fileExists(atPath: modelsDir) {
            items.append(CheckItem(id: "models", title: "深度模型",
                                   detail: "模型目录就绪；缺失的模型首次运行会自动下载",
                                   status: .ok))
        } else {
            items.append(CheckItem(id: "models", title: "深度模型",
                                   detail: "模型目录不存在，首次转换需要联网下载", status: .warn))
        }

        return EngineReport(items: items)
    }
}
