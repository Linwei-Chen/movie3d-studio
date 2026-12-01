import Testing
@testable import Movie3DCore

@Suite("CommandBuilder")
struct CommandBuilderTests {
    private func value(_ flag: String, in args: [String]) -> String? {
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    @Test("默认参数符合引擎约定")
    func defaultArgumentsMatchEngineContract() {
        var options = ConversionOptions()
        options.divergence = 2.5
        options.convergence = 0.45
        options.crf = 18
        options.batchSize = 8
        options.maxFPS = 30

        let args = CommandBuilder.iw3Arguments(options: options,
                                               input: "/tmp/in.mp4",
                                               output: "/tmp/out.mp4",
                                               sourceWidth: 1920)

        #expect(value("-i", in: args) == "/tmp/in.mp4")
        #expect(value("-o", in: args) == "/tmp/out.mp4")
        #expect(args.contains("--yes"))
        #expect(value("--depth-model", in: args) == "Any_V2_S")
        #expect(value("--method", in: args) == "row_flow")
        #expect(value("--synthetic-view", in: args) == "right")
        #expect(value("--divergence", in: args) == "2.5")
        #expect(value("--convergence", in: args) == "0.45")
        #expect(value("--batch-size", in: args) == "8")
        #expect(value("--max-fps", in: args) == "30")
        #expect(value("--crf", in: args) == "18")
        #expect(args.contains("--ema-normalize"))
        #expect(!args.contains("--scene-detect"))
        #expect(!args.contains("--tta"))
        #expect(!args.contains("-vc"), "1080p 默认编码器应交给引擎自动选择")
    }

    @Test("3D 强度与屏幕平面传给引擎")
    func stereoParametersAreForwarded() {
        var options = ConversionOptions()
        options.divergence = 1.8
        options.convergence = 0.35
        let args = CommandBuilder.iw3Arguments(options: options,
                                               input: "/tmp/in.mp4",
                                               output: "/tmp/out.mp4",
                                               sourceWidth: 1920)
        #expect(value("--divergence", in: args) == "1.8")
        #expect(value("--convergence", in: args) == "0.35")
    }

    @Test("4K 源自动选择 HEVC")
    func highResolutionSourceForcesHEVC() {
        let args = CommandBuilder.iw3Arguments(options: ConversionOptions(),
                                               input: "/tmp/in.mp4",
                                               output: "/tmp/out.mp4",
                                               sourceWidth: 3840)
        #expect(value("-vc", in: args) == "hevc_videotoolbox")
    }

    @Test("显式编码器、格式和时间区间")
    func explicitCodecAndLayoutFlags() {
        var options = ConversionOptions()
        options.videoCodec = .libx264
        options.outputLayout = .halfSBS
        options.sceneDetect = true
        options.tta = true
        options.startTime = "00:01:00"
        options.endTime = "00:02:30"
        options.resolution = 1440

        let args = CommandBuilder.iw3Arguments(options: options,
                                               input: "/tmp/in.mp4",
                                               output: "/tmp/out.mp4",
                                               sourceWidth: 1920)

        #expect(value("-vc", in: args) == "libx264")
        #expect(args.contains("--half-sbs"))
        #expect(args.contains("--scene-detect"))
        #expect(args.contains("--tta"))
        #expect(value("--start-time", in: args) == "00:01:00")
        #expect(value("--end-time", in: args) == "00:02:30")
        #expect(value("--resolution", in: args) == "1440")
    }

    @Test("专家参数支持引号")
    func extraArgumentsSupportQuotes() {
        var options = ConversionOptions()
        options.extraArgs = "--foo \"a b\" --bar 'c d' --empty"
        let args = CommandBuilder.iw3Arguments(options: options,
                                               input: "/tmp/in.mp4",
                                               output: "/tmp/out.mp4",
                                               sourceWidth: 1920)
        #expect(args.suffix(5).elementsEqual(["--foo", "a b", "--bar", "c d", "--empty"]))
    }

    @Test("转义引号解析")
    func splitArgumentsHandlesEscapedQuote() {
        let tokens = CommandBuilder.splitArguments(#"--name "a \"b\" c""#)
        #expect(tokens == ["--name", #"a "b" c"#])
    }

    @Test("越界参数会被拒绝")
    func validationCatchesOutOfRangeValues() {
        var options = ConversionOptions()
        options.divergence = 4
        options.crf = 60
        options.batchSize = 0
        options.maxFPS = 500

        let errors = CommandBuilder.validate(options)
        #expect(errors.count == 4)
    }

    @Test("专家参数不能覆盖输入输出")
    func validationRejectsOverridingInputOutput() {
        var options = ConversionOptions()
        options.extraArgs = "--crf 18 -o /tmp/other.mp4"
        let errors = CommandBuilder.validate(options)
        #expect(errors.contains { $0.contains("-o") })
    }

    @Test("专家参数不能覆盖批大小、分辨率和输出上限")
    func validationRejectsSafetyOverrides() {
        var options = ConversionOptions()
        options.extraArgs = "--batch-size 16 --resolution=1080 "
            + "--max-output-width 12288 --max-output-height=4320"
        let errors = CommandBuilder.validate(options)
        for flag in ["--batch-size", "--resolution",
                     "--max-output-width", "--max-output-height"] {
            #expect(errors.contains { $0.contains(flag) })
        }
    }

    @Test("1079 的深度分辨率按 14 对齐后仍触发限批")
    func depthThresholdRoundsLikeEngine() {
        var options = ConversionOptions()
        options.batchSize = 16
        options.resolution = 1079
        let args = CommandBuilder.iw3Arguments(options: options,
                                               input: "/tmp/in.mp4",
                                               output: "/tmp/out.mp4",
                                               sourceWidth: 1920,
                                               sourceHeight: 1080,
                                               maxOutputWidth: 0)
        #expect(value("--batch-size", in: args) == "1")
    }

    @Test("起止时间格式校验")
    func validationChecksTimeFormat() {
        var options = ConversionOptions()
        options.startTime = "01:30"
        options.endTime = "1:02:03.5"
        #expect(CommandBuilder.validate(options).isEmpty)

        options.endTime = "abc"
        #expect(CommandBuilder.validate(options).contains { $0.contains("结束时间") })
    }

    @Test("分辨率不能高于源片")
    func validationRejectsResolutionAboveSource() {
        var options = ConversionOptions()
        options.resolution = 2160
        let meta = VideoMeta(duration: 60, width: 1920, height: 1080,
                             fps: 24, videoCodec: "h264", audioCodecs: ["aac"],
                             sizeBytes: 1)
        let errors = CommandBuilder.validate(options, sourceMeta: meta)
        #expect(errors.contains { $0.contains("高于源片高度") })
    }
}
