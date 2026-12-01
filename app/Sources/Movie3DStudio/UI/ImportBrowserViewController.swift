import AppKit
import Movie3DCore

/// 选择文件/文件夹的模式。
enum ImportBrowserMode {
    case videos
    case folder
    case anyFile

    var title: String {
        switch self {
        case .videos: return "添加视频"
        case .folder: return "添加文件夹"
        case .anyFile: return "选择文件"
        }
    }

    var message: String {
        switch self {
        case .videos: return "点文件夹在右侧展开下一级，选中一个或多个视频后点「添加视频」。"
        case .folder: return "点文件夹在右侧展开下一级，最右侧的文件夹就是当前选择（含所有子文件夹里的视频）；点「选择此文件夹」确认。"
        case .anyFile: return "点文件夹在右侧展开下一级，选中文件后点「选择」。"
        }
    }

    var allowsMultipleSelection: Bool {
        self == .videos
    }
}

/// 目录中的一项。文件浏览器内部的轻量模型。
private let importColumnWidth: CGFloat = 240

private struct BrowserEntry {
    let url: URL
    let isDirectory: Bool
    let size: Int64?
    let modified: Date?
}

private enum BrowserDirectoryReader {
    static func read(_ url: URL, mode: ImportBrowserMode) -> Result<[BrowserEntry], Error> {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isRegularFileKey, .isPackageKey,
            .fileSizeKey, .contentModificationDateKey,
        ]
        do {
            let contents = try FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            var result: [BrowserEntry] = []
            for item in contents {
                guard let values = try? item.resourceValues(forKeys: keys) else { continue }
                let isDirectory = values.isDirectory == true && values.isPackage != true
                if isDirectory {
                    result.append(BrowserEntry(url: item, isDirectory: true, size: nil,
                                               modified: values.contentModificationDate))
                    continue
                }
                guard values.isRegularFile == true else { continue }
                switch mode {
                case .videos, .folder:
                    // 文件夹模式也显示视频文件，方便确认目录内容；但文件不可选。
                    guard PathRules.isCandidateName(item) else { continue }
                case .anyFile:
                    break
                }
                result.append(BrowserEntry(
                    url: item,
                    isDirectory: false,
                    size: values.fileSize.map(Int64.init),
                    modified: values.contentModificationDate
                ))
            }
            result.sort { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent)
                    == .orderedAscending
            }
            return .success(result)
        } catch {
            return .failure(error)
        }
    }
}

private final class BrowserRowCell: NSTableCellView {
    let detailLabel = Theme.label("", size: 10, color: .tertiaryLabelColor)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        let name = Theme.label("", size: 12)
        name.lineBreakMode = .byTruncatingMiddle
        name.translatesAutoresizingMaskIntoConstraints = false
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailLabel.alignment = .right
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        detailLabel.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(icon)
        addSubview(name)
        addSubview(detailLabel)
        imageView = icon
        textField = name

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 17),
            icon.heightAnchor.constraint(equalToConstant: 17),

            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.trailingAnchor.constraint(lessThanOrEqualTo: detailLabel.leadingAnchor, constant: -6),

            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            detailLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            detailLabel.widthAnchor.constraint(equalToConstant: 58),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// 分栏浏览器中的一列。每一列独立读取目录、独立滚动。
