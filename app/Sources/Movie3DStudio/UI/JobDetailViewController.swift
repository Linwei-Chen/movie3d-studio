import AppKit
import Movie3DCore

final class JobDetailViewController: NSViewController {
    private let model: AppModel
    private let jobID: UUID

    private let nameLabel = Theme.label("", size: 20, weight: .bold)
    private let badge = BadgeView()
    private let closeButton = Theme.button("关闭", target: nil, action: nil)
    private let scrollStack = ScrollStackView()

    private let resolutionValue = Theme.label("—", size: 12)
    private let durationValue = Theme.label("—", size: 12)
    private let fpsValue = Theme.label("—", size: 12)
    private let codecValue = Theme.label("—", size: 12)
    private let audioValue = Theme.label("—", size: 12)
    private let sizeValue = Theme.label("—", size: 12)
    private let sourcePathLabel = Theme.wrappedLabel("", size: 11, color: .tertiaryLabelColor)

    private let presetPopup = Theme.popup([])
    private lazy var divergenceSlider: NSSlider = {
        let slider = NSSlider(value: 2, minValue: 0, maxValue: 3, target: self, action: #selector(sliderChanged))
        slider.isContinuous = true
        return slider
    }()
    private lazy var convergenceSlider: NSSlider = {
        let slider = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: self, action: #selector(sliderChanged))
        slider.isContinuous = true
        return slider
    }()
    private let divergenceValue = Theme.mono("2.0", size: 11, color: .labelColor)
    private let convergenceValue = Theme.mono("0.50", size: 11, color: .labelColor)
    private lazy var crfStepper: NSStepper = {
        makeStepper(value: 20, min: 0, max: 51)
    }()
    private lazy var batchStepper: NSStepper = {
        makeStepper(value: 16, min: 1, max: 64)
    }()
    private lazy var fpsStepper: NSStepper = {
        makeStepper(value: 60, min: 1, max: 240)
    }()
    private let crfValue = Theme.mono("20", size: 11, color: .labelColor)
    private let batchValue = Theme.mono("16", size: 11, color: .labelColor)
    private let batchHintLabel = Theme.label("16 是本机实测甜点", size: 10,
                                             color: .tertiaryLabelColor)
    private let fpsValueLabel = Theme.mono("60", size: 11, color: .labelColor)

    private let depthPopup = Theme.popup(["Any_V2_S", "Distill_Any_S", "Any_V3_Mono", "VDA_Stream_S"])
    private let methodPopup = Theme.popup(["row_flow", "row_flow_v3", "row_flow_sym", "mlbw_l4"])
    private let layoutPopup = Theme.popup(OutputLayout.allCases.map(\.displayName))
    private let resolutionPopup = Theme.popup(["跟随源片", "1080p", "1440p", "2160p"])
    private let outputLimitPopup = Theme.popup(
        ["跟随设置", "自动（不限制）", "8K · 7680", "6K · 5760", "4K · 3840"])
    private let codecPopup = Theme.popup(VideoCodecChoice.allCases.map(\.displayName))

    private let emaCheck = Theme.checkbox("时序归一化（减少闪烁）", target: nil, action: nil)
    private let sceneCheck = Theme.checkbox("场景检测（切镜头时重置深度）", target: nil, action: nil)
    private let ttaCheck = Theme.checkbox("TTA 增强（更稳、更慢）", target: nil, action: nil)
    private let streamCheck = Theme.checkbox("边转边播（输出到串流目录）", target: nil, action: nil)

    private let startField = Theme.textField("", mono: true)
    private let endField = Theme.textField("", mono: true)
    private let extraField = Theme.textField("", mono: true)
    private let applyStatus = Theme.label("", size: 11, color: .secondaryLabelColor)

    private let outputPathLabel = Theme.wrappedLabel("", size: 11, color: .secondaryLabelColor)
    private let outputSizeLabel = Theme.mono("", size: 11)
    private let warningLabel = Theme.wrappedLabel("", size: 11, color: .systemOrange)
    private let errorLabel = Theme.wrappedLabel("", size: 11, color: .systemRed)
    private lazy var revealButton = Theme.button("在 Finder 显示", target: self, action: #selector(revealOutput))
    private lazy var playButton = Theme.button("播放", target: self, action: #selector(playOutput))
    private lazy var revealSourceButton = Theme.button("定位原片", target: self, action: #selector(revealSource))
    private lazy var previewSourceButton = Theme.button("预览原片", target: self, action: #selector(previewSource))

    private let logView = NSTextView()
    private let logScroll = NSScrollView()

    private lazy var pauseButton = Theme.button("暂停", target: self, action: #selector(pause))
    private lazy var resumeButton = Theme.button("继续", target: self, action: #selector(resume))
    private lazy var cancelButton = Theme.button("取消", target: self, action: #selector(cancel))
    private lazy var retryButton = Theme.button("重新转换", target: self, action: #selector(retry))
    private lazy var removeButton = Theme.button("从队列移除", target: self, action: #selector(remove))
    private lazy var savePresetButton = Theme.button("另存为预设…", target: self, action: #selector(savePreset))

    private var optionControls: [NSControl] = []
    private var timer: Timer?
    private var lastLog = ""
    private var lastEnabled: Bool?
    /// 任务级自定义成片宽度；不在预设的 0/5760/7680/3840 列表里时使用。
    private var customOutputWidth: Int?
    /// 切到 1080p 深度前用户设置的批大小，切回低分辨率时恢复。
    private var batchBeforeDepthCap: Int?

    init(model: AppModel, jobID: UUID) {
        self.model = model
        self.jobID = jobID
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 840, height: 720)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var job: Job? { model.jobs.first(where: { $0.id == jobID }) }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 840, height: 720))
        root.applyBackground(Theme.windowBackground)
        view = root

        badge.set("—", color: .secondaryLabelColor)
        closeButton.target = self
        closeButton.action = #selector(close)
        closeButton.keyEquivalent = "\u{1b}"

        let header = Layout.horizontalStack([nameLabel, badge, Layout.spacer(), closeButton], spacing: 10)
        header.translatesAutoresizingMaskIntoConstraints = false
        scrollStack.translatesAutoresizingMaskIntoConstraints = false

        let footer = NSView()
        footer.applyBackground(Theme.statusBackground)
        footer.translatesAutoresizingMaskIntoConstraints = false
        let footerStack = Layout.horizontalStack(
            [pauseButton, resumeButton, cancelButton, retryButton, removeButton,
             Layout.spacer(), savePresetButton],
            spacing: 8
        )
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(footerStack)

        root.addSubview(header)
        root.addSubview(scrollStack)
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            header.heightAnchor.constraint(equalToConstant: 36),

            scrollStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            scrollStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            scrollStack.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            scrollStack.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -4),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 50),

            footerStack.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 20),
            footerStack.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -20),
            footerStack.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        ])

        buildCards()
        optionControls = [presetPopup, divergenceSlider, convergenceSlider, crfStepper,
                          batchStepper, fpsStepper, depthPopup, methodPopup, layoutPopup,
                          resolutionPopup, outputLimitPopup, codecPopup, emaCheck, sceneCheck,
                          ttaCheck, streamCheck, startField, endField, extraField]

        if let job {
            loadControls(job)
            refreshLive()
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            self?.refreshLive()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        timer?.invalidate()
        timer = nil
    }

    private func buildCards() {
        let infoStack = Layout.verticalStack([
            Layout.horizontalStack([detailValue("分辨率", resolutionValue),
                                    detailValue("时长", durationValue),
                                    detailValue("帧率", fpsValue)], spacing: 28),
            Layout.horizontalStack([detailValue("视频编码", codecValue),
                                    detailValue("音频", audioValue),
                                    detailValue("大小", sizeValue)], spacing: 28),
            sourcePathLabel,
            Layout.horizontalStack([revealSourceButton, previewSourceButton,
                                    Layout.spacer()], spacing: 8),
        ], spacing: 10)
        scrollStack.add(makeCard(title: "文件信息", content: infoStack))

        let presetRow = Layout.horizontalStack(
            [fieldLabel("预设"), presetPopup, Layout.spacer()], spacing: 10)
        presetPopup.target = self
        presetPopup.action = #selector(presetChanged)
        presetPopup.widthAnchor.constraint(equalToConstant: 280).isActive = true
        resolutionPopup.target = self
        resolutionPopup.action = #selector(resolutionChanged)

        divergenceSlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        convergenceSlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        divergenceValue.widthAnchor.constraint(equalToConstant: 38).isActive = true
        convergenceValue.widthAnchor.constraint(equalToConstant: 38).isActive = true

        let divergenceRow = Layout.horizontalStack(
            [fieldLabel("3D 强度"), divergenceSlider, divergenceValue, Layout.spacer()], spacing: 8)
        let convergenceRow = Layout.horizontalStack(
            [fieldLabel("屏幕平面"), convergenceSlider, convergenceValue, Layout.spacer()], spacing: 8)
        let crfRow = Layout.horizontalStack(
            [fieldLabel("画质 CRF"), crfStepper, crfValue,
             Theme.label("越小越清晰、文件越大", size: 10, color: .tertiaryLabelColor),
             Layout.spacer()], spacing: 8)
        let batchRow = Layout.horizontalStack(
            [fieldLabel("批大小"), batchStepper, batchValue, batchHintLabel,
             Layout.spacer()], spacing: 8)
        let fpsRow = Layout.horizontalStack(
            [fieldLabel("最大帧率"), fpsStepper, fpsValueLabel, Layout.spacer()], spacing: 8)

        for popup in [depthPopup, methodPopup, layoutPopup, resolutionPopup, outputLimitPopup, codecPopup] {
            popup.widthAnchor.constraint(equalToConstant: 260).isActive = true
        }
        let depthRow = Layout.horizontalStack([fieldLabel("深度模型"), depthPopup, Layout.spacer()], spacing: 8)
        let methodRow = Layout.horizontalStack([fieldLabel("合成方法"), methodPopup, Layout.spacer()], spacing: 8)
        let layoutRow = Layout.horizontalStack([fieldLabel("输出格式"), layoutPopup, Layout.spacer()], spacing: 8)
        let resolutionRow = Layout.horizontalStack(
            [fieldLabel("深度计算高度"), resolutionPopup,
             Theme.label("只影响深度模型，不改变成片尺寸", size: 10, color: .tertiaryLabelColor),
             Layout.spacer()], spacing: 8)
        let outputLimitRow = Layout.horizontalStack(
            [fieldLabel("成片宽度上限"), outputLimitPopup,
             Theme.label("超限时先用 Lanczos 缩放再转换", size: 10, color: .tertiaryLabelColor),
             Layout.spacer()], spacing: 8)
        let codecRow = Layout.horizontalStack(
            [fieldLabel("编码器"), codecPopup,
             Theme.label("4K+ 默认硬件 HEVC，码率按分辨率和 CRF 自动折算", size: 10, color: .tertiaryLabelColor),
             Layout.spacer()], spacing: 8)

        startField.widthAnchor.constraint(equalToConstant: 110).isActive = true
        endField.widthAnchor.constraint(equalToConstant: 110).isActive = true
        extraField.widthAnchor.constraint(greaterThanOrEqualToConstant: 380).isActive = true
        extraField.placeholderString = "原样传给 iw3；批大小/分辨率/成片上限请用上方控件"
        extraField.toolTip = "原样传给 iw3。批大小、深度分辨率、成片宽高上限由上方控件和显存保护逻辑管理，不允许在专家参数里覆盖；--max-workers 在 GPU 预算模式下会被改为 0。"
        let timeRow = Layout.horizontalStack(
            [fieldLabel("起止时间"), startField,
             Theme.label("到", size: 11, color: .secondaryLabelColor), endField,
             Theme.label("留空为全片", size: 10, color: .tertiaryLabelColor),
             Layout.spacer()], spacing: 8)
        let extraRow = Layout.horizontalStack([fieldLabel("专家参数"), extraField, Layout.spacer()], spacing: 8)

        let applyButton = Theme.button("应用参数", target: self, action: #selector(applyOptions), prominent: true)
        let applyRow = Layout.horizontalStack([applyButton, applyStatus, Layout.spacer()], spacing: 10)

        let optionsStack = Layout.verticalStack([
            presetRow, divergenceRow, convergenceRow, crfRow, batchRow, fpsRow,
            depthRow, methodRow, layoutRow, resolutionRow, outputLimitRow, codecRow,
            emaCheck, sceneCheck, ttaCheck, streamCheck,
            timeRow, extraRow, applyRow,
        ], spacing: 9)
        scrollStack.add(makeCard(title: "转换参数", content: optionsStack))

        outputPathLabel.isSelectable = true
        warningLabel.isHidden = true
        errorLabel.isHidden = true
        let outputStack = Layout.verticalStack([
            outputPathLabel,
            Layout.horizontalStack([outputSizeLabel, Layout.spacer(), revealButton, playButton], spacing: 8),
            warningLabel,
            errorLabel,
        ], spacing: 8)
        scrollStack.add(makeCard(title: "输出", content: outputStack))

        logView.isEditable = false
        logView.isSelectable = true
        logView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        logView.textColor = .labelColor
        logView.backgroundColor = NSColor.black.withAlphaComponent(0.35)
        logView.isVerticallyResizable = true
        logView.isHorizontallyResizable = false
        logView.autoresizingMask = [.width]
        logView.textContainer?.widthTracksTextView = true
        logView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        logScroll.documentView = logView
        logScroll.hasVerticalScroller = true
        logScroll.drawsBackground = false
        logScroll.borderType = .noBorder
        logScroll.translatesAutoresizingMaskIntoConstraints = false
        logScroll.heightAnchor.constraint(equalToConstant: 180).isActive = true
        scrollStack.add(makeCard(title: "日志", content: logScroll))
    }

    private func makeCard(title: String, content: NSView) -> CardView {
        let card = CardView()
        let heading = Theme.label(title, size: 12, weight: .semibold, color: .secondaryLabelColor)
        let stack = Layout.verticalStack([heading, content], spacing: 9)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            content.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        return card
    }

    private func makeStepper(value: Double, min: Double, max: Double) -> NSStepper {
        let stepper = NSStepper()
        stepper.minValue = min
        stepper.maxValue = max
        stepper.increment = 1
        stepper.doubleValue = value
        stepper.target = self
        stepper.action = #selector(stepperChanged)
        return stepper
    }

    private func fieldLabel(_ text: String) -> NSTextField {
        let label = Theme.label(text, size: 12, color: .secondaryLabelColor)
        label.widthAnchor.constraint(equalToConstant: 90).isActive = true
        return label
    }

    private func detailValue(_ title: String, _ value: NSTextField) -> NSView {
        let label = Theme.label(title, size: 10, color: .tertiaryLabelColor)
        value.isSelectable = true
        return Layout.verticalStack([label, value], spacing: 2)
    }

    private func loadControls(_ job: Job) {
        let options = job.options
        batchBeforeDepthCap = nil
        presetPopup.removeAllItems()
        presetPopup.addItems(withTitles: model.presets.map(\.name))
        if let index = model.presets.firstIndex(where: { $0.name == job.presetName }) {
            presetPopup.selectItem(at: index)
        }
        divergenceSlider.doubleValue = options.divergence
        convergenceSlider.doubleValue = options.convergence
        crfStepper.doubleValue = Double(options.crf)
        batchStepper.doubleValue = Double(options.batchSize)
        fpsStepper.doubleValue = options.maxFPS
        depthPopup.selectItem(at: max(0, options.depthModelChoices.firstIndex(of: options.depthModel) ?? 0))
        methodPopup.selectItem(at: max(0, options.methodChoices.firstIndex(of: options.method) ?? 0))
        layoutPopup.selectItem(at: max(0, OutputLayout.allCases.firstIndex(of: options.outputLayout) ?? 0))
        resolutionPopup.selectItem(at: resolutionIndex(options.resolution))
        selectOutputLimit(options.maxOutputWidth)
        codecPopup.selectItem(at: max(0, VideoCodecChoice.allCases.firstIndex(of: options.videoCodec) ?? 0))
        emaCheck.state = options.emaNormalize ? .on : .off
        sceneCheck.state = options.sceneDetect ? .on : .off
        ttaCheck.state = options.tta ? .on : .off
        streamCheck.state = options.stream ? .on : .off
        startField.stringValue = options.startTime ?? ""
        endField.stringValue = options.endTime ?? ""
        extraField.stringValue = options.extraArgs
        updateValueLabels()
        setControlsEnabled(!job.state.isActive)
        applyStatus.stringValue = ""
    }

    private func setControlsEnabled(_ enabled: Bool) {
        if lastEnabled != enabled {
            lastEnabled = enabled
            for control in optionControls {
                control.isEnabled = enabled
            }
        }
        updateBatchControl()
    }

    /// 1080p 深度输入会固定批大小为 1；这里让界面显示实际值，
    /// 避免用户看到 16、实际却跑 1。
    private func updateBatchControl() {
        let resolution = resolutionValue(resolutionPopup.indexOfSelectedItem)
        let rounded = resolution.map { (($0 + 13) / 14) * 14 }
        let capped = (rounded ?? 0) >= 1080
        if capped {
            if batchStepper.doubleValue > 1 {
                batchBeforeDepthCap = Int(batchStepper.doubleValue)
            }
            batchStepper.doubleValue = 1
            batchValue.stringValue = "1"
            batchHintLabel.stringValue = "高分辨率深度固定 1 帧（显存保护）"
            batchHintLabel.textColor = .systemOrange
        } else {
            if let saved = batchBeforeDepthCap {
                batchStepper.doubleValue = Double(saved)
                batchBeforeDepthCap = nil
            }
            batchValue.stringValue = "\(Int(batchStepper.doubleValue))"
            batchHintLabel.stringValue = "16 是本机实测甜点"
            batchHintLabel.textColor = .tertiaryLabelColor
        }
        batchStepper.isEnabled = (lastEnabled ?? true) && !capped
    }

    private static let standardOutputWidths = [0, 7680, 5760, 3840]

    /// 保留任务级自定义宽度，避免打开详情再应用时被重置成“跟随设置”。
    private func selectOutputLimit(_ value: Int?) {
        while outputLimitPopup.numberOfItems > 5 {
            outputLimitPopup.removeItem(at: 5)
        }
        if let value, !Self.standardOutputWidths.contains(value) {
            customOutputWidth = value
            outputLimitPopup.addItem(withTitle: "自定义 · \(value)")
            outputLimitPopup.selectItem(at: 5)
        } else {
            customOutputWidth = nil
            outputLimitPopup.selectItem(at: outputLimitIndex(value))
        }
    }

    private func updateValueLabels() {
        divergenceValue.stringValue = String(format: "%.1f", divergenceSlider.doubleValue)
        convergenceValue.stringValue = String(format: "%.2f", convergenceSlider.doubleValue)
        crfValue.stringValue = "\(Int(crfStepper.doubleValue))"
        batchValue.stringValue = "\(Int(batchStepper.doubleValue))"
        fpsValueLabel.stringValue = "\(Int(fpsStepper.doubleValue))"
    }

    private func resolutionIndex(_ resolution: Int?) -> Int {
        switch resolution {
        case 1080: return 1
        case 1440: return 2
        case 2160: return 3
        default: return 0
        }
    }

    private func resolutionValue(_ index: Int) -> Int? {
        switch index {
        case 1: return 1080
        case 2: return 1440
        case 3: return 2160
        default: return nil
        }
    }

    /// 0 = 跟随设置；1 = 不限制；2/3/4 = 8K/6K/4K 宽度上限。
    private func outputLimitIndex(_ value: Int?) -> Int {
        switch value {
        case nil: return 0
        case 0: return 1
        case 7680: return 2
        case 5760: return 3
        case 3840: return 4
        default: return 0
        }
    }

    private func outputLimitValue(_ index: Int) -> Int? {
        switch index {
        case 1: return 0
        case 2: return 7680
        case 3: return 5760
        case 4: return 3840
        default: return nil
        }
    }

    private func readOptions() -> ConversionOptions {
        var options = job?.options ?? ConversionOptions()
        options.divergence = divergenceSlider.doubleValue
        options.convergence = convergenceSlider.doubleValue
        options.crf = Int(crfStepper.doubleValue)
        options.batchSize = Int(batchStepper.doubleValue)
        options.maxFPS = fpsStepper.doubleValue
        if let model = options.depthModelChoices[safe: depthPopup.indexOfSelectedItem] {
            options.depthModel = model
        }
        if let method = options.methodChoices[safe: methodPopup.indexOfSelectedItem] {
            options.method = method
        }
        if let layout = OutputLayout.allCases[safe: layoutPopup.indexOfSelectedItem] {
            options.outputLayout = layout
        }
        if let codec = VideoCodecChoice.allCases[safe: codecPopup.indexOfSelectedItem] {
            options.videoCodec = codec
        }
        options.resolution = resolutionValue(resolutionPopup.indexOfSelectedItem)
        if outputLimitPopup.indexOfSelectedItem == 5 {
            options.maxOutputWidth = customOutputWidth
        } else {
            options.maxOutputWidth = outputLimitValue(outputLimitPopup.indexOfSelectedItem)
        }
        options.emaNormalize = emaCheck.state == .on
        options.sceneDetect = sceneCheck.state == .on
        options.tta = ttaCheck.state == .on
        options.stream = streamCheck.state == .on
        options.startTime = startField.stringValue.isEmpty ? nil : startField.stringValue
        options.endTime = endField.stringValue.isEmpty ? nil : endField.stringValue
        options.extraArgs = extraField.stringValue
        return options
    }

    private func refreshLive() {
        guard let job else {
            close()
            return
        }
        badge.set(job.state.displayName, color: job.state.nsColor)
        nameLabel.stringValue = job.displayName
        if let meta = job.meta {
            resolutionValue.stringValue = meta.resolutionText
            durationValue.stringValue = meta.durationText
            fpsValue.stringValue = meta.fpsText
            codecValue.stringValue = meta.videoCodec.uppercased()
            audioValue.stringValue = meta.audioCodecs.isEmpty ? "无" : meta.audioCodecs.joined(separator: ", ").uppercased()
            sizeValue.stringValue = meta.sizeText
        }
        sourcePathLabel.stringValue = job.sourcePath
        outputPathLabel.stringValue = job.outputPath
        outputSizeLabel.stringValue = job.progress.outputBytes > 0
            ? model.fileSizeText(job.progress.outputBytes) : ""
        warningLabel.isHidden = job.warningMessage == nil
        warningLabel.stringValue = job.warningMessage ?? ""
        errorLabel.isHidden = !(job.state == .failed || job.state == .interrupted)
        errorLabel.stringValue = job.errorMessage ?? ""

        let log = model.logTail(for: job, lines: 250)
        if log != lastLog {
            lastLog = log
            logView.string = log
            logView.scrollToEndOfDocument(nil)
        }

        pauseButton.isHidden = !(job.state == .running && model.currentJobID == job.id)
        resumeButton.isHidden = !(job.state == .paused && model.currentJobID == job.id)
        cancelButton.isHidden = !(job.state.isActive && model.currentJobID == job.id)
        retryButton.isHidden = ![.done, .failed, .interrupted, .canceled].contains(job.state)
        removeButton.isEnabled = !job.state.isActive
        playButton.isEnabled = job.state == .done
        revealButton.isEnabled = job.state == .done

        setControlsEnabled(!job.state.isActive)
    }

    @objc private func sliderChanged() {
        updateValueLabels()
    }

    @objc private func stepperChanged() {
        updateValueLabels()
    }

    @objc private func resolutionChanged() {
        updateBatchControl()
        updateValueLabels()
    }

    @objc private func presetChanged() {
        let index = presetPopup.indexOfSelectedItem
        guard index >= 0, index < model.presets.count else { return }
        let preset = model.presets[index]
        model.applyPreset(preset, to: jobID)
        if let job { loadControls(job) }
    }

    @objc private func applyOptions() {
        guard let job else { return }
        let options = readOptions()
        let errors = CommandBuilder.validate(options, sourceMeta: job.meta)
        guard errors.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "参数不合法"
            alert.informativeText = errors.joined(separator: "\n")
            alert.runModal()
            return
        }
        model.updateOptions(jobID: jobID, options: options)
        if let updated = self.job { loadControls(updated) }
        applyStatus.stringValue = "已应用"
        applyStatus.textColor = .systemGreen
    }

    @objc private func pause() { model.pauseCurrent() }
    @objc private func resume() { model.resumeCurrent() }
    @objc private func cancel() { model.cancelCurrent() }
    @objc private func retry() { model.retry(jobID) }

    @objc private func remove() {
        model.removeJobs([jobID])
        close()
    }

    @objc private func revealOutput() {
        if let job { model.revealOutput(job) }
    }

    @objc private func playOutput() {
        if let job { model.openOutput(job) }
    }

    @objc private func revealSource() {
        if let job { model.revealSource(job) }
    }

    @objc private func previewSource() {
        if let job { model.previewSource(job) }
    }

    @objc private func savePreset() {
        let options = readOptions()
        let alert = NSAlert()
        alert.messageText = "保存为预设"
        alert.informativeText = "会把当前参数保存为自定义预设。"
        let field = NSTextField(string: (job?.presetName ?? "我的预设") + " 副本")
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            model.savePreset(named: field.stringValue, options: options)
            applyStatus.stringValue = "已保存预设"
            applyStatus.textColor = .systemGreen
        }
    }

    @objc private func close() {
        dismiss(self)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        guard index >= 0, index < count else { return nil }
        return self[index]
    }
}
