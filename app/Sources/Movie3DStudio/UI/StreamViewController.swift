import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Movie3DCore

final class StreamViewController: NSViewController {
    private let model: AppModel
    private let titleLabel = Theme.label("Quest 串流", size: 26, weight: .bold)
    private let subtitleLabel = Theme.label("转换中也能看：浏览器打开索引页，点片名即可", size: 12,
                                            color: .secondaryLabelColor)
    private let scrollStack = ScrollStackView()

    private let statusDot = DotView()
    private let statusLabel = Theme.label("", size: 12, weight: .medium)
    private let startStopButton = Theme.button("启动串流", target: nil, action: nil, prominent: true)
    private let openButton = Theme.button("打开索引页", target: nil, action: nil)
    private let errorLabel = Theme.wrappedLabel("", size: 11, color: .systemOrange)
    private let localValue = Theme.mono("", size: 15, color: .labelColor)
    private let lanValue = Theme.mono("", size: 15, color: .labelColor)
    private let qrView = NSImageView()
    private let qrHint = Theme.label("手机/平板扫码", size: 10, color: .tertiaryLabelColor)
    private let adbLabel = Theme.label("", size: 12, color: .secondaryLabelColor)
    private let dirLabel = Theme.mono("", size: 11)
    private var timer: Timer?
    private var lastQRText = ""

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

        startStopButton.target = self
        startStopButton.action = #selector(toggleStream)
        openButton.target = self
        openButton.action = #selector(openBrowser)
        localValue.isSelectable = true
        lanValue.isSelectable = true
        errorLabel.isHidden = true
        qrView.imageScaling = .scaleProportionallyUpOrDown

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

