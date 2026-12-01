import Foundation
import Testing
@testable import Movie3DCore

@Suite("PathRules")
final class PathRulesTests {
    private let tempDir: URL

    init() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("movie3d-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func touch(_ name: String) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: Data())
        return url
    }

    @Test("接受普通视频文件")
    func candidateAcceptsRegularVideo() throws {
        let url = try touch("movie.mkv")
        #expect(PathRules.isCandidate(url))
    }

    @Test("文件名过滤不访问磁盘")
    func candidateNameDoesNotRequireExistingFile() {
        let missing = tempDir.appendingPathComponent("not-yet-there.mkv")
        #expect(PathRules.isCandidateName(missing))
        #expect(!PathRules.isCandidate(missing))
        #expect(!PathRules.isCandidateName(tempDir.appendingPathComponent("movie_3D_SBS.mp4")))
    }

    @Test("拒绝已生成文件、临时文件和隐藏文件")
    func candidateRejectsGeneratedAndTemporaryFiles() throws {
        for name in ["movie_3D_SBS.mp4", "movie [3D_SBS].mp4",
                     "movie_3D_SBS.part.mp4", "movie.mp4.remux.mp4",
                     "notes.txt", ".hidden.mp4",
                     "stream.mp4.done", "server.log"] {
            let url = try touch(name)
            #expect(!PathRules.isCandidate(url), "不应接受 \(name)")
        }
    }

    @Test("输出命名使用模板和源目录")
    func outputUsesTemplateAndSameFolder() {
        var settings = AppSettings()
        settings.outputDirMode = .sameFolder
        settings.namingTemplate = "{name}_3D_SBS.mp4"
        let source = tempDir.appendingPathComponent("电影.mkv")

        let output = PathRules.outputURL(for: source, settings: settings, presetName: "标准电影")
        #expect(output?.lastPathComponent == "电影_3D_SBS.mp4")
        #expect(output?.deletingLastPathComponent().path == tempDir.path)
    }

    @Test("模板缺少扩展名时自动补 mp4")
    func outputAddsExtensionWhenTemplateHasNone() {
        var settings = AppSettings()
        settings.namingTemplate = "{name}-3d"
        let source = tempDir.appendingPathComponent("movie.mp4")
        let output = PathRules.outputURL(for: source, settings: settings, presetName: nil)
        #expect(output?.lastPathComponent == "movie-3d.mp4")
    }

    @Test("自动改名寻找下一个可用编号")
    func autoRenameFindsNextFreeName() {
        var settings = AppSettings()
        settings.collisionPolicy = .autoRename
        let source = tempDir.appendingPathComponent("movie.mp4")
        let first = tempDir.appendingPathComponent("movie_3D_SBS.mp4")
        let second = tempDir.appendingPathComponent("movie_3D_SBS (1).mp4")
        let output = PathRules.outputURL(for: source, settings: settings,
                                         presetName: nil,
                                         existing: [first.path, second.path])
        #expect(output?.lastPathComponent == "movie_3D_SBS (2).mp4")
    }

    @Test("跳过策略遇同名返回 nil")
    func skipCollisionReturnsNil() {
        var settings = AppSettings()
        settings.collisionPolicy = .skip
        let source = tempDir.appendingPathComponent("movie.mp4")
        let existing = tempDir.appendingPathComponent("movie_3D_SBS.mp4")
        let output = PathRules.outputURL(for: source, settings: settings,
                                         presetName: nil, existing: [existing.path])
        #expect(output == nil)
    }

    @Test("覆盖策略保留原路径")
    func overwriteCollisionReturnsOriginalPath() {
        var settings = AppSettings()
        settings.collisionPolicy = .overwrite
        let source = tempDir.appendingPathComponent("movie.mp4")
        let existing = tempDir.appendingPathComponent("movie_3D_SBS.mp4")
        let output = PathRules.outputURL(for: source, settings: settings,
                                         presetName: nil, existing: [existing.path])
        #expect(output?.path == existing.path)
    }

    @Test("临时文件使用 .part.mp4")
    func tempURLIsPartMp4() {
        let output = tempDir.appendingPathComponent("movie_3D_SBS.mp4")
        #expect(PathRules.tempURL(for: output).lastPathComponent == "movie_3D_SBS.part.mp4")
    }

    @Test("完成判断基于最小体积")
    func looksCompleteUsesMinimumSize() throws {
        let url = tempDir.appendingPathComponent("out.mp4")
        try Data(count: 32).write(to: url)
        #expect(!PathRules.looksComplete(url))
        #expect(PathRules.looksComplete(url, minBytes: 16))
    }
}

@Suite("格式化")
struct ModelFormattingTests {
    @Test("分辨率文案")
    func resolutionText() {
        let base = VideoMeta(duration: 60, width: 1920, height: 1080, fps: 24,
                             videoCodec: "h264", audioCodecs: [], sizeBytes: 0)
        #expect(base.resolutionText == "1080p 1920×1080")

        var fourK = base
        fourK.width = 3840
        fourK.height = 2160
        #expect(fourK.resolutionText == "4K+ 3840×2160")
    }

    @Test("时长与帧率文案")
    func durationAndFPSFormatting() {
        var meta = VideoMeta(duration: 61, width: 1920, height: 1080, fps: 23.976,
                             videoCodec: "h264", audioCodecs: [], sizeBytes: 0)
        #expect(meta.durationText == "1:01")
        #expect(meta.fpsText == "23.98 fps")

        meta.duration = 3661
        meta.fps = 60
        #expect(meta.durationText == "1:01:01")
        #expect(meta.fpsText == "60 fps")
    }

    @Test("时钟文案处理非法值")
    func clockFormattingHandlesInvalidValues() {
        #expect(TimeFormat.clock(65) == "01:05")
        #expect(TimeFormat.clock(3661) == "1:01:01")
        #expect(TimeFormat.clock(-1) == "—")
        #expect(TimeFormat.clock(.nan) == "—")
    }
}
