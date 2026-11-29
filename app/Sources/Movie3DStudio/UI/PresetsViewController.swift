import AppKit
import Movie3DCore

final class PresetsViewController: NSViewController {
    private let model: AppModel
    private let titleLabel = Theme.label("预设", size: 26, weight: .bold)
    private let subtitleLabel = Theme.label("内置组合 + 你自己的参数", size: 12, color: .secondaryLabelColor)
    private let newButton = Theme.button("新建预设", target: nil, action: nil, prominent: true)
    private let scrollStack = ScrollStackView()
    private var timer: Timer?
    private var signature = ""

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
        newButton.translatesAutoresizingMaskIntoConstraints = false
        scrollStack.translatesAutoresizingMaskIntoConstraints = false
        newButton.target = self
        newButton.action = #selector(newPreset)
        root.addSubview(titleLabel)
        root.addSubview(subtitleLabel)
        root.addSubview(newButton)
        root.addSubview(scrollStack)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            newButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            newButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            scrollStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            scrollStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            scrollStack.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 12),
            scrollStack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        refresh()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.view.window != nil else { return }
            self.refresh()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func refresh() {
        let selectedJob = model.selectedJobID.flatMap { id in model.jobs.first { $0.id == id } }
        subtitleLabel.stringValue = selectedJob.map {
            "内置组合 + 你自己的参数 · 已选中：\($0.displayName)"
        } ?? "内置组合 + 你自己的参数 · 先在转换队列点选一个任务，才能应用预设"
        let newSignature = model.presets.map(\.id).joined(separator: ",")
            + "|" + model.settings.defaultPresetID
            + "|" + (selectedJob.map { "\($0.id.uuidString):\($0.state.rawValue)" } ?? "")
        if newSignature == signature { return }
        signature = newSignature
        scrollStack.removeAll()
        for preset in model.presets {
            let card = PresetCardView(model: model, preset: preset, selectedJob: selectedJob)
            scrollStack.add(card)
        }
    }

    @objc private func newPreset() {
        let alert = NSAlert()
        alert.messageText = "新建预设"
        alert.informativeText = "会复制当前默认预设的参数，之后可以在任务详情里调整。"
        let field = NSTextField(string: "我的预设")
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            var options = model.defaultPreset.options
            options.stream = false
            model.savePreset(named: field.stringValue, options: options)
            signature = ""
            refresh()
        }
    }
}

private final class PresetCardView: NSView {
    private let model: AppModel
    private let preset: Preset
    private let selectedJob: Job?

    init(model: AppModel, preset: Preset, selectedJob: Job?) {
        self.model = model
        self.preset = preset
        self.selectedJob = selectedJob
        super.init(frame: .zero)
        applyCardStyle()
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        let name = Theme.label(preset.name, size: 15, weight: .semibold)
        let kind = BadgeView()
        kind.set(preset.builtin ? "内置" : "自定义",
                 color: preset.builtin ? Theme.accent : .systemTeal)
        let isDefault = model.settings.defaultPresetID == preset.id
        let defaultBadge = BadgeView()
        defaultBadge.set(isDefault ? "默认" : " ", color: isDefault ? .systemYellow : .clear)
        defaultBadge.isHidden = !isDefault

        let summary = Theme.label(summaryText(preset.options), size: 11, color: .secondaryLabelColor)

        let setDefault = Theme.button("设为默认", target: self, action: #selector(setDefault))
        let apply = Theme.button("应用到选中任务", target: self, action: #selector(applyToJob))
        let delete = Theme.button("删除", target: self, action: #selector(deletePreset))
        for button in [setDefault, apply, delete] {
            button.controlSize = .small
            button.bezelStyle = .rounded
        }
        delete.isHidden = preset.builtin
        apply.isEnabled = selectedJob != nil && !(selectedJob?.state.isActive ?? true)

        let header = Layout.horizontalStack([name, kind, defaultBadge, Layout.spacer()], spacing: 8)
        let actions = Layout.horizontalStack([setDefault, apply, delete, Layout.spacer()], spacing: 8)
        let stack = Layout.verticalStack([header, summary, actions], spacing: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            actions.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    private func summaryText(_ o: ConversionOptions) -> String {
        var parts = [
            String(format: "3D %.1f", o.divergence),
            String(format: "屏幕 %.2f", o.convergence),
            o.depthModel,
            o.method,
            "CRF \(o.crf)",
            "batch \(o.batchSize)",
            o.outputLayout.displayName,
        ]
        if o.stream { parts.append("边转边播") }
        if o.sceneDetect { parts.append("场景检测") }
        if o.tta { parts.append("TTA") }
        return parts.joined(separator: " · ")
    }

    @objc private func setDefault() {
        model.setDefaultPreset(preset.id)
    }

    @objc private func applyToJob() {
        guard let selectedJob else {
            let alert = NSAlert()
            alert.messageText = "没有选中的任务"
            alert.informativeText = "先在转换队列里点选一个任务，再回来应用预设。"
            alert.runModal()
            return
        }
        model.applyPreset(preset, to: selectedJob.id)
    }

    @objc private func deletePreset() {
        let alert = NSAlert()
        alert.messageText = "删除预设“\(preset.name)”？"
        alert.informativeText = "已排队的任务不受影响，会继续使用它们自己的参数。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .warning
        if alert.runModal() == .alertFirstButtonReturn {
            model.deletePreset(preset.id)
        }
    }
}
