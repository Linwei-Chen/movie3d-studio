import AppKit
import Movie3DCore

final class SettingsViewController: NSViewController {
    private let model: AppModel
    private let titleLabel = Theme.label("设置", size: 26, weight: .bold)
    private let subtitleLabel = Theme.label("引擎路径、输出规则、队列与串流", size: 12, color: .secondaryLabelColor)
    private let scrollStack = ScrollStackView()

    private let pyField = Theme.textField(mono: true)
    private let nunifField = Theme.textField(mono: true)
    private let ffmpegField = Theme.textField(mono: true)
    private let ffprobeField = Theme.textField(mono: true)
    private let adbField = Theme.textField(mono: true)

    private let outputModePopup = Theme.popup(OutputDirMode.allCases.map(\.displayName))
    private let outputDirField = Theme.textField(mono: true)
    private let namingField = Theme.textField(mono: true)
    private let collisionPopup = Theme.popup(CollisionPolicy.allCases.map(\.displayName))
    private let maxWidthPopup = Theme.popup([])
    private let maxWidthField = Theme.textField("7680", mono: true)
    /// 0 = 不限制；-1 = 自定义（读右侧输入框）。
    private static let maxWidthValues = [0, 7680, 5760, 3840, -1]
    private static let maxWidthTitles = ["自动（不限制）", "8K · 7680", "6K · 5760", "4K · 3840", "自定义…"]

    private let presetPopup = Theme.popup([])
    private let failurePopup = Theme.popup(FailurePolicy.allCases.map(\.displayName))
    private let sleepCheck = Theme.checkbox("转换时防止 Mac 休眠", target: nil, action: nil)

    private let portField = Theme.textField("", mono: true)
    private let streamDirField = Theme.textField(mono: true)
    private let bindLANCheck = Theme.checkbox("允许局域网访问（关闭则仅本机 / USB）", target: nil, action: nil)
    private let bindLANWarning = Theme.wrappedLabel(
        "同一 Wi-Fi 下的任何人都能打开串流页并播放/下载视频；只建议在可信网络开启。",
        size: 10, color: .systemOrange)
    private let autoStartCheck = Theme.checkbox("串流任务开始时自动启动服务", target: nil, action: nil)

