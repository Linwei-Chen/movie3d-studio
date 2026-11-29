import AppKit
import Movie3DCore

final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: ((SidebarItem) -> Void)?

    private let model: AppModel
    private let table = NSTableView()
    private let engineDot = DotView()
    private let engineLabel = Theme.label("正在检测环境…", size: 11, color: .secondaryLabelColor)
    private var timer: Timer?
    private let addButton = Theme.button("添加视频", target: nil, action: nil, prominent: true)

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        root.applyBackground(Theme.windowBackground)
        view = root

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "cube.transparent", accessibilityDescription: nil)
        icon.contentTintColor = Theme.accent
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20),
        ])

        let title = Theme.label("Movie3D Studio", size: 16, weight: .bold)
        let titleRow = Layout.horizontalStack([icon, title], spacing: 8)
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(titleRow)

        let engineRow = Layout.horizontalStack([engineDot, engineLabel], spacing: 6)
        engineRow.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(engineRow)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        table.headerView = nil
        table.rowHeight = 34
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main")))
        table.delegate = self
        table.dataSource = self
        table.autoresizingMask = [.width]
        scroll.documentView = table
        root.addSubview(scroll)

        addButton.target = self
        addButton.action = #selector(addVideos)
        addButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(addButton)

        NSLayoutConstraint.activate([
            titleRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            titleRow.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -12),
            titleRow.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            titleRow.heightAnchor.constraint(equalToConstant: 22),

            engineRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 17),
            engineRow.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -12),
            engineRow.topAnchor.constraint(equalTo: titleRow.bottomAnchor, constant: 8),

            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: engineRow.bottomAnchor, constant: 10),
            scroll.bottomAnchor.constraint(equalTo: addButton.topAnchor, constant: -10),

            addButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            addButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            addButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            addButton.heightAnchor.constraint(equalToConstant: 32),
        ])

        table.reloadData()
        if table.selectedRow < 0 {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        refreshEngine()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshEngine()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        timer?.invalidate()
        timer = nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        SidebarItem.allCases.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
        var cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
        if cell == nil {
            let created = NSTableCellView()
            created.identifier = identifier
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            image.contentTintColor = .secondaryLabelColor
            let text = NSTextField(labelWithString: "")
            text.font = .systemFont(ofSize: 13, weight: .medium)
            text.translatesAutoresizingMaskIntoConstraints = false
            created.addSubview(image)
            created.addSubview(text)
            created.imageView = image
            created.textField = text
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: created.leadingAnchor, constant: 8),
                image.centerYAnchor.constraint(equalTo: created.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
                text.trailingAnchor.constraint(equalTo: created.trailingAnchor, constant: -8),
                text.centerYAnchor.constraint(equalTo: created.centerYAnchor),
            ])
            cell = created
        }
        let item = SidebarItem.allCases[row]
        cell?.imageView?.image = NSImage(systemSymbolName: item.icon, accessibilityDescription: nil)
        cell?.textField?.stringValue = item.title
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0, row < SidebarItem.allCases.count else { return }
        onSelect?(SidebarItem.allCases[row])
    }

    private func refreshEngine() {
        guard let report = model.engineReport else {
            engineDot.color = .systemGray
            engineLabel.stringValue = model.isCheckingEngine ? "正在检测环境…" : "尚未检测"
            return
        }
        if report.canRun {
            engineDot.color = report.hasWarnings ? .systemOrange : .systemGreen
            engineLabel.stringValue = report.hasWarnings ? "引擎就绪（有提示）" : "引擎就绪 · MPS 可用"
        } else {
            engineDot.color = .systemRed
            engineLabel.stringValue = "环境异常 · 请打开设置"
        }
    }

    @objc private func addVideos() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "选择要转换为 3D 的视频"
        if panel.runModal() == .OK {
            model.addFiles(panel.urls)
        }
    }
}
