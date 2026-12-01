import AppKit
import Movie3DCore

final class QueueViewController: NSViewController {
    private let model: AppModel
    private let titleLabel = Theme.label("转换队列", size: 26, weight: .bold)
    private let subtitleLabel = Theme.label("", size: 12, color: .secondaryLabelColor)
    private let presetLabel = Theme.label("默认预设", size: 11, color: .secondaryLabelColor)
    private let presetPopup = Theme.popup([])
    private let dropView = DropView()
    private let scrollStack = ScrollStackView()
    private let statusLabel = Theme.label("", size: 12, color: .secondaryLabelColor)

    private lazy var addFileButton = Theme.button("添加视频", target: self, action: #selector(addVideos))
    private lazy var addFolderButton = Theme.button("添加文件夹", target: self, action: #selector(addFolder))
    private lazy var clearQueueButton: NSButton = {
        let button = Theme.button("清空队列", target: self, action: #selector(clearQueue))
        button.toolTip = "移除所有排队中和已中断的任务；正在转换/暂停的任务和已完成/失败的历史记录不受影响"
        return button
    }()
    private lazy var removeSelectedButton: NSButton = {
        let button = Theme.button("移除选中", target: self, action: #selector(removeSelected))
        button.toolTip = "选中多个任务后点击移除，也可以按 Delete 键；正在转换/暂停的任务不会被移除"
        button.isEnabled = false
        return button
    }()
    private lazy var startButton = Theme.button("开始队列", target: self, action: #selector(toggleQueue), prominent: true)
    private lazy var cancelButton = Theme.button("取消当前", target: self, action: #selector(cancelCurrent))
    private let gpuLabel = Theme.label("GPU", size: 11, color: .secondaryLabelColor)
    private let gpuPopup = Theme.popup([])
    private let gpuStatusLabel = Theme.label("", size: 10, color: .tertiaryLabelColor)

    /// 固定预算档位；第一项「自动」使用前台优先策略。
    private static let gpuShares: [Double] = [1.0, 0.75, 0.5, 0.25, 0.1]
    private static let gpuTitles = ["自动", "100%", "75%", "50%", "25%", "10%"]

    private var timer: Timer?
    private var cards: [UUID: JobCardView] = [:]
    private var emptyCard: NSView?
    private var presetSignature = ""
    /// 多选状态只属于队列页；单选的主选中项仍写回 model.selectedJobID，供空格预览使用。
    private var selection = Set<UUID>()
    private var selectionAnchor: UUID?
    private var visibleJobIDs: [UUID] = []
    /// 一次导入很多文件时，分几轮创建卡片，避免主线程一口气建几百个 AppKit 视图。
    private static let cardsPerBatch = 20

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = QueueRootView()
        root.applyBackground(Theme.windowBackground)
        root.onPreviewSelected = { [weak self] in self?.previewSelected() }
        root.onRemoveSelected = { [weak self] in self?.removeSelectedJobs() }
        view = root

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(titleLabel)
        root.addSubview(subtitleLabel)

        let presetStack = Layout.verticalStack([presetLabel, presetPopup], spacing: 3, alignment: .trailing)
        presetStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(presetStack)
        presetPopup.target = self
        presetPopup.action = #selector(presetChanged)
        presetPopup.widthAnchor.constraint(equalToConstant: 220).isActive = true

        gpuPopup.addItems(withTitles: Self.gpuTitles)
        gpuPopup.target = self
        gpuPopup.action = #selector(gpuShareChanged)
        gpuPopup.controlSize = .small
        gpuPopup.font = .systemFont(ofSize: 11)
        gpuPopup.widthAnchor.constraint(equalToConstant: 76).isActive = true
        gpuPopup.toolTip = "GPU 预算（平均占用）。限速时按单帧短脉冲工作：8K 成片每帧约 0.3 秒，10% 档位就是忙 0.3 秒、停 3 秒；想进一步缩短单次脉冲，可降低深度计算高度或成片宽度上限。自动=按前台 CPU/键鼠活动降速。"
        gpuLabel.toolTip = gpuPopup.toolTip
        gpuStatusLabel.toolTip = "自动模式当前使用的预算"
        gpuStatusLabel.widthAnchor.constraint(equalToConstant: 62).isActive = true
        syncGPUPopup()

        let toolbar = Layout.horizontalStack(
            [addFileButton, addFolderButton, removeSelectedButton, clearQueueButton, Layout.spacer(),
             gpuLabel, gpuPopup, gpuStatusLabel, startButton, cancelButton],
            spacing: 8
        )
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(toolbar)

        dropView.translatesAutoresizingMaskIntoConstraints = false
        dropView.onDrop = { [weak self] urls in
            self?.model.addFiles(urls)
        }
        root.addSubview(dropView)

        scrollStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scrollStack)

        let statusBar = NSView()
        statusBar.applyBackground(Theme.statusBackground)
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(statusBar)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),

            presetStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            presetStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),

            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            toolbar.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 14),
            toolbar.heightAnchor.constraint(equalToConstant: 30),

            dropView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            dropView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            dropView.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 12),
            dropView.heightAnchor.constraint(equalToConstant: 58),

            scrollStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            scrollStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            scrollStack.topAnchor.constraint(equalTo: dropView.bottomAnchor, constant: 10),
            scrollStack.bottomAnchor.constraint(equalTo: statusBar.topAnchor, constant: -2),

            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 38),

