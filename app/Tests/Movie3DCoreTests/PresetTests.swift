import Testing
@testable import Movie3DCore

@Suite("预设")
struct PresetTests {
    @Test("快速预览不降成片分辨率，只限 1080p 深度批大小")
    func previewKeepsOutputResolution() {
        let preview = Preset.builtins.first { $0.id == "preview" }
        #expect(preview != nil)
        #expect(preview?.options.maxOutputWidth == nil, "预览仍跟随全局 8K 上限")
        #expect(preview?.options.resolution == 1080)
        #expect(preview?.options.batchSize == 1, "1080p 深度必须单帧批")
    }
}
