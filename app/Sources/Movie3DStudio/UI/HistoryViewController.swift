import AppKit
import Movie3DCore

final class HistoryViewController: NSViewController {
    private let model: AppModel
    private let titleLabel = Theme.label("历史记录", size: 26, weight: .bold)
    private let subtitleLabel = Theme.label("", size: 12, color: .secondaryLabelColor)
    private let filterControl = NSSegmentedControl(labels: ["全部", "成功", "失败", "取消/中断"],
                                                   trackingMode: .selectOne,
                                                   target: nil, action: nil)
    private let clearButton = Theme.button("清空历史", target: nil, action: nil)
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
        filterControl.translatesAutoresizingMaskIntoConstraints = false
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        scrollStack.translatesAutoresizingMaskIntoConstraints = false

        filterControl.target = self
        filterControl.action = #selector(filterChanged)
        filterControl.selectedSegment = 0
        filterControl.segmentStyle = .rounded
        clearButton.target = self
        clearButton.action = #selector(clearHistory)
        clearButton.bezelStyle = .rounded

        root.addSubview(titleLabel)
        root.addSubview(subtitleLabel)
        root.addSubview(filterControl)
        root.addSubview(clearButton)
        root.addSubview(scrollStack)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            clearButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            clearButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            filterControl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            filterControl.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 14),
            filterControl.widthAnchor.constraint(equalToConstant: 360),
            scrollStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            scrollStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            scrollStack.topAnchor.constraint(equalTo: filterControl.bottomAnchor, constant: 10),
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
        let jobs = model.historyJobs
        subtitleLabel.stringValue = "\(jobs.count) 条记录 · 重跑不会覆盖已有输出（按冲突策略处理）"
        clearButton.isEnabled = !jobs.isEmpty
        let newSignature = jobs.map { "\($0.id.uuidString):\($0.state.rawValue)" }.joined(separator: "|")
        if newSignature == signature { return }
        signature = newSignature
        scrollStack.removeAll()
        if jobs.isEmpty {
            let card = CardView()
            let label = Theme.wrappedLabel("还没有历史记录。转换完成、失败或取消的任务会出现在这里。", size: 13)
            label.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
                label.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
                label.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
                label.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -24),
            ])
            scrollStack.add(card)
            return
        }
        for job in jobs {
            let row = HistoryRowView(model: model, job: job)
            row.onDetail = { [weak self] id in self?.openDetail(id) }
            scrollStack.add(row)
        }
    }

    private func openDetail(_ id: UUID) {
        presentAsSheet(JobDetailViewController(model: model, jobID: id))
    }

    @objc private func filterChanged() {
        switch filterControl.selectedSegment {
        case 1: model.historyFilter = .done
        case 2: model.historyFilter = .failed
        case 3: model.historyFilter = .canceled
        default: model.historyFilter = .all
        }
        signature = ""
        refresh()
    }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "清空历史记录？"
        alert.informativeText = "只移除历史条目，不会删除任何视频文件。"
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .warning
        if alert.runModal() == .alertFirstButtonReturn {
            model.clearFinished()
            signature = ""
            refresh()
        }
    }
}

final class HistoryRowView: NSView {
    var onDetail: ((UUID) -> Void)?

    private let model: AppModel
    private let jobID: UUID
    private let iconView = NSImageView()
    private let nameLabel = Theme.label("", size: 13, weight: .semibold)
    private let metaLabel = Theme.label("", size: 11, color: .secondaryLabelColor)
    private let errorLabel = Theme.label("", size: 11, color: .systemRed)
    private let badge = BadgeView()
    private let sizeLabel = Theme.mono("", size: 11)
    private let playButton = Theme.button("播放", target: nil, action: nil)
    private let revealButton = Theme.button("Finder", target: nil, action: nil)
    private let retryButton = Theme.button("重跑", target: nil, action: nil)
    private let detailButton = Theme.button("详情", target: nil, action: nil)

    init(model: AppModel, job: Job) {
        self.model = model
        self.jobID = job.id
        super.init(frame: .zero)
        applyCardStyle()
        build()
        update(job: job)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentTintColor = .secondaryLabelColor
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),
        ])

        errorLabel.isHidden = true
        errorLabel.lineBreakMode = .byTruncatingTail
        let textStack = Layout.verticalStack([nameLabel, metaLabel, errorLabel], spacing: 3)
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

        for button in [playButton, revealButton, retryButton, detailButton] {
            button.controlSize = .small
            button.bezelStyle = .rounded
            button.target = self
        }
        playButton.action = #selector(play)
        revealButton.action = #selector(reveal)
        retryButton.action = #selector(retry)
        detailButton.action = #selector(detail)

        let row = Layout.horizontalStack(
            [iconView, textStack, Layout.spacer(), sizeLabel, badge,
             playButton, revealButton, retryButton, detailButton],
            spacing: 9
        )
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
    }

    func update(job: Job) {
        iconView.image = NSImage(systemSymbolName: job.state.symbol, accessibilityDescription: nil)
        iconView.contentTintColor = job.state.nsColor
        nameLabel.stringValue = job.displayName
        let meta = job.meta.map { "\($0.resolutionText) · \($0.durationText)" } ?? ""
        let finished = job.finishedAt.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
        metaLabel.stringValue = meta + finished
        badge.set(job.state.displayName, color: job.state.nsColor)
        sizeLabel.stringValue = job.progress.outputBytes > 0
            ? model.fileSizeText(job.progress.outputBytes) : ""
        if job.state == .failed, let error = job.errorMessage {
            errorLabel.isHidden = false
            errorLabel.stringValue = error
        } else {
            errorLabel.isHidden = true
        }
        playButton.isHidden = job.state != .done
        revealButton.isHidden = job.state != .done
    }

    @objc private func play() {
        if let job = model.jobs.first(where: { $0.id == jobID }) { model.openOutput(job) }
    }
    @objc private func reveal() {
        if let job = model.jobs.first(where: { $0.id == jobID }) { model.revealOutput(job) }
    }
    @objc private func retry() { model.retry(jobID) }
    @objc private func detail() { onDetail?(jobID) }
}