private final class BrowserColumn: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let url: URL

    var onOpenFolder: ((URL) -> Void)?
    var onSelectionChanged: (() -> Void)?
    var onFileDoubleClicked: (() -> Void)?
    var onLoaded: (() -> Void)?

    private let mode: ImportBrowserMode
    private let table = NSTableView()
    private let tableContainer = FlippedView()
    private let tableScroll = NSScrollView()
    private let headerLabel = Theme.label("", size: 11, weight: .medium)
    private let emptyLabel = Theme.label("", size: 12, color: .tertiaryLabelColor)
    private var entries: [BrowserEntry] = []
    private var loadToken = 0
    private var suppressSelectionCallback = false

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    init(url: URL, mode: ImportBrowserMode, selecting target: URL?) {
        self.url = url.standardizedFileURL
        self.mode = mode
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = Theme.windowBackground.cgColor
        // 这一列的 frame 由 ColumnsDocumentView 手动摆放。若交给 Auto Layout，
        // 引擎会按内部约束（头部 27pt + 无固有高度的滚动区）把整列压成 27pt。
        translatesAutoresizingMaskIntoConstraints = true

        let header = NSView()
        header.applyBackground(Theme.statusBackground)
        header.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)

        let headerIcon = NSImageView()
        headerIcon.image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)
        headerIcon.contentTintColor = .secondaryLabelColor
        headerIcon.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerIcon)
        headerLabel.stringValue = FileManager.default.displayName(atPath: self.url.path)
        headerLabel.toolTip = self.url.path
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerLabel)

        let headerSeparator = NSBox()
        headerSeparator.boxType = .separator
        headerSeparator.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerSeparator)

        table.headerView = nil
        table.rowHeight = 28
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = mode.allowsMultipleSelection
        table.allowsEmptySelection = true
        table.usesAlternatingRowBackgroundColors = false
        table.focusRingType = .none
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name")))
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)

        tableContainer.addSubview(table)
        tableScroll.hasVerticalScroller = true
        tableScroll.autohidesScrollers = true
        tableScroll.drawsBackground = false
        tableScroll.borderType = .noBorder
        tableScroll.translatesAutoresizingMaskIntoConstraints = false
        tableScroll.documentView = tableContainer
        addSubview(tableScroll)

        emptyLabel.alignment = .center
        emptyLabel.lineBreakMode = .byTruncatingTail
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyLabel)

        let columnSeparator = NSView()
        columnSeparator.wantsLayer = true
        columnSeparator.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        columnSeparator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(columnSeparator)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.topAnchor.constraint(equalTo: topAnchor),
            header.heightAnchor.constraint(equalToConstant: 27),

            headerIcon.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 9),
            headerIcon.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            headerIcon.widthAnchor.constraint(equalToConstant: 13),
            headerIcon.heightAnchor.constraint(equalToConstant: 13),
            headerLabel.leadingAnchor.constraint(equalTo: headerIcon.trailingAnchor, constant: 6),
            headerLabel.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -8),
            headerLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            headerSeparator.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            headerSeparator.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            headerSeparator.heightAnchor.constraint(equalToConstant: 1),

            tableScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            tableScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            tableScroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            tableScroll.bottomAnchor.constraint(equalTo: bottomAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: tableScroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tableScroll.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: tableScroll.leadingAnchor, constant: 12),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: tableScroll.trailingAnchor, constant: -12),

            columnSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),
            columnSeparator.topAnchor.constraint(equalTo: topAnchor),
            columnSeparator.bottomAnchor.constraint(equalTo: bottomAnchor),
            columnSeparator.widthAnchor.constraint(equalToConstant: 1),
        ])

        load(selecting: target)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        resizeTable()
    }

    /// NSTableView 会把自己的高度缩回“行数高度”，行少时还会贴在滚动区底部。
    /// 外面套一个可翻转容器：容器至少和可视区一样高，表格在容器顶部。
    private func resizeTable() {
        let clip = tableScroll.contentView.bounds
        guard clip.width > 0, clip.height > 0 else { return }
        let contentHeight = CGFloat(entries.count) * table.rowHeight
        let containerHeight = max(contentHeight, clip.height)
        let containerSize = NSSize(width: clip.width, height: containerHeight)
        if tableContainer.frame.size != containerSize {
            tableContainer.frame = NSRect(origin: .zero, size: containerSize)
        }
        let tableSize = NSSize(width: clip.width, height: contentHeight)
        if table.frame.size != tableSize {
            table.frame = NSRect(origin: .zero, size: tableSize)
            table.needsDisplay = true
        }
        if let tableColumn = table.tableColumns.first, tableColumn.width != clip.width {
            tableColumn.width = clip.width
        }
    }

    private func refreshTableLayout() {
        needsLayout = true
        layoutSubtreeIfNeeded()
        // 表格第一次布局时 frame 可能还是 0；等 frame 撑开后再 reload，
        // 否则行虽然建出来了，却不会画到屏幕上。
        table.reloadData()
        // reloadData 后 NSTableView 会按列宽重算自己的 frame，这里再压回可视区宽度。
        resizeTable()
        table.needsDisplay = true
        tableScroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
        tableScroll.reflectScrolledClipView(tableScroll.contentView)
    }

    private func load(selecting target: URL?) {
        loadToken += 1
        let token = loadToken
        let loadURL = url
        let loadMode = mode
        emptyLabel.stringValue = "正在读取…"
        emptyLabel.isHidden = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = BrowserDirectoryReader.read(loadURL, mode: loadMode)
            DispatchQueue.main.async {
                guard let self, token == self.loadToken else { return }
                switch result {
                case .success(let found):
                    self.entries = found
                    self.emptyLabel.stringValue = self.emptyText(for: found)
                    self.emptyLabel.isHidden = !found.isEmpty
                    self.emptyLabel.toolTip = nil
                    self.refreshTableLayout()
                    if let target, let row = found.firstIndex(where: {
                        $0.url.standardizedFileURL == target.standardizedFileURL
                    }) {
                        self.select(row: row)
                    }
                case .failure(let error):
                    self.entries = []
                    self.emptyLabel.stringValue = "无法读取这个文件夹"
                    self.emptyLabel.toolTip = error.localizedDescription
                    self.emptyLabel.isHidden = false
                    self.refreshTableLayout()
                }
                self.onLoaded?()
            }
        }
    }

    private func emptyText(for found: [BrowserEntry]) -> String {
        switch mode {
        case .videos: return "没有可转换的视频"
        case .folder, .anyFile: return "空文件夹"
        }
    }

    var folderCount: Int {
        entries.filter(\.isDirectory).count
    }

    var fileCount: Int {
        entries.count - folderCount
    }

    var selectedFiles: [URL] {
        selectedEntries.filter { !$0.isDirectory }.map(\.url)
    }

    var selectedDirectory: URL? {
        let selected = selectedEntries
        guard selected.count == 1, selected[0].isDirectory else { return nil }
        return selected[0].url
    }

    private var selectedEntries: [BrowserEntry] {
        table.selectedRowIndexes.compactMap { row in
            guard row >= 0, row < entries.count else { return nil }
            return entries[row]
        }
    }

    func select(row: Int) {
        guard row >= 0, row < entries.count else { return }
        suppressSelectionCallback = true
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        suppressSelectionCallback = false
    }

    func clearSelection() {
        suppressSelectionCallback = true
        table.deselectAll(nil)
        suppressSelectionCallback = false
    }

    func focusTable() {
        window?.makeFirstResponder(table)
    }

    /// 只清掉文件选择，保留祖先文件夹的高亮（用于分栏路径）。
    func clearFileSelections() {
        var keep = IndexSet()
        for row in table.selectedRowIndexes where row >= 0 && row < entries.count {
            if entries[row].isDirectory { keep.insert(row) }
        }
        suppressSelectionCallback = true
        table.selectRowIndexes(keep, byExtendingSelection: false)
        suppressSelectionCallback = false
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard row >= 0, row < entries.count else { return false }
        if mode == .folder, !entries[row].isDirectory { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < entries.count else { return nil }
        let entry = entries[row]
        let identifier = NSUserInterfaceItemIdentifier("BrowserRowCell")
        let cell: BrowserRowCell
        if let reused = table.makeView(withIdentifier: identifier, owner: self) as? BrowserRowCell {
            cell = reused
        } else {
            cell = BrowserRowCell()
            cell.identifier = identifier
        }

        cell.imageView?.image = icon(for: entry)
        cell.textField?.stringValue = entry.url.lastPathComponent
        cell.textField?.textColor = entry.isDirectory
            ? .labelColor
            : (mode == .folder ? .tertiaryLabelColor : .labelColor)
        if entry.isDirectory {
            cell.detailLabel.stringValue = "›"
            cell.detailLabel.font = .systemFont(ofSize: 14)
            cell.detailLabel.textColor = .tertiaryLabelColor
        } else if let size = entry.size {
            cell.detailLabel.stringValue = Self.sizeFormatter.string(fromByteCount: size)
            cell.detailLabel.font = .systemFont(ofSize: 10)
            cell.detailLabel.textColor = .tertiaryLabelColor
        } else {
            cell.detailLabel.stringValue = ""
        }
        var tooltip = entry.url.path
        if let modified = entry.modified {
            tooltip += "\n修改时间：" + DateFormatter.localizedString(
                from: modified, dateStyle: .medium, timeStyle: .short)
        }
        cell.toolTip = tooltip
        return cell
    }

    private func icon(for entry: BrowserEntry) -> NSImage? {
        if entry.isDirectory {
            return NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)
        }
        switch mode {
        case .videos, .folder:
            return NSImage(systemSymbolName: "film", accessibilityDescription: nil)
        case .anyFile:
            return NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !suppressSelectionCallback else { return }
        let selected = selectedEntries
        let isModifierClick = !(NSApp.currentEvent?.modifierFlags
            .intersection([.command, .shift]).isEmpty ?? true)
        if selected.count == 1, selected[0].isDirectory, !isModifierClick {
            onOpenFolder?(selected[0].url)
        } else {
            onSelectionChanged?()
        }
    }

    @objc private func doubleClicked() {
        let row = table.clickedRow
        guard row >= 0, row < entries.count else { return }
        if entries[row].isDirectory {
            onOpenFolder?(entries[row].url)
        } else if mode != .folder {
            onFileDoubleClicked?()
        }
    }
}