            statusLabel.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -20),
            statusLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
        ])

        refresh()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // 页面被容器缓存后再次显示时，系统不一定会再调 viewDidAppear；
        // 定时器只创建一次并常驻，隐藏时由 window 检查跳过刷新。
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, self.view.window != nil else { return }
            self.refresh()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func refresh() {
        let visible = model.jobs.filter { job in
            switch job.state {
            case .queued, .running, .paused, .interrupted:
                return true
            default:
                return false
            }
        }
        // 只增删变化的卡片；添加 1 个文件时不再把已有的几十张卡全部重建。
        visibleJobIDs = visible.map(\.id)
        pruneSelection(visibleIDs: Set(visibleJobIDs))
        syncCards(visible)
        for job in visible {
            cards[job.id]?.update(job: job)
        }
        applySelection()
        refreshHeader()
        refreshStatus()
    }

    private func syncCards(_ jobs: [Job]) {
        let wanted = Set(jobs.map(\.id))
        let staleIDs = cards.keys.filter { !wanted.contains($0) }
        for id in staleIDs {
            guard let card = cards.removeValue(forKey: id) else { continue }
            removeFromStack(card)
        }

        if jobs.isEmpty {
            showEmptyCardIfNeeded()
            return
        }
        removeEmptyCard()

        var created = 0
        for job in jobs where cards[job.id] == nil {
            guard created < Self.cardsPerBatch else { break }
            cards[job.id] = makeCard(for: job)
            created += 1
        }

        let views = jobs.compactMap { cards[$0.id] }
        if views.count < jobs.count {
            // 还有卡片没建完：本轮回调里只做一小批，下一轮 run loop 继续。
            DispatchQueue.main.async { [weak self] in self?.refresh() }
            return
        }
        let current = scrollStack.stack.arrangedSubviews
        let sameOrder = current.count == views.count
            && zip(current, views).allSatisfy { pair in pair.0 === pair.1 }
        if !sameOrder {
            scrollStack.syncOrder(views)
        }
    }

    private func makeCard(for job: Job) -> JobCardView {
        let card = JobCardView(model: model, job: job)
        card.onDetail = { [weak self] id in self?.openDetail(id) }
        card.onSelect = { [weak self] id, modifiers in
            self?.handleSelection(id, modifiers: modifiers)
            self?.focusForKeyboard()
        }
        card.onRemove = { [weak self] id in self?.removeFromCard(id) }
        card.onQueueChanged = { [weak self] in self?.refresh() }
        card.setSelected(selection.contains(job.id))
        scrollStack.add(card)
        return card
    }

    private func showEmptyCardIfNeeded() {
        guard emptyCard == nil else { return }
        let card = CardView()
        let label = Theme.wrappedLabel(
            "还没有任务。把电影拖进上面的区域，或点击“添加视频”。\n选中默认预设后点“开始队列”，转换会自动排队执行。",
            size: 13
        )
        label.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            label.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
            label.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -24),
        ])
        scrollStack.add(card)
        emptyCard = card
    }

    private func removeEmptyCard() {
        guard let card = emptyCard else { return }
        removeFromStack(card)
        emptyCard = nil
    }

    private func removeFromStack(_ view: NSView) {
        scrollStack.stack.removeArrangedSubview(view)
        view.removeFromSuperview()
    }

    private func refreshHeader() {
        let waiting = model.queuedJobs.count
        subtitleLabel.stringValue = "\(waiting) 个等待 · \(model.activeJobs.count) 个进行中"
            + (waiting > 1 ? " · 用 ↑↓ 调整顺序" : "")
            + " · ⌘/⇧ 多选 · Delete 移除 · 空格预览"
        startButton.title = model.queueRunning
            ? (model.currentJobID == nil ? "暂停队列" : "完成当前后暂停")
            : "开始队列"
        startButton.bezelColor = model.queueRunning ? NSColor.systemOrange : Theme.accent
        cancelButton.isHidden = model.currentJobID == nil
        clearQueueButton.isEnabled = model.clearableQueueCount > 0

        syncGPUPopup()
        let ids = model.presets.map(\.id).joined(separator: ",")
        if ids != presetSignature {
            presetSignature = ids
            presetPopup.removeAllItems()
            presetPopup.addItems(withTitles: model.presets.map(\.name))
        }
        if let index = model.presets.firstIndex(where: { $0.id == model.settings.defaultPresetID }),
           presetPopup.indexOfSelectedItem != index {
            presetPopup.selectItem(at: index)
        }
    }

    private func refreshStatus() {
        if let job = model.currentJob {
            let progress = job.progress
            statusLabel.stringValue = [
                job.displayName,
                model.stageText,
                progress.percentText,
                String(format: "%.1f fps", progress.fps),
                "剩余 " + progress.etaText,
                model.fileSizeText(progress.outputBytes),
            ].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        } else if let toast = model.toast {
            statusLabel.stringValue = toast
        } else {
            let output = model.settings.outputDirMode == .sameFolder
                ? "源文件同目录"
                : PathRules.expand(model.settings.outputDir)
            statusLabel.stringValue = (model.queueRunning ? "队列运行中" : "队列空闲") + "  ·  输出：" + output
        }
    }

    private func openDetail(_ id: UUID) {
        let controller = JobDetailViewController(model: model, jobID: id)
        presentAsSheet(controller)
    }

    // MARK: - 多选与移除

    /// 队列只显示排队中/进行中/暂停/已中断的任务；选中集合随可见任务收敛。
    private func pruneSelection(visibleIDs: Set<UUID>) {
        selection.formIntersection(visibleIDs)
        if let anchor = selectionAnchor, !selection.contains(anchor) {
            selectionAnchor = nil
        }
        if selection.isEmpty, let primary = model.selectedJobID, visibleIDs.contains(primary) {
            // 从其他入口（例如新添加文件）设置的主选中项，这里让它显示为选中。
            selection = [primary]
            selectionAnchor = primary
        }
        if let primary = model.selectedJobID, !selection.contains(primary) {
            model.selectedJobID = preferredSelectionID()
        }
    }

    private func preferredSelectionID() -> UUID? {
        if let anchor = selectionAnchor, selection.contains(anchor) { return anchor }
        return visibleJobIDs.first { selection.contains($0) }
    }

    private func applySelection() {
        for (id, card) in cards {
            card.setSelected(selection.contains(id))
        }
        updateRemoveSelectedButton()
    }

    private func updateRemoveSelectedButton() {
        let count = removableSelection().count
        let title = count > 0 ? "移除选中 (\(count))" : "移除选中"
        if removeSelectedButton.title != title {
            removeSelectedButton.title = title
        }
        if removeSelectedButton.isEnabled != (count > 0) {
            removeSelectedButton.isEnabled = count > 0
        }
    }

    /// 点击卡片：普通点击单选，⌘ 点击加减选，⇧ 点击按当前顺序连选。
    private func handleSelection(_ id: UUID, modifiers: NSEvent.ModifierFlags) {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        let result = QueueSelection.apply(
            selection: selection,
            anchor: selectionAnchor,
            primary: model.selectedJobID,
            clicked: id,
            visibleIDs: visibleJobIDs,
            command: flags.contains(.command),
            shift: flags.contains(.shift)
        )
        selection = result.selection
        selectionAnchor = result.anchor
        if model.selectedJobID != result.primary {
            model.selectedJobID = result.primary
        }
        applySelection()
    }

    /// 正在转换/暂停的任务不能中途移除；其余（排队中、已中断）都可以。
    private func removableSelection() -> Set<UUID> {
        selection.filter { id in
            model.jobs.contains { $0.id == id && !$0.state.isActive }
        }
    }

    private func removeFromCard(_ id: UUID) {
        // 卡片在多选里时，「移除」按整批处理，避免用户以为只删了一个。
        if selection.contains(id), selection.count > 1 {
            removeJobs(selection)
        } else {
            removeJobs([id])
        }
    }

    @objc private func removeSelected() {
        removeSelectedJobs()
    }

    private func removeSelectedJobs() {
        removeJobs(selection)
    }

    private func removeJobs(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let removable = ids.filter { id in
            model.jobs.contains { $0.id == id && !$0.state.isActive }
        }
        guard !removable.isEmpty else {
            NSSound.beep()
            model.showToast("正在转换或暂停的任务不能移除")
            return
        }
        model.removeJobs(removable)
        selection.subtract(removable)
        if let anchor = selectionAnchor, !selection.contains(anchor) {
            selectionAnchor = nil
        }
        if let primary = model.selectedJobID, !selection.contains(primary) {
            model.selectedJobID = preferredSelectionID()
        }
        let blocked = ids.count - removable.count
        var message = "已移除 \(removable.count) 个任务"
        if blocked > 0 {
            message += "，\(blocked) 个正在转换/暂停的任务已保留"
        }
        model.showToast(message)
        refresh()
    }

    private func previewSelected() {
        guard let id = model.selectedJobID,
              let job = model.jobs.first(where: { $0.id == id }) else { return }
        model.previewSource(job)
    }

    /// 点选卡片后把键盘焦点交回队列页，空格键才会落到页面上。
    private func focusForKeyboard() {
        view.window?.makeFirstResponder(view)
    }

    @objc private func addVideos() {
        ImportBrowser.present(mode: .videos, from: self) { [weak self] urls in
            self?.model.addFiles(urls)
        }
    }

    @objc private func addFolder() {
        ImportBrowser.present(mode: .folder, from: self) { [weak self] urls in
            guard let self, let url = urls.first else { return }
            self.model.addFolder(url)
        }
    }

    @objc private func clearQueue() {
        let count = model.clearableQueueCount
        guard count > 0 else { return }
        let alert = NSAlert()
        alert.messageText = "清空队列？"
        var info = "会移除 \(count) 个尚未开始或已中断的任务，不会删除任何视频文件。\n"
            + "已完成/失败的历史记录不受影响；已中断卡片会一并移除。"
        if model.currentJobID != nil {
            info += "\n当前正在转换或暂停的任务会保留。"
        }
        alert.informativeText = info
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清空队列")
        alert.alertStyle = .warning
        if alert.runModal() == .alertSecondButtonReturn {
            model.clearQueuedJobs()
            refresh()
        }
    }

    @objc private func toggleQueue() {
        if model.queueRunning {
            model.pauseQueue()
        } else {
            model.startQueue()
        }
        refresh()
    }

    @objc private func cancelCurrent() {
        model.cancelCurrent()
    }

    @objc private func presetChanged() {
        let index = presetPopup.indexOfSelectedItem
        guard index >= 0, index < model.presets.count else { return }
        model.setDefaultPreset(model.presets[index].id)
    }

    private func syncGPUPopup() {
        let share = model.settings.gpuShareFraction
        let manualIndex = Self.gpuShares.firstIndex { abs($0 - share) < 0.001 } ?? 0
        let index = model.settings.gpuAutoEnabled ? 0 : manualIndex + 1
        if gpuPopup.indexOfSelectedItem != index {
            gpuPopup.selectItem(at: index)
        }
        gpuStatusLabel.stringValue = model.settings.gpuAutoEnabled
            ? "当前 \(Int((model.autoThrottleShare * 100).rounded()))%"
            : ""
    }

    @objc private func gpuShareChanged() {
        let index = gpuPopup.indexOfSelectedItem
        if index == 0 {
            model.setGPUAuto(true)
        } else {
            let manual = index - 1
            guard Self.gpuShares.indices.contains(manual) else { return }
            model.setGPUShare(Self.gpuShares[manual])
        }
        refresh()
    }

}

