import Testing
@testable import Movie3DCore

@Suite("输出宽度限制")
struct OutputWidthTests {
    private func value(_ flag: String, in args: [String]) -> String? {
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    private func arguments(_ options: ConversionOptions = ConversionOptions(),
                           width: Int, height: Int, limit: Int?) -> [String] {
        CommandBuilder.iw3Arguments(options: options,
                                    input: "/tmp/in.mp4",
                                    output: "/tmp/out.mp4",
                                    sourceWidth: width,
                                    sourceHeight: height,
                                    maxOutputWidth: limit)
    }

    @Test("6K 源片限制到 8K 宽时先缩放到 3840×2160")
    func sixKSourceIsPrescaledFor8KOutput() {
        let args = arguments(width: 6144, height: 3456, limit: 7680)
        #expect(value("--vf", in: args) == "scale=3840:2160:flags=lanczos+accurate_rnd")
        #expect(value("--max-output-width", in: args) == "7680")
        #expect(value("--max-output-height", in: args) == "4320")
        #expect(args.contains("--keep-aspect-ratio"))
    }

    @Test("4K 源的 SBS 正好 7680 宽，不做缩放")
    func fourKSourceNeedsNoPrescale() {
        let args = arguments(width: 3840, height: 2160, limit: 7680)
        #expect(value("--vf", in: args) == nil)
        #expect(value("--max-output-width", in: args) == "7680")
    }

    @Test("1080p 源片不受 8K 上限影响")
    func fullHDSourceNeedsNoPrescale() {
        let args = arguments(width: 1920, height: 1080, limit: 7680)
        #expect(value("--vf", in: args) == nil)
    }

    @Test("自动模式不加任何限制参数")
    func autoModeAddsNoLimit() {
        let args = arguments(width: 6144, height: 3456, limit: 0)
        #expect(value("--vf", in: args) == nil)
        #expect(value("--max-output-width", in: args) == nil)
        #expect(value("--max-output-height", in: args) == nil)
        #expect(!args.contains("--keep-aspect-ratio"))
    }

    @Test("Half SBS 成片宽度不翻倍，6K 源片不需要缩放")
    func halfSBSUsesSingleEyeWidth() {
        var options = ConversionOptions()
        options.outputLayout = .halfSBS
        let args = arguments(options, width: 6144, height: 3456, limit: 7680)
        #expect(value("--vf", in: args) == nil)
    }

    @Test("奇数高度会向下取偶，避免编码器拒绝")
    func oddHeightIsRoundedDownToEven() {
        let args = arguments(width: 4096, height: 2160, limit: 7680)
        #expect(value("--vf", in: args) == "scale=3840:2024:flags=lanczos+accurate_rnd")
    }

    @Test("专家参数里的 --vf 会与缩放滤镜合并")
    func existingVideoFilterIsMerged() {
        var options = ConversionOptions()
        options.extraArgs = "--vf crop=3840:1600:0:280"
        let args = arguments(options, width: 6144, height: 3456, limit: 7680)
        #expect(value("--vf", in: args)
                == "crop=3840:1600:0:280,scale=3840:2160:flags=lanczos+accurate_rnd")
    }