/// 横向排列的列容器，手动布局，避免嵌套滚动视图和 Auto Layout 打架。
private final class ColumnsDocumentView: NSView {
    let columnWidth = importColumnWidth
    private var columnViews: [NSView] = []

    override var isFlipped: Bool { true }

    func setColumns(_ views: [NSView]) {
        for view in columnViews where view.superview === self {
            view.removeFromSuperview()
        }
        columnViews = views
        for view in views {
            addSubview(view)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        for (index, view) in columnViews.enumerated() {
            view.frame = NSRect(x: CGFloat(index) * columnWidth, y: 0,
                                width: columnWidth, height: height)
        }
    }
}

private final class ColumnsScrollView: NSScrollView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// 内置分栏文件浏览器，替代 NSOpenPanel。
///
/// 系统的文件面板由独立的 openAndSavePanelService 承载，面板里的搜索框会触发
/// 输入法激活。部分第三方输入法（例如搜狗）的 XPC 无响应时，整个面板会卡住。
/// 这里完全不使用搜索框和系统面板服务，只用多列 NSTableView 展示目录，
/// 点文件夹在右侧追加一列，左边层级保留，行为接近 Finder 的分栏视图。
final class ImportBrowserViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onCompletion: (([URL]) -> Void)?

    private enum SidebarRow {
        case section(String)
        case place(title: String, symbol: String, url: URL)
    }