/// 队列页根视图：页面显示时拿到键盘焦点，按空格预览选中的原片。
final class QueueRootView: NSView {
    var onPreviewSelected: (() -> Void)?
    var onRemoveSelected: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // 页面刚挂到窗口时窗口可能还不是 key，等一帧再设焦点。
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window,
                  !(window.firstResponder is NSTextView),
                  !(window.firstResponder is NSTextField) else { return }
            window.makeFirstResponder(self)
        }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 49, modifiers.isEmpty {
            onPreviewSelected?()
            return
        }
        // 51 = Delete/退格，117 = 向前删除。
        if (event.keyCode == 51 || event.keyCode == 117), modifiers.isEmpty {
            onRemoveSelected?()
            return
        }
        super.keyDown(with: event)
    }
}

final class JobCardView: NSView, NSGestureRecognizerDelegate {
    var onDetail: ((UUID) -> Void)?
    var onSelect: ((UUID, NSEvent.ModifierFlags) -> Void)?
    var onRemove: ((UUID) -> Void)?
    var onQueueChanged: (() -> Void)?

    private let model: AppModel
    private let jobID: UUID
    private var isSelectedCard = false
    private var isDropTarget = false
    private var lastJob: Job?
    private var lastPosition: Int?
    private var lastQueuedCount = -1
    private var lastCurrentJobID: UUID?