        buildCards()
        refresh()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            guard let self, self.view.window != nil else { return }
            self.refresh()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func buildCards() {
        let statusRow = Layout.horizontalStack(
            [statusDot, statusLabel, Layout.spacer(), startStopButton, openButton],
            spacing: 10
        )
        let statusStack = Layout.verticalStack([statusRow, errorLabel], spacing: 8)
        scrollStack.add(makeCard(title: "串流服务", content: statusStack))

        let copyLocal = Theme.button("复制", target: self, action: #selector(copyLocal))
        let copyLan = Theme.button("复制", target: self, action: #selector(copyLan))
        copyLocal.controlSize = .small
        copyLan.controlSize = .small

        let usbRow = Layout.horizontalStack(
            [Theme.label("USB（推荐）", size: 11, color: .secondaryLabelColor),
             localValue, copyLocal, Layout.spacer()],
            spacing: 8
        )
        let lanRow = Layout.horizontalStack(
            [Theme.label("局域网", size: 11, color: .secondaryLabelColor),
             lanValue, copyLan, Layout.spacer()],
            spacing: 8
        )
        let addressStack = Layout.verticalStack([usbRow, lanRow], spacing: 9)

        let qrBox = NSView()
        qrBox.wantsLayer = true
        qrBox.layer?.cornerRadius = 8
        qrBox.layer?.backgroundColor = NSColor.white.cgColor
        qrView.translatesAutoresizingMaskIntoConstraints = false
        qrBox.addSubview(qrView)
        NSLayoutConstraint.activate([
            qrBox.widthAnchor.constraint(equalToConstant: 148),
            qrBox.heightAnchor.constraint(equalToConstant: 148),
            qrView.leadingAnchor.constraint(equalTo: qrBox.leadingAnchor, constant: 8),
            qrView.trailingAnchor.constraint(equalTo: qrBox.trailingAnchor, constant: -8),
            qrView.topAnchor.constraint(equalTo: qrBox.topAnchor, constant: 8),
            qrView.bottomAnchor.constraint(equalTo: qrBox.bottomAnchor, constant: -8),
        ])
        let qrStack = Layout.verticalStack([qrBox, qrHint], spacing: 6, alignment: .centerX)

        let addressRow = Layout.horizontalStack(
            [addressStack, Layout.spacer(), qrStack],
            spacing: 18, alignment: .top
        )
        scrollStack.add(makeCard(title: "观看地址", content: addressRow))

        let refreshButton = Theme.button("刷新 USB", target: self, action: #selector(refreshADB))
        refreshButton.controlSize = .small
        let adbRow = Layout.horizontalStack([adbLabel, Layout.spacer(), refreshButton], spacing: 10)
        let adbHint = Theme.wrappedLabel(
            "头显需开启开发者模式并允许 USB 调试。启动串流时会自动执行 adb reverse，把头显的 localhost 映射到这台 Mac。",
            size: 11
        )
        scrollStack.add(makeCard(title: "USB / ADB", content: Layout.verticalStack([adbRow, adbHint], spacing: 8)))

        let revealButton = Theme.button("在 Finder 中打开", target: self, action: #selector(openDirectory))
        revealButton.controlSize = .small
        let dirRow = Layout.horizontalStack([dirLabel, Layout.spacer(), revealButton], spacing: 10)
        scrollStack.add(makeCard(title: "串流目录", content: dirRow))

        let help = Theme.wrappedLabel(
            "1. 打开上面的地址，点选片子。\n2. 全屏页面 → 全屏视频。\n3. 浏览器底部“屏幕”图标 → Display Mode → 3D Side-by-Side。",
            size: 12
        )
        scrollStack.add(makeCard(title: "在头显里怎么开 3D", content: help))
    }

    private func makeCard(title: String, content: NSView) -> CardView {
        let card = CardView()
        let heading = Theme.label(title, size: 12, weight: .semibold, color: .secondaryLabelColor)
        let stack = Layout.verticalStack([heading, content], spacing: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
        ])
        if content is NSStackView {
            // let horizontal rows stretch
            (content as? NSStackView)?.setHuggingPriority(.defaultLow, for: .horizontal)
        }
        return card
    }

    private func refresh() {
        let running = model.stream.running
        statusDot.color = running ? .systemGreen : .systemGray
        statusLabel.stringValue = running ? "运行中 · 端口 \(model.stream.port)" : "未启动"
        startStopButton.title = running ? "停止串流" : "启动串流"
        startStopButton.bezelColor = running ? .systemRed : Theme.accent
        startStopButton.contentTintColor = .white
        openButton.isEnabled = running
        errorLabel.isHidden = model.stream.errorMessage == nil
        errorLabel.stringValue = model.stream.errorMessage ?? ""
        localValue.stringValue = model.stream.localURL
        lanValue.stringValue = model.stream.lanURL ?? "（仅本机 / USB）"
        adbLabel.stringValue = model.stream.adbMessage
        dirLabel.stringValue = PathRules.expand(model.settings.streamDir)

        // 二维码是给手机/平板扫的，只有局域网地址才有意义；USB 用 localhost 扫码打不开。
        let qrText = running ? (model.stream.lanURL ?? "") : ""
        if qrText != lastQRText {
            lastQRText = qrText
            qrView.image = qrText.isEmpty ? nil : Self.qrImage(qrText)
        }
        qrView.isHidden = qrText.isEmpty
        qrHint.isHidden = qrText.isEmpty
        qrView.superview?.isHidden = qrText.isEmpty
    }

    @objc private func toggleStream() {
        if model.stream.running {
            model.stopStream()
        } else {
            model.startStream()
        }
        refresh()
    }

    @objc private func openBrowser() {
        guard let url = URL(string: model.stream.localURL) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func copyLocal() {
        model.copy(model.stream.localURL)
    }

    @objc private func copyLan() {
        if let lan = model.stream.lanURL { model.copy(lan) }
    }

    @objc private func refreshADB() {
        model.refreshADB()
    }

    @objc private func openDirectory() {
        let url = URL(fileURLWithPath: PathRules.expand(model.settings.streamDir))
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