    private static let recentKey = "Movie3D.ImportBrowser.recentFolders"
    private static let maxRecent = 8

    private let mode: ImportBrowserMode
    private let fileManager = FileManager.default

    private var currentURL: URL
    private var columns: [BrowserColumn] = []
    private var sidebarRows: [SidebarRow] = []
    private var history: [URL] = []
    private var historyIndex = -1

    private let titleLabel: NSTextField
    private let messageLabel: NSTextField
    private let backButton = NSButton()
    private let forwardButton = NSButton()
    private let upButton = NSButton()
    private let refreshButton = NSButton()
    private let pathControl = NSPathControl()
    private let sidebarTable = NSTableView()
    private let columnsScroll = ColumnsScrollView()
    private let columnsDocument = ColumnsDocumentView()
    private let statusLabel = Theme.label("", size: 11, color: .secondaryLabelColor)
    private let cancelButton = Theme.button("取消", target: nil, action: nil)
    private let confirmButton = Theme.button("添加视频", target: nil, action: nil, prominent: true)

    init(mode: ImportBrowserMode, initialDirectory: URL? = nil) {
        self.mode = mode
        self.currentURL = Self.resolveStartDirectory(initialDirectory)
        self.titleLabel = Theme.label(mode.title, size: 20, weight: .bold)
        self.messageLabel = Theme.label(mode.message, size: 11, color: .secondaryLabelColor)
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 960, height: 620)
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func resolveStartDirectory(_ url: URL?) -> URL {
        let fallback = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        guard let url else { return fallback.standardizedFileURL }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            return (isDirectory.boolValue ? url : url.deletingLastPathComponent()).standardizedFileURL
        }
        return fallback.standardizedFileURL
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 620))
        root.applyBackground(Theme.windowBackground)
        // presentAsSheet 会按视图的 fittingSize 定窗口大小；滚动区没有固有高度，
        // 不显式给最小尺寸的话整张面板会塌成一条。
        root.widthAnchor.constraint(greaterThanOrEqualToConstant: 900).isActive = true
        root.heightAnchor.constraint(greaterThanOrEqualToConstant: 560).isActive = true
        view = root

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(titleLabel)
        root.addSubview(messageLabel)

        configureNavigationButton(backButton, symbol: "chevron.left", tooltip: "后退",
                                  action: #selector(goBack))
        configureNavigationButton(forwardButton, symbol: "chevron.right", tooltip: "前进",
                                  action: #selector(goForward))
        configureNavigationButton(upButton, symbol: "arrow.up", tooltip: "上一级",
                                  action: #selector(goUp))
        configureNavigationButton(refreshButton, symbol: "arrow.clockwise", tooltip: "刷新",
                                  action: #selector(refresh))

        pathControl.pathStyle = .standard
        pathControl.isEditable = false
        pathControl.target = self
        pathControl.action = #selector(pathClicked)
        pathControl.translatesAutoresizingMaskIntoConstraints = false
        pathControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathControl.toolTip = "点击路径中的文件夹可直接跳转"

        let navBar = Layout.horizontalStack(
            [backButton, forwardButton, upButton, refreshButton, pathControl],
            spacing: 6
        )
        navBar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(navBar)

        let sidebarScroll = NSScrollView()
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.autohidesScrollers = true
        sidebarScroll.drawsBackground = true
        sidebarScroll.backgroundColor = Theme.sidebarBackground
        sidebarScroll.borderType = .noBorder
        sidebarScroll.translatesAutoresizingMaskIntoConstraints = false

        sidebarTable.headerView = nil
        sidebarTable.style = .sourceList
        sidebarTable.rowHeight = 28
        sidebarTable.backgroundColor = .clear
        sidebarTable.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sidebar")))
        sidebarTable.dataSource = self
        sidebarTable.delegate = self
        sidebarTable.autoresizingMask = [.width]
        sidebarScroll.documentView = sidebarTable
        root.addSubview(sidebarScroll)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(divider)

        columnsScroll.hasHorizontalScroller = true
        columnsScroll.hasVerticalScroller = false
        columnsScroll.autohidesScrollers = true
        columnsScroll.scrollerStyle = .overlay
        columnsScroll.drawsBackground = false
        columnsScroll.borderType = .noBorder
        columnsScroll.translatesAutoresizingMaskIntoConstraints = false
        columnsScroll.documentView = columnsDocument
        columnsScroll.onLayout = { [weak self] in self?.updateColumnsDocumentSize() }
        root.addSubview(columnsScroll)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(statusLabel)

        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        confirmButton.target = self
        confirmButton.action = #selector(confirm)
        confirmButton.keyEquivalent = "\r"
        confirmButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(cancelButton)
        root.addSubview(confirmButton)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            messageLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            messageLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            messageLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),

            navBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            navBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            navBar.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 10),
            navBar.heightAnchor.constraint(equalToConstant: 24),

            sidebarScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            sidebarScroll.topAnchor.constraint(equalTo: navBar.bottomAnchor, constant: 10),
            sidebarScroll.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -10),
            sidebarScroll.widthAnchor.constraint(equalToConstant: 176),

            divider.leadingAnchor.constraint(equalTo: sidebarScroll.trailingAnchor, constant: 4),
            divider.topAnchor.constraint(equalTo: sidebarScroll.topAnchor),
            divider.bottomAnchor.constraint(equalTo: sidebarScroll.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),

            columnsScroll.leadingAnchor.constraint(equalTo: divider.trailingAnchor, constant: 6),
            columnsScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            columnsScroll.topAnchor.constraint(equalTo: sidebarScroll.topAnchor),
            columnsScroll.bottomAnchor.constraint(equalTo: sidebarScroll.bottomAnchor),
            columnsScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 360),

            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            statusLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),

            confirmButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            confirmButton.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: confirmButton.leadingAnchor, constant: -8),
            cancelButton.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: cancelButton.leadingAnchor, constant: -12),
        ])

        rebuildSidebar()
        history = [currentURL]
        historyIndex = 0
        navigate(to: currentURL, addToHistory: false)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        columns.last?.focusTable()
    }

    private func configureNavigationButton(_ button: NSButton, symbol: String, tooltip: String,
                                          action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        button.imagePosition = .imageOnly
        button.bezelStyle = .texturedRounded
        button.isBordered = true
        button.target = self
        button.action = action
        button.toolTip = tooltip
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 28),
            button.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    // MARK: - 分栏

    private func makeColumn(url: URL, selecting target: URL?) -> BrowserColumn {
        let column = BrowserColumn(url: url, mode: mode, selecting: target)
        column.onOpenFolder = { [weak self, weak column] url in
            guard let self, let column else { return }
            self.openFolder(url, from: column)
        }
        column.onSelectionChanged = { [weak self, weak column] in
            guard let self, let column else { return }
            self.selectionChanged(in: column)
        }
        column.onFileDoubleClicked = { [weak self] in self?.confirm() }
        column.onLoaded = { [weak self, weak column] in
            guard let self, let column,
                  self.columns.contains(where: { $0 === column }) else { return }
            self.updateStatus()
        }
        return column
    }

    private func resetColumns(to target: URL) {
        let target = target.standardizedFileURL
        var chain: [URL] = [target]
        var cursor = target
        while chain.count < 3 {
            let parent = cursor.deletingLastPathComponent().standardizedFileURL
            if parent.path == cursor.path { break }
            chain.insert(parent, at: 0)
            cursor = parent
        }

        columns = chain.enumerated().map { index, url in
            let selected = index + 1 < chain.count ? chain[index + 1] : nil
            return makeColumn(url: url, selecting: selected)
        }
        columnsDocument.setColumns(columns)
        updateColumnsDocumentSize()
        scrollToEnd()
        statusLabel.stringValue = "正在读取…"
        updateConfirmState()
    }

    private func openFolder(_ url: URL, from column: BrowserColumn) {
        guard let index = columns.firstIndex(where: { $0 === column }) else { return }
        let target = url.standardizedFileURL

        if index + 1 < columns.count,
           columns[index + 1].url.standardizedFileURL == target {
            currentURL = target
            pathControl.url = target
            return
        }

        if index + 1 < columns.count {
            columns.removeSubrange((index + 1)...)
        }
        let newColumn = makeColumn(url: target, selecting: nil)
        columns.append(newColumn)
        columnsDocument.setColumns(columns)
        updateColumnsDocumentSize()

        for other in columns where other !== column {
            other.clearFileSelections()
        }

        currentURL = target
        pathControl.url = target
        recordHistory(target)
        updateNavigationButtons()
        selectSidebarRow(for: target)
        statusLabel.stringValue = "正在读取…"
        updateConfirmState()
        scrollToEnd()
    }

    private func selectionChanged(in column: BrowserColumn) {
        guard let index = columns.firstIndex(where: { $0 === column }) else { return }
        if !column.selectedFiles.isEmpty {
            // 在祖先列里点文件，视为回到该目录；右侧更深的列收起。
            if index + 1 < columns.count {
                columns.removeSubrange((index + 1)...)
                columnsDocument.setColumns(columns)
                updateColumnsDocumentSize()
                scrollToEnd()
            }
            for other in columns where other !== column {
                other.clearFileSelections()
            }
            currentURL = column.url
            pathControl.url = column.url
            syncHistory(to: column.url)
            updateNavigationButtons()
            selectSidebarRow(for: column.url)
        }
        updateStatus()
    }

    private func updateColumnsDocumentSize() {
        let width = max(CGFloat(columns.count) * columnsDocument.columnWidth,
                        columnsScroll.contentView.bounds.width)
        let height = max(columnsScroll.contentView.bounds.height, 1)
        let size = NSSize(width: width, height: height)
        guard columnsDocument.frame.size != size else { return }
        columnsDocument.setFrameSize(size)
        columnsDocument.needsLayout = true
        columnsDocument.layoutSubtreeIfNeeded()
    }

    private func scrollToEnd() {
        view.layoutSubtreeIfNeeded()
        updateColumnsDocumentSize()
        let maxX = max(0, columnsDocument.frame.width - columnsScroll.contentView.bounds.width)
        columnsScroll.contentView.scroll(to: NSPoint(x: maxX, y: 0))
        columnsScroll.reflectScrolledClipView(columnsScroll.contentView)
    }

    // MARK: - 导航

    private func navigate(to url: URL, addToHistory: Bool = true) {
        let target = url.standardizedFileURL
        currentURL = target
        pathControl.url = target
        resetColumns(to: target)
        if addToHistory {
            recordHistory(target)
        }
        updateNavigationButtons()
        selectSidebarRow(for: target)
    }

    private func recordHistory(_ url: URL) {
        let target = url.standardizedFileURL
        if historyIndex + 1 < history.count {
            history.removeSubrange((historyIndex + 1)...)
        }
        if history.last?.standardizedFileURL != target {
            history.append(target)
        }
        historyIndex = history.count - 1
    }

    /// 选中祖先列里的文件后，把历史游标同步到该目录，避免后退到已收起的深层目录。
    private func syncHistory(to url: URL) {
        let target = url.standardizedFileURL
        if let index = history.lastIndex(where: { $0.standardizedFileURL == target }) {
            historyIndex = index
            if index + 1 < history.count {
                history.removeSubrange((index + 1)...)
            }
        } else {
            recordHistory(target)
        }
    }

    @objc private func goBack() {
        guard historyIndex > 0 else { return }
        historyIndex -= 1
        navigate(to: history[historyIndex], addToHistory: false)
    }

    @objc private func goForward() {
        guard historyIndex + 1 < history.count else { return }
        historyIndex += 1
        navigate(to: history[historyIndex], addToHistory: false)
    }

    @objc private func goUp() {
        let parent = currentURL.deletingLastPathComponent()
        guard parent.path != currentURL.path else { return }
        navigate(to: parent)
    }

    @objc private func refresh() {
        resetColumns(to: currentURL)
        updateStatus()
    }

    @objc private func pathClicked(_ sender: NSPathControl) {
        guard let url = sender.clickedPathItem?.url else { return }
        guard url.standardizedFileURL != currentURL.standardizedFileURL else { return }
        navigate(to: url)
    }

    private func updateNavigationButtons() {
        backButton.isEnabled = historyIndex > 0
        forwardButton.isEnabled = historyIndex + 1 < history.count
        upButton.isEnabled = currentURL.path != "/"
    }

    // MARK: - 状态与确认

    private func updateStatus() {
        guard let active = columns.last else {
            statusLabel.stringValue = ""
            updateConfirmState()
            return
        }
        let folders = active.folderCount
        let files = active.fileCount
        switch mode {
        case .videos:
            var text = "\(folders) 个文件夹 · \(files) 个视频"
            let selected = active.selectedFiles.count
            if selected > 0 { text += " · 已选 \(selected) 个" }
            statusLabel.stringValue = text
        case .folder:
            statusLabel.stringValue = files > 0
                ? "\(folders) 个文件夹 · \(files) 个视频"
                : "\(folders) 个文件夹"
        case .anyFile:
            var text = "\(folders) 个文件夹 · \(files) 个文件"
            let selected = active.selectedFiles.count
            if selected > 0 { text += " · 已选 \(selected) 个" }
            statusLabel.stringValue = text
        }
        updateConfirmState()
    }

    private func updateConfirmState() {
        switch mode {
        case .videos, .anyFile:
            let count = columns.last?.selectedFiles.count ?? 0
            if mode == .videos {
                confirmButton.title = count > 1 ? "添加 \(count) 个视频" : "添加视频"
            } else {
                confirmButton.title = count > 1 ? "选择 \(count) 个文件" : "选择"
            }
            confirmButton.isEnabled = count > 0
        case .folder:
            confirmButton.title = "选择此文件夹"
            confirmButton.isEnabled = true
        }
    }

    @objc private func confirm() {
        let urls: [URL]
        switch mode {
        case .videos, .anyFile:
            urls = columns.last?.selectedFiles ?? []
        case .folder:
            urls = [currentURL]
        }
        guard !urls.isEmpty else {
            NSSound.beep()
            return
        }
        rememberCurrentDirectory()
        let completion = onCompletion
        dismiss(self)
        completion?(urls)
    }

    @objc private func cancel() {
        dismiss(self)
    }

    // MARK: - 侧边栏

    private func rebuildSidebar() {
        var rows: [SidebarRow] = [.section("常用位置")]
        var seen = Set<String>()
        for favorite in Self.favorites() {
            let path = favorite.url.standardizedFileURL.path
            guard !seen.contains(path) else { continue }
            seen.insert(path)
            rows.append(.place(title: favorite.title, symbol: favorite.symbol, url: favorite.url))
        }

        let recents = recentDirectories()
        if !recents.isEmpty {
            rows.append(.section("最近使用"))
            for url in recents {
                rows.append(.place(title: url.lastPathComponent, symbol: "clock", url: url))
            }
        }

        let volumes = Self.extraVolumes()
        if !volumes.isEmpty {
            rows.append(.section("磁盘"))
            for url in volumes {
                rows.append(.place(title: url.lastPathComponent, symbol: "externaldrive", url: url))
            }
        }

        sidebarRows = rows
        sidebarTable.reloadData()
        selectSidebarRow(for: currentURL)
    }

    private static func favorites() -> [(title: String, symbol: String, url: URL)] {
        let manager = FileManager.default
        var result: [(title: String, symbol: String, url: URL)] = []
        let specs: [(String, String, FileManager.SearchPathDirectory)] = [
            ("影片", "film", .moviesDirectory),
            ("下载", "arrow.down.circle", .downloadsDirectory),
            ("桌面", "desktopcomputer", .desktopDirectory),
            ("文稿", "doc.text", .documentDirectory),
        ]
        for (title, symbol, directory) in specs {
            if let url = manager.urls(for: directory, in: .userDomainMask).first {
                result.append((title: title, symbol: symbol, url: url))
            }
        }
        result.append((title: "主目录", symbol: "house", url: URL(fileURLWithPath: NSHomeDirectory())))
        result.append((title: "电脑", symbol: "internaldrive", url: URL(fileURLWithPath: "/")))
        return result
    }

    private static func extraVolumes() -> [URL] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsInternalKey]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.filter { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return values?.volumeIsInternal != true && url.path != "/"
        }
    }

    private func recentDirectories() -> [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        return paths.compactMap { path in
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return nil }
            return URL(fileURLWithPath: path)
        }
    }

    private func rememberCurrentDirectory() {
        let path = currentURL.standardizedFileURL.path
        var paths = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        paths.removeAll { $0 == path }
        paths.insert(path, at: 0)
        if paths.count > Self.maxRecent {
            paths.removeLast(paths.count - Self.maxRecent)
        }
        UserDefaults.standard.set(paths, forKey: Self.recentKey)
    }

    private func selectSidebarRow(for url: URL) {
        let path = url.standardizedFileURL.path
        for (index, row) in sidebarRows.enumerated() {
            guard case .place(_, _, let placeURL) = row else { continue }
            if placeURL.standardizedFileURL.path == path {
                sidebarTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                sidebarTable.scrollRowToVisible(index)
                return
            }
        }
        sidebarTable.deselectAll(nil)
    }

    // MARK: - 侧边栏表格

    func numberOfRows(in tableView: NSTableView) -> Int {
        sidebarRows.count
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        guard row >= 0, row < sidebarRows.count else { return false }
        if case .section = sidebarRows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard row >= 0, row < sidebarRows.count else { return false }
        if case .section = sidebarRows[row] { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < sidebarRows.count else { return nil }
        switch sidebarRows[row] {
        case .section(let title):
            let identifier = NSUserInterfaceItemIdentifier("BrowserSectionCell")
            let cell: NSTableCellView
            if let reused = sidebarTable.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
                cell = reused
            } else {
                cell = NSTableCellView()
                cell.identifier = identifier
                let label = Theme.label("", size: 10, weight: .semibold, color: .tertiaryLabelColor)
                label.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(label)
                cell.textField = label
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                    label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                    label.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: 4),
                ])
            }
            cell.textField?.stringValue = title
            return cell
        case .place(let title, let symbol, let url):
            let identifier = NSUserInterfaceItemIdentifier("BrowserSidebarCell")
            let cell: NSTableCellView
            if let reused = sidebarTable.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
                cell = reused
            } else {
                cell = NSTableCellView()
                cell.identifier = identifier
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                image.contentTintColor = .secondaryLabelColor
                let label = Theme.label("", size: 12)
                label.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(image)
                cell.addSubview(label)
                cell.imageView = image
                cell.textField = label
                NSLayoutConstraint.activate([
                    image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                    image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    image.widthAnchor.constraint(equalToConstant: 15),
                    image.heightAnchor.constraint(equalToConstant: 15),
                    label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 7),
                    label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                    label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            }
            cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            cell.textField?.stringValue = title
            cell.toolTip = url.path
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let changed = notification.object as? NSTableView, changed === sidebarTable else { return }
        let row = sidebarTable.selectedRow
        guard row >= 0, row < sidebarRows.count,
              case .place(_, _, let url) = sidebarRows[row] else { return }
        guard url.standardizedFileURL != currentURL.standardizedFileURL else { return }
        navigate(to: url)
    }
}

/// 统一从当前窗口的根视图控制器弹出内置浏览器。
enum ImportBrowser {
    static func present(mode: ImportBrowserMode, from controller: NSViewController,
                        initialDirectory: URL? = nil,
                        completion: @escaping ([URL]) -> Void) {
        let browser = ImportBrowserViewController(mode: mode, initialDirectory: initialDirectory)
        browser.onCompletion = completion
        let host = controller.view.window?.contentViewController ?? controller
        host.presentAsSheet(browser)
    }
}