    private let engineStatus = Theme.label("", size: 12, color: .secondaryLabelColor)
    private var pathFields: [NSTextField] = []
    private var pathIsDirectory: [Bool] = []
    private var timer: Timer?
    private var didBuild = false

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        root.applyBackground(Theme.windowBackground)
        view = root
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        scrollStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(titleLabel)
        root.addSubview(subtitleLabel)
        root.addSubview(scrollStack)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            scrollStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            scrollStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            scrollStack.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 12),
            scrollStack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        build()
        loadFromSettings()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.view.window != nil else { return }
            self.refreshEngineStatus()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func build() {
        guard !didBuild else { return }
        didBuild = true

        pathFields = [pyField, nunifField, ffmpegField, ffprobeField, adbField]
        pathIsDirectory = [false, true, false, false, false]

        var envRows: [NSView] = []
        for (index, title) in ["Python", "引擎目录", "FFmpeg", "FFprobe", "ADB"].enumerated() {
            envRows.append(pathRow(title: title, field: pathFields[index], index: index))
        }
        let checkButton = Theme.button("检测环境", target: self, action: #selector(checkEnvironment))
        let detailsButton = Theme.button("查看检查结果", target: self, action: #selector(showEnvironmentDetails))
        let resetButton = Theme.button("恢复默认路径", target: self, action: #selector(resetPaths))
        envRows.append(Layout.horizontalStack([checkButton, detailsButton, resetButton, Layout.spacer()], spacing: 8))
        envRows.append(engineStatus)
        scrollStack.add(makeCard(title: "环境", rows: envRows))

        let outDirRow = pathRow(title: "输出目录", field: outputDirField, index: 5)
        pathFields.append(outputDirField)
        pathIsDirectory.append(true)
        let namingRow = Layout.horizontalStack(
            [fieldLabel("命名模板"), namingField], spacing: 10)
        namingField.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        let namingHint = Theme.label("可用 {name} {preset} {date}", size: 10, color: .tertiaryLabelColor)
        maxWidthPopup.addItems(withTitles: Self.maxWidthTitles)
        maxWidthPopup.target = self
        maxWidthPopup.action = #selector(maxWidthChoiceChanged)
        maxWidthPopup.toolTip = "成片总宽度上限。6K/8K 等宽源片会先用 Lanczos 缩放到一半宽度再转换，避免超过 Quest 3 的 8K 解码上限；自动 = 不缩放。"
        maxWidthField.widthAnchor.constraint(equalToConstant: 76).isActive = true
        maxWidthField.placeholderString = "宽度"
        maxWidthField.toolTip = "自定义成片宽度（像素），建议填偶数。"
        let maxWidthRow = Layout.horizontalStack(
            [fieldLabel("成片宽度上限"), maxWidthPopup, maxWidthField,
             Theme.label("px", size: 11, color: .secondaryLabelColor), Layout.spacer()],
            spacing: 8
        )
        scrollStack.add(makeCard(title: "输出", rows: [
            Layout.horizontalStack([fieldLabel("输出位置"), outputModePopup], spacing: 10),
            outDirRow,
            namingRow,
            namingHint,
            Layout.horizontalStack([fieldLabel("同名文件"), collisionPopup], spacing: 10),
            maxWidthRow,
        ]))

        let presetRow = Layout.horizontalStack([fieldLabel("默认预设"), presetPopup], spacing: 10)
        let failureRow = Layout.horizontalStack([fieldLabel("任务失败时"), failurePopup], spacing: 10)
        scrollStack.add(makeCard(title: "队列", rows: [
            presetRow,
            failureRow,
            sleepCheck,
            Theme.label("同一时间只跑一个任务，避免多个进程抢同一块 GPU。", size: 11, color: .secondaryLabelColor),
        ]))

        portField.widthAnchor.constraint(equalToConstant: 90).isActive = true
        let portRow = Layout.horizontalStack([fieldLabel("端口"), portField, Layout.spacer()], spacing: 10)
        let streamDirRow = pathRow(title: "串流目录", field: streamDirField, index: 6)
        pathFields.append(streamDirField)
        pathIsDirectory.append(true)
        bindLANCheck.target = self
        bindLANCheck.action = #selector(bindLANChanged)
        scrollStack.add(makeCard(title: "Quest 串流", rows: [
            portRow,
            streamDirRow,
            bindLANCheck,
            bindLANWarning,
            autoStartCheck,
            Theme.label("默认端口 8090；改端口后需在「Quest 串流」里停止并重新启动服务。", size: 11, color: .secondaryLabelColor),
        ]))

        let applyButton = Theme.button("应用设置", target: self, action: #selector(applySettings), prominent: true)
        scrollStack.add(Layout.horizontalStack([applyButton, Layout.spacer()], spacing: 8))

        let aboutRows: [NSView] = [
            Layout.horizontalStack([fieldLabel("版本"), Theme.label(model.appVersion, size: 12, color: .secondaryLabelColor), Layout.spacer()], spacing: 10),
            Layout.horizontalStack([fieldLabel("引擎"), Theme.label("nunif/iw3 \(EngineCheck.expectedCommit) · MIT", size: 12, color: .secondaryLabelColor), Layout.spacer()], spacing: 10),
            Theme.wrappedLabel("2D→3D 引擎来自 nunif/iw3（MIT）。深度模型与 FFmpeg 的许可需在分发前逐项核验。用户需自行拥有所转换内容的版权。", size: 11),
        ]
        scrollStack.add(makeCard(title: "关于", rows: aboutRows))
    }

    private func makeCard(title: String, rows: [NSView]) -> CardView {
        let card = CardView()
        let stack = Layout.verticalStack(
            [Theme.label(title, size: 12, weight: .semibold, color: .secondaryLabelColor)] + rows,
            spacing: 9
        )
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
        ])
        for view in stack.arrangedSubviews {
            view.translatesAutoresizingMaskIntoConstraints = false
            if view is NSStackView {
                view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
        return card
    }

    private func fieldLabel(_ text: String) -> NSTextField {
        let label = Theme.label(text, size: 12, color: .secondaryLabelColor)
        label.widthAnchor.constraint(equalToConstant: 90).isActive = true
        return label
    }

    private func pathRow(title: String, field: NSTextField, index: Int) -> NSView {
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        let button = Theme.button("选择…", target: self, action: #selector(choosePath(_:)))
        button.tag = index
        button.controlSize = .small
        return Layout.horizontalStack([fieldLabel(title), field, button, Layout.spacer()], spacing: 8)
    }

    private func loadFromSettings() {
        let settings = model.settings
        pyField.stringValue = settings.pythonPath
        nunifField.stringValue = settings.nunifPath
        ffmpegField.stringValue = settings.ffmpegPath
        ffprobeField.stringValue = settings.ffprobePath
        adbField.stringValue = settings.adbPath
        outputModePopup.selectItem(at: OutputDirMode.allCases.firstIndex(of: settings.outputDirMode) ?? 0)
        outputDirField.stringValue = PathRules.expand(settings.outputDir)
        namingField.stringValue = settings.namingTemplate
        collisionPopup.selectItem(at: CollisionPolicy.allCases.firstIndex(of: settings.collisionPolicy) ?? 0)
        let widthLimit = settings.maxOutputWidth ?? 7680
        if let index = Self.maxWidthValues.firstIndex(of: widthLimit), index < 4 {
            maxWidthPopup.selectItem(at: index)
            maxWidthField.stringValue = ""
        } else {
            maxWidthPopup.selectItem(at: 4)
            maxWidthField.stringValue = "\(widthLimit)"
        }
        updateMaxWidthFieldState()
        failurePopup.selectItem(at: FailurePolicy.allCases.firstIndex(of: settings.failurePolicy) ?? 0)
        sleepCheck.state = settings.preventSleep ? .on : .off
        portField.stringValue = String(settings.streamPort)
        streamDirField.stringValue = PathRules.expand(settings.streamDir)
        bindLANCheck.state = settings.streamBindLAN ? .on : .off
        bindLANWarning.isHidden = !settings.streamBindLAN
        autoStartCheck.state = settings.streamAutoStart ? .on : .off

        presetPopup.removeAllItems()
        presetPopup.addItems(withTitles: model.presets.map(\.name))
        if let index = model.presets.firstIndex(where: { $0.id == settings.defaultPresetID }) {
            presetPopup.selectItem(at: index)
        }
        refreshEngineStatus()
    }

    private func refreshEngineStatus() {
        guard let report = model.engineReport else {
            engineStatus.stringValue = model.isCheckingEngine ? "正在检测环境…" : "尚未检测"
            engineStatus.textColor = .secondaryLabelColor
            return
        }
        if report.canRun {
            engineStatus.stringValue = report.hasWarnings ? "环境就绪（有提示）" : "环境就绪 · MPS 可用"
            engineStatus.textColor = report.hasWarnings ? .systemOrange : .systemGreen
        } else {
            engineStatus.stringValue = "环境异常：" + report.failedTitles.joined(separator: "、")
            engineStatus.textColor = .systemRed
        }
    }

    @objc private func bindLANChanged() {
        bindLANWarning.isHidden = bindLANCheck.state != .on
    }

    @objc private func choosePath(_ sender: NSButton) {
        let index = sender.tag
        guard index >= 0, index < pathFields.count else { return }
        let current = URL(fileURLWithPath: pathFields[index].stringValue)
        let mode: ImportBrowserMode = pathIsDirectory[index] ? .folder : .anyFile
        ImportBrowser.present(mode: mode, from: self, initialDirectory: current) { [weak self] urls in
            guard let self, let url = urls.first else { return }
            self.pathFields[index].stringValue = url.path
        }
    }

    @objc private func applySettings() {
        guard let port = Int(portField.stringValue), (1024...65535).contains(port) else {
            let alert = NSAlert()
            alert.messageText = "端口无效"
            alert.informativeText = "串流端口需要是 1024–65535 之间的整数。"
            alert.runModal()
            return
        }
        let outputMode = OutputDirMode.allCases[max(0, outputModePopup.indexOfSelectedItem)]
        let missing = [
            pyField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? "Python 路径" : nil,
            nunifField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? "引擎目录" : nil,
            outputMode == .fixedFolder && outputDirField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
                ? "输出目录" : nil,
            streamDirField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? "串流目录" : nil,
        ].compactMap { $0 }
        if !missing.isEmpty {
            let alert = NSAlert()
            alert.messageText = "有必填路径为空"
            alert.informativeText = missing.joined(separator: "、")
            alert.runModal()
            return
        }
        var settings = model.settings
        settings.pythonPath = pyField.stringValue
        settings.nunifPath = nunifField.stringValue
        settings.ffmpegPath = ffmpegField.stringValue
        settings.ffprobePath = ffprobeField.stringValue
        settings.adbPath = adbField.stringValue
        settings.outputDirMode = OutputDirMode.allCases[max(0, outputModePopup.indexOfSelectedItem)]
        settings.outputDir = outputDirField.stringValue
        settings.namingTemplate = namingField.stringValue
        settings.collisionPolicy = CollisionPolicy.allCases[max(0, collisionPopup.indexOfSelectedItem)]
        let widthIndex = maxWidthPopup.indexOfSelectedItem
        if widthIndex == 4 {
            let raw = Int(maxWidthField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 7680
            var width = max(1280, min(16384, raw))
            width -= width % 2
            settings.maxOutputWidth = width
        } else if Self.maxWidthValues.indices.contains(widthIndex) {
            settings.maxOutputWidth = Self.maxWidthValues[widthIndex]
        } else {
            settings.maxOutputWidth = 7680
        }
        settings.failurePolicy = FailurePolicy.allCases[max(0, failurePopup.indexOfSelectedItem)]
        settings.preventSleep = sleepCheck.state == .on
        settings.streamPort = port
        settings.streamDir = streamDirField.stringValue
        settings.streamBindLAN = bindLANCheck.state == .on
        bindLANWarning.isHidden = !settings.streamBindLAN
        settings.streamAutoStart = autoStartCheck.state == .on
        if presetPopup.indexOfSelectedItem >= 0,
           presetPopup.indexOfSelectedItem < model.presets.count {
            settings.defaultPresetID = model.presets[presetPopup.indexOfSelectedItem].id
        }
        model.settings = settings
        model.commitSettings()
        Task { await model.checkEngine() }
        let alert = NSAlert()
        alert.messageText = "设置已保存"
        alert.informativeText = "引擎路径变更后会重新检测环境。"
        alert.runModal()
    }

    @objc private func maxWidthChoiceChanged() {
        updateMaxWidthFieldState()
    }

    private func updateMaxWidthFieldState() {
        maxWidthField.isEnabled = maxWidthPopup.indexOfSelectedItem == 4
    }

    @objc private func checkEnvironment() {
        Task { await model.checkEngine() }
    }

    @objc private func showEnvironmentDetails() {
        presentAsSheet(EnvironmentViewController(model: model))
    }

    @objc private func resetPaths() {
        pyField.stringValue = AppSettings.defaultPython
        nunifField.stringValue = AppSettings.defaultNunif
        ffmpegField.stringValue = AppSettings.defaultFFmpeg
        ffprobeField.stringValue = AppSettings.defaultFFprobe
        adbField.stringValue = AppSettings.defaultADB
    }
}
