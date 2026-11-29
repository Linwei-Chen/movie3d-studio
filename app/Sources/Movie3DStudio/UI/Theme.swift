import AppKit
import Movie3DCore

enum Theme {
    static let accent = NSColor.systemBlue
    static let windowBackground = NSColor(calibratedRed: 0.075, green: 0.082, blue: 0.095, alpha: 1)
    static let sidebarBackground = NSColor(calibratedRed: 0.095, green: 0.104, blue: 0.120, alpha: 1)
    static let cardBackground = NSColor(calibratedRed: 0.135, green: 0.145, blue: 0.165, alpha: 1)
    static let statusBackground = NSColor(calibratedRed: 0.105, green: 0.115, blue: 0.132, alpha: 1)

    static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                      color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        return field
    }

    static func wrappedLabel(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                             color: NSColor = .secondaryLabelColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        return field
    }

    static func mono(_ text: String, size: CGFloat = 12,
                     color: NSColor = .secondaryLabelColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        return field
    }

    static func button(_ title: String, target: AnyObject?, action: Selector?,
                       prominent: Bool = false) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        if prominent {
            button.bezelColor = accent
            button.contentTintColor = .white
        }
        return button
    }

    static func checkbox(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
        NSButton(checkboxWithTitle: title, target: target, action: action)
    }

    static func popup(_ items: [String]) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: items)
        return popup
    }

    static func textField(_ text: String = "", mono: Bool = false) -> NSTextField {
        let field = NSTextField(string: text)
        field.bezelStyle = .roundedBezel
        field.font = mono ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12)
        field.lineBreakMode = .byTruncatingMiddle
        return field
    }
}

extension JobState {
    var nsColor: NSColor {
        switch self {
        case .queued: return .secondaryLabelColor
        case .running: return .systemBlue
        case .paused: return .systemOrange
        case .done: return .systemGreen
        case .failed: return .systemRed
        case .canceled: return .tertiaryLabelColor
        case .interrupted: return .systemOrange
        case .skipped: return .tertiaryLabelColor
        }
    }

    var symbol: String {
        switch self {
        case .queued: return "clock"
        case .running: return "waveform"
        case .paused: return "pause.circle"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .canceled: return "xmark.circle"
        case .interrupted: return "bolt.slash"
        case .skipped: return "forward.circle"
        }
    }
}

extension NSView {
    func pinEdges(to other: NSView, insets: NSEdgeInsets = NSEdgeInsetsZero) {
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: other.leadingAnchor, constant: insets.left),
            trailingAnchor.constraint(equalTo: other.trailingAnchor, constant: -insets.right),
            topAnchor.constraint(equalTo: other.topAnchor, constant: insets.top),
            bottomAnchor.constraint(equalTo: other.bottomAnchor, constant: -insets.bottom),
        ])
    }

    func applyCardStyle(radius: CGFloat = 10, background: NSColor = Theme.cardBackground) {
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.backgroundColor = background.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.06).cgColor
    }

    func applyBackground(_ color: NSColor, radius: CGFloat = 0) {
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.backgroundColor = color.cgColor
    }
}

final class CardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        applyCardStyle()
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class BadgeView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 9
        label.font = .systemFont(ofSize: 10, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ text: String, color: NSColor) {
        label.stringValue = text
        label.textColor = color
        layer?.backgroundColor = color.withAlphaComponent(0.16).cgColor
    }

    override var intrinsicContentSize: NSSize {
        let size = label.intrinsicContentSize
        return NSSize(width: size.width + 16, height: size.height + 6)
    }
}

final class DotView: NSView {
    var color: NSColor = .systemGray {
        didSet { layer?.backgroundColor = color.cgColor }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 3.5
        layer?.backgroundColor = color.cgColor
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 7),
            heightAnchor.constraint(equalToConstant: 7),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class DropView: NSView {
    var onDrop: (([URL]) -> Void)?
    private let titleLabel = Theme.label("把电影或文件夹拖到这里", size: 14, weight: .semibold)
    private let hintLabel = Theme.label("支持批量文件、整个文件夹；重复路径会自动忽略", size: 11,
                                        color: .secondaryLabelColor)
    private var targeted = false {
        didSet { updateStyle() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1.4
        addSubview(titleLabel)
        addSubview(hintLabel)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 13),
            hintLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            hintLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
        ])
        updateStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateStyle() {
        layer?.backgroundColor = Theme.accent.withAlphaComponent(targeted ? 0.14 : 0.04).cgColor
        layer?.borderColor = (targeted ? Theme.accent : NSColor.white.withAlphaComponent(0.10)).cgColor
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        targeted = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        targeted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        targeted = false
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
        ]
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                               options: options) as? [URL],
              !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }
}

/// 左上角为原点的容器，避免 NSScrollView 在内容不足一屏时把内容贴到底部。
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class ScrollStackView: NSView {
    let stack = NSStackView()
    private let scroll = NSScrollView()
    private let document = FlippedView()

    init(inset: CGFloat = 18, spacing: CGFloat = 10) {
        super.init(frame: .zero)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false

        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scroll.documentView = document

        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -inset),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: inset),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -inset),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func add(_ view: NSView, fullWidth: Bool = true) {
        stack.addArrangedSubview(view)
        if fullWidth {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    /// 只调整已有卡片的排列顺序，不重建视图，避免大队列拖动时整页卡顿。
    func syncOrder(_ views: [NSView]) {
        for (index, view) in views.enumerated() {
            stack.insertArrangedSubview(view, at: index)
        }
    }

    func removeAll() {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }
}

enum Layout {
    static func horizontalStack(_ views: [NSView], spacing: CGFloat = 10,
                                alignment: NSLayoutConstraint.Attribute = .centerY) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = spacing
        stack.alignment = alignment
        return stack
    }

    static func verticalStack(_ views: [NSView], spacing: CGFloat = 8,
                              alignment: NSLayoutConstraint.Attribute = .leading) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = spacing
        stack.alignment = alignment
        return stack
    }

    static func spacer() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }
}