    @Test("--vf=... 的写法也能合并")
    func equalsFormVideoFilterIsMerged() {
        var options = ConversionOptions()
        options.extraArgs = "--vf=eq=contrast=1.05"
        let args = arguments(options, width: 6144, height: 3456, limit: 7680)
        #expect(value("--vf", in: args)
                == "eq=contrast=1.05,scale=3840:2160:flags=lanczos+accurate_rnd")
    }

    @Test("8K 源片限制到 8K 宽时缩放一半")
    func eightKSourceIsHalved() {
        let args = arguments(width: 7680, height: 4320, limit: 7680)
        #expect(value("--vf", in: args) == "scale=3840:2160:flags=lanczos+accurate_rnd")
    }

    @Test("上下并排 6K 会先按 8K 包围盒的高度缩放")
    func tbSourceRespectsHeightLimit() {
        var options = ConversionOptions()
        options.outputLayout = .tb
        let args = arguments(options, width: 6144, height: 3456, limit: 7680)
        #expect(value("--vf", in: args) == "scale=3840:2160:flags=lanczos+accurate_rnd")
        #expect(value("--max-output-height", in: args) == "4320")
    }

    @Test("AV1 编码器透传给 iw3")
    func av1CodecIsForwarded() {
        var options = ConversionOptions()
        options.videoCodec = .libsvtav1
        let args = arguments(options, width: 3840, height: 2160, limit: 7680)
        #expect(value("-vc", in: args) == "libsvtav1")
    }

    @Test("硬件编码码率按成片分辨率和 CRF 折算")
    func hardwareBitrateTracksOutputSize() {        // 4K 源片的 SBS 成片是 7680×2160，30fps，CRF20。
        let rate = CommandBuilder.hardwareVideoBitrate(
            options: ConversionOptions(),
            sourceWidth: 3840, sourceHeight: 2160,
            maxOutputWidth: 7680, fps: 30)
        #expect(rate == 17_418_240)

        // 6K 源片预缩放后也是 7680×2160，码率相同。
        let sixK = CommandBuilder.hardwareVideoBitrate(
            options: ConversionOptions(),
            sourceWidth: 6144, sourceHeight: 3456,
            maxOutputWidth: 7680, fps: 30)
        #expect(sixK == 17_418_240)
    }

    @Test("CRF 越大硬件码率越低，8K60 有 30Mbps 上限")
    func hardwareBitrateHonorsCRFAndCap() {
        var small = ConversionOptions()
        small.crf = 26
        let smallRate = CommandBuilder.hardwareVideoBitrate(
            options: small,
            sourceWidth: 3840, sourceHeight: 2160,
            maxOutputWidth: 7680, fps: 30)
        #expect(smallRate == 8_709_120)

        let capped = CommandBuilder.hardwareVideoBitrate(
            options: ConversionOptions(),
            sourceWidth: 7680, sourceHeight: 4320,
            maxOutputWidth: 7680, fps: 60)
        #expect(capped == 30_000_000)
    }

    @Test("8K SBS 成片把批大小压到 4，避免显存峰值")
    func largeSBSCapsBatchSize() {
        var options = ConversionOptions()
        options.batchSize = 16
        let args = arguments(options, width: 3840, height: 2160, limit: 7680)
        #expect(value("--batch-size", in: args) == "4")
    }

    @Test("4K TB 按长边 4320 也算大尺寸，批大小压到 4")
    func tallTBCapsBatchSize() {
        var options = ConversionOptions()
        options.outputLayout = .tb
        options.batchSize = 16
        let args = arguments(options, width: 3840, height: 2160, limit: 7680)
        #expect(value("--batch-size", in: args) == "4")
    }

    @Test("用户显式设置的小批不会被放大")
    func explicitSmallBatchIsKept() {
        var options = ConversionOptions()
        options.batchSize = 2
        let args = arguments(options, width: 3840, height: 2160, limit: 7680)
        #expect(value("--batch-size", in: args) == "2")
    }

    @Test("1080p 成片保持用户设置的批大小")
    func smallOutputKeepsBatchSize() {
        var options = ConversionOptions()
        options.batchSize = 16
        let args = arguments(options, width: 1920, height: 1080, limit: 7680)
        #expect(value("--batch-size", in: args) == "16")
    }

    @Test("1080p 深度分辨率把批大小压到 1，避免注意力矩阵爆内存")
    func highResolutionDepthCapsBatchSize() {
        var options = ConversionOptions()
        options.batchSize = 16
        options.resolution = 1080
        let args = arguments(options, width: 3840, height: 2160, limit: 7680)
        #expect(value("--batch-size", in: args) == "1")
    }

    @Test("720p 深度分辨率保留用户批大小")
    func lowerDepthResolutionKeepsBatchSize() {
        var options = ConversionOptions()
        options.batchSize = 16
        options.resolution = 720
        let args = arguments(options, width: 1920, height: 1080, limit: 7680)
        #expect(value("--batch-size", in: args) == "16")
    }

    @Test("专家参数以孤立 --vf 结尾时补上缩放滤镜")
    func danglingVideoFilterGetsScaleValue() {
        var options = ConversionOptions()
        options.extraArgs = "--vf"
        let args = arguments(options, width: 6144, height: 3456, limit: 7680)
        #expect(value("--vf", in: args) == "scale=3840:2160:flags=lanczos+accurate_rnd")
        #expect(args.filter { $0 == "--vf" }.count == 1)
    }

    @Test("没有源尺寸信息时仍按 1080p 深度分辨率限批")
    func depthCapDoesNotRequireSourceSize() {
        var options = ConversionOptions()
        options.batchSize = 16
        options.resolution = 1080
        let args = CommandBuilder.iw3Arguments(options: options,
                                               input: "/tmp/in.mp4",
                                               output: "/tmp/out.mp4",
                                               sourceWidth: nil,
                                               sourceHeight: nil,
                                               maxOutputWidth: 7680)
        #expect(value("--batch-size", in: args) == "1")
    }
}
