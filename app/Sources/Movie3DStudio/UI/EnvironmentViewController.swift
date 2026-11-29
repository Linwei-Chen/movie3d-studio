import AppKit
import Movie3DCore

final class EnvironmentViewController: NSViewController {
    private let model: AppModel
    private let titleLabel = Theme.label("环境检查", size: 22, weight: .bold)
    private let summaryLabel = Theme.label("", size: 12, color: .secondaryLabelColor)
    private let scrollStack = ScrollStackView()
    private let recheckButton = Theme.button("重新检测", target: nil, action: nil)

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 640, height: 600)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        root.applyBackground(Theme.windowBackground)
        view = root

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        scrollStack.translatesAutoresizingMaskIntoConstraints = false
        recheckButton.translatesAutoresizingMaskIntoConstraints = false
        recheckButton.target = self
        recheckButton.action = #selector(recheck)
        let closeButton = Theme.button("关闭", target: self, action: #selector(close))
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.keyEquivalent = "\r"

        root.addSubview(titleLabel)
        root.addSubview(summaryLabel)
        root.addSubview(scrollStack)
        root.addSubview(recheckButton)
        root.addSubview(closeButton)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            summaryLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            summaryLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            scrollStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            scrollStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            scrollStack.topAnchor.constraint(equalTo: summaryLabel.bottomAnchor, constant: 10),
            scrollStack.bottomAnchor.constraint(equalTo: recheckButton.topAnchor, constant: -8),
            recheckButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            recheckButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            closeButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            closeButton.centerYAnchor.constraint(equalTo: recheckButton.centerYAnchor),
        ])
        reload()
    }

    private func reload() {
        scrollStack.removeAll()
        if model.isCheckingEngine {
            summaryLabel.stringValue = "正在检查 Python、MPS、引擎补丁和磁盘…"
            let card = CardView()
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.startAnimation(nil)
            spinner.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(spinner)
            NSLayoutConstraint.activate([
                spinner.centerXAnchor.constraint(equalTo: card.centerXAnchor),
                spinner.centerYAnchor.constraint(equalTo: card.centerYAnchor),
                card.heightAnchor.constraint(equalToConstant: 90),
            ])
            scrollStack.add(card)
            return
        }
        guard let report = model.engineReport else {
            summaryLabel.stringValue = "还没有检测结果"
            return
        }
        if report.canRun {
            summaryLabel.stringValue = report.hasWarnings
                ? "可以使用，但有几项需要注意" : "一切就绪"
            summaryLabel.textColor = report.hasWarnings ? .systemOrange : .systemGreen
        } else {
            summaryLabel.stringValue = "有 \(report.failedTitles.count) 项会影响转换"
            summaryLabel.textColor = .systemRed
        }
        for item in report.items {
            scrollStack.add(itemRow(item))
        }
    }

    private func itemRow(_ item: CheckItem) -> NSView {
        let card = CardView()
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol(for: item.status), accessibilityDescription: nil)
        icon.contentTintColor = color(for: item.status)
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
        ])
        let title = Theme.label(item.title, size: 12, weight: .semibold)
        let detail = Theme.wrappedLabel(item.detail, size: 11)
        var rows: [NSView] = [detail]
        if let fix = item.fix {
            rows.append(Theme.wrappedLabel("处理：" + fix, size: 11, color: .systemOrange))
        }
        let text = Layout.verticalStack([title] + rows, spacing: 3)
        let row = Layout.horizontalStack([icon, text, Layout.spacer()], spacing: 10, alignment: .top)
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])
        return card
    }

    private func symbol(for status: CheckStatus) -> String {
        switch status {
        case .ok: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.octagon.fill"
        }
    }

    private func color(for status: CheckStatus) -> NSColor {
        switch status {
        case .ok: return .systemGreen
        case .warn: return .systemOrange
        case .fail: return .systemRed
        }
    }

    @objc private func recheck() {
        summaryLabel.stringValue = "正在检测…"
        Task {
            await model.checkEngine()
            await MainActor.run { self.reload() }
        }
    }

    @objc private func close() {
        dismiss(self)
    }
}