    private let iconView = NSImageView()
    private let nameLabel = Theme.label("", size: 14, weight: .semibold)
    private let metaLabel = Theme.label("", size: 11, color: .secondaryLabelColor)
    private let messageLabel = Theme.label("", size: 11, color: .systemRed)
    private let badge = BadgeView()
    private let progressText = Theme.mono("", size: 11)
    private let progressBar = NSProgressIndicator()
    private let outputLabel = Theme.label("", size: 10, color: .tertiaryLabelColor)

    private lazy var startButton = Theme.button("开始", target: self, action: #selector(start))
    private lazy var pauseButton = Theme.button("暂停", target: self, action: #selector(pause))
    private lazy var resumeButton = Theme.button("继续", target: self, action: #selector(resume))
    private lazy var retryButton = Theme.button("重试", target: self, action: #selector(retry))
    private lazy var cancelButton = Theme.button("取消", target: self, action: #selector(cancel))
    private lazy var detailButton = Theme.button("详情", target: self, action: #selector(detail))
    private lazy var moveUpButton: NSButton = {
        let button = Theme.button("↑", target: self, action: #selector(moveJobUp))
        button.toolTip = "上移"
        return button
    }()
    private lazy var moveDownButton: NSButton = {
        let button = Theme.button("↓", target: self, action: #selector(moveJobDown))
        button.toolTip = "下移"
        return button
    }()
    private lazy var pinButton: NSButton = {
        let button = Theme.button("置顶", target: self, action: #selector(pinToTop))
        button.toolTip = "移到队列最前面"
        return button
    }()
    private lazy var dragHandle: QueueDragHandle = {
        let handle = QueueDragHandle(jobID: jobID)
        handle.cardView = self
        return handle
    }()
    private lazy var finderButton = Theme.button("定位", target: self, action: #selector(revealSource))
    private lazy var previewButton = Theme.button("预览", target: self, action: #selector(previewSource))
    private lazy var removeButton = Theme.button("移除", target: self, action: #selector(remove))

    init(model: AppModel, job: Job) {
        self.model = model
        self.jobID = job.id
        super.init(frame: .zero)
        applyCardStyle()
        registerForDraggedTypes([QueueDrag.type])
        build()
        update(job: job)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSImage(systemSymbolName: "film", accessibilityDescription: nil)
        iconView.contentTintColor = .secondaryLabelColor
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),
        ])

        nameLabel.lineBreakMode = .byTruncatingMiddle
        metaLabel.lineBreakMode = .byTruncatingTail
        messageLabel.maximumNumberOfLines = 1
        messageLabel.isHidden = true

        let nameStack = Layout.verticalStack([nameLabel, metaLabel, messageLabel], spacing: 3)
        nameStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        nameStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for label in [nameLabel, metaLabel, messageLabel] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        let rightStack = Layout.verticalStack([badge, progressText], spacing: 5, alignment: .trailing)
        rightStack.setContentHuggingPriority(.required, for: .horizontal)
        rightStack.setContentCompressionResistancePriority(.required, for: .horizontal)

        dragHandle.cardView = self
        dragHandle.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dragHandle.widthAnchor.constraint(equalToConstant: 12),
            dragHandle.heightAnchor.constraint(equalToConstant: 22),
        ])
        let reorderStack = Layout.horizontalStack([moveUpButton, moveDownButton, pinButton],
                                                  spacing: 4)
        reorderStack.setContentHuggingPriority(.required, for: .horizontal)

        let topRow = Layout.horizontalStack(
            [dragHandle, iconView, nameStack, Layout.spacer(), reorderStack, rightStack],
            spacing: 10, alignment: .top
        )
        topRow.translatesAutoresizingMaskIntoConstraints = false

        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 100
        progressBar.controlSize = .small
        progressBar.isHidden = true
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.heightAnchor.constraint(equalToConstant: 6).isActive = true

        let buttonRow = Layout.horizontalStack(
            [startButton, pauseButton, resumeButton, retryButton, cancelButton,
             detailButton, finderButton, previewButton, removeButton,
             Layout.spacer(), outputLabel],
            spacing: 7
        )
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        for button in [startButton, pauseButton, resumeButton, retryButton, cancelButton,
                       detailButton, finderButton, previewButton, removeButton] {
            button.controlSize = .small
            button.bezelStyle = .rounded
        }
        for button in [moveUpButton, moveDownButton] {
            button.controlSize = .small
            button.bezelStyle = .rounded
            button.widthAnchor.constraint(equalToConstant: 26).isActive = true
        }
        pinButton.controlSize = .small
        pinButton.bezelStyle = .rounded
        pinButton.widthAnchor.constraint(equalToConstant: 42).isActive = true
        outputLabel.lineBreakMode = .byTruncatingMiddle
        outputLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let main = Layout.verticalStack([topRow, progressBar, buttonRow], spacing: 8)
        main.translatesAutoresizingMaskIntoConstraints = false
        addSubview(main)
        NSLayoutConstraint.activate([
            main.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            main.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            main.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            main.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            topRow.widthAnchor.constraint(equalTo: main.widthAnchor),
            buttonRow.widthAnchor.constraint(equalTo: main.widthAnchor),
            progressBar.widthAnchor.constraint(equalTo: main.widthAnchor),
        ])

        let singleClick = NSClickGestureRecognizer(target: self, action: #selector(selectCard))
        singleClick.numberOfClicksRequired = 1
        singleClick.delegate = self
        addGestureRecognizer(singleClick)

        let doubleClick = NSClickGestureRecognizer(target: self, action: #selector(detail))
        doubleClick.numberOfClicksRequired = 2
        doubleClick.delegate = self
        addGestureRecognizer(doubleClick)
    }

    /// 手柄区域的鼠标事件交给手柄自己处理，避免单击手势吞掉拖动。
    /// 点在卡片空白处时由 mouseDown 处理，手势不重复触发（否则 ⌘ 点击会切换两次）。
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        if dragHandle.frame.contains(point) { return false }
        return hitTest(point) !== self
    }

    func update(job: Job) {
        let position = job.state == .queued ? model.queuePosition(of: job.id) : nil
        let queuedCount = model.queuedJobCount
        let currentJobID = model.currentJobID
        // 每 0.5 秒的刷新只更新真正变化的卡片，避免整页 84 张卡重复改文案造成拖动卡顿。
        guard job != lastJob
                || position != lastPosition
                || queuedCount != lastQueuedCount
                || currentJobID != lastCurrentJobID else { return }
        lastJob = job
        lastPosition = position
        lastQueuedCount = queuedCount
        lastCurrentJobID = currentJobID

        nameLabel.stringValue = job.displayName
        metaLabel.stringValue = job.metaLine
        badge.set(job.state.displayName, color: job.state.nsColor)
        iconView.contentTintColor = job.state.nsColor

        let active = job.state == .running || job.state == .paused
        progressBar.isHidden = !active
        progressBar.doubleValue = job.progress.percent

        if let position {
            let preset = job.presetName.map { " · " + $0 } ?? ""
            progressText.stringValue = "第 \(position)/\(model.queuedJobCount) 位" + preset
        } else if active {
            progressText.stringValue = "\(job.progress.percentText) · \(String(format: "%.1f", job.progress.fps)) fps · 剩余 \(job.progress.etaText)"
        } else if let preset = job.presetName {
            progressText.stringValue = preset
        } else {
            progressText.stringValue = ""
        }

        if job.state == .failed || job.state == .interrupted, let message = job.errorMessage {
            messageLabel.isHidden = false
            messageLabel.stringValue = message
            messageLabel.textColor = job.state == .failed ? .systemRed : .systemOrange
        } else {
            messageLabel.isHidden = true
        }

        startButton.isHidden = job.state != .queued
        startButton.isEnabled = model.currentJobID == nil
        dragHandle.isHidden = position == nil
        moveUpButton.isHidden = position == nil
        moveDownButton.isHidden = position == nil
        pinButton.isHidden = position == nil
        moveUpButton.isEnabled = position.map { $0 > 1 } ?? false
        moveDownButton.isEnabled = position.map { $0 < model.queuedJobCount } ?? false
        pinButton.isEnabled = position.map { $0 > 1 } ?? false
        pauseButton.isHidden = !(job.state == .running && model.currentJobID == job.id)
        resumeButton.isHidden = !(job.state == .paused && model.currentJobID == job.id)
        cancelButton.isHidden = !(job.state.isActive && model.currentJobID == job.id)
        retryButton.isHidden = !(job.state == .interrupted || job.state == .failed)
        removeButton.isEnabled = !job.state.isActive
        outputLabel.stringValue = "输出：" + job.outputURL.lastPathComponent
        outputLabel.toolTip = job.outputPath
    }

    @objc private func selectCard() {
        notifySelection(with: NSApp.currentEvent)
    }

    private func notifySelection(with event: NSEvent?) {
        let modifiers = event?.modifierFlags ?? []
        onSelect?(jobID, modifiers)
    }

    override func mouseDown(with event: NSEvent) {
        notifySelection(with: event)
        super.mouseDown(with: event)
    }

    func setSelected(_ selected: Bool) {
        guard selected != isSelectedCard else { return }
        isSelectedCard = selected
        updateBorder()
    }

    private func updateBorder() {
        let emphasized = isSelectedCard || isDropTarget
        layer?.borderWidth = emphasized ? 2 : 1
        if isDropTarget {
            layer?.borderColor = NSColor.systemBlue.cgColor
        } else if isSelectedCard {
            layer?.borderColor = Theme.accent.cgColor
        } else {
            layer?.borderColor = NSColor.white.withAlphaComponent(0.06).cgColor
        }
    }

    private func draggedJobID(_ sender: NSDraggingInfo) -> UUID? {
        guard let source = QueueDrag.jobID(from: sender),
              source != jobID,
              model.jobs.first(where: { $0.id == source })?.state == .queued,
              model.jobs.first(where: { $0.id == jobID })?.state == .queued else {
            return nil
        }
        return source
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard draggedJobID(sender) != nil else { return [] }
        isDropTarget = true
        updateBorder()
        return .move
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggedJobID(sender) != nil ? .move : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropTarget = false
        updateBorder()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        draggedJobID(sender) != nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let source = draggedJobID(sender) else { return false }
        isDropTarget = false
        updateBorder()
        let moved = model.moveQueuedJob(source, toward: jobID)
        if moved { onQueueChanged?() }
        return moved
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        isDropTarget = false
        updateBorder()
    }

    @objc private func start() { model.start(jobID) }
    @objc private func pause() { model.pauseCurrent() }
    @objc private func resume() { model.resumeCurrent() }
    @objc private func retry() { model.retry(jobID) }
    @objc private func cancel() { model.cancelCurrent() }
    @objc private func detail() { onDetail?(jobID) }
    @objc private func moveJobUp() {
        if model.moveQueuedJob(jobID, by: -1) { onQueueChanged?() }
    }
    @objc private func moveJobDown() {
        if model.moveQueuedJob(jobID, by: 1) { onQueueChanged?() }
    }
    @objc private func pinToTop() {
        if model.moveQueuedJobToTop(jobID) { onQueueChanged?() }
    }
    @objc private func revealSource() {
        if let job = model.jobs.first(where: { $0.id == jobID }) {
            model.revealSource(job)
        }
    }
    @objc private func previewSource() {
        if let job = model.jobs.first(where: { $0.id == jobID }) {
            model.previewSource(job)
        }
    }
    @objc private func remove() { onRemove?(jobID) }
}
