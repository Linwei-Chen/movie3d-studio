import AppKit

final class MainWindowController: NSWindowController {
    private let layout: MainSplitViewController

    init(model: AppModel) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Movie3D Studio"
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = false
        window.backgroundColor = Theme.windowBackground
        window.isRestorable = false

        let layout = MainSplitViewController(model: model)
        self.layout = layout
        super.init(window: window)

        window.contentView = layout.view
        window.contentMinSize = NSSize(width: 1060, height: 700)
        window.minSize = NSSize(width: 1060, height: 700)
        window.setContentSize(NSSize(width: 1180, height: 780))
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Sidebar + content, laid out with plain Auto Layout (no NSSplitViewController).
final class MainSplitViewController: NSViewController {
    private let model: AppModel
    private let sidebar: SidebarViewController
    private let container: ContainerViewController

    init(model: AppModel) {
        self.model = model
        self.sidebar = SidebarViewController(model: model)
        self.container = ContainerViewController(model: model)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1180, height: 700))
        root.applyBackground(Theme.windowBackground)
        root.translatesAutoresizingMaskIntoConstraints = true
        root.widthAnchor.constraint(greaterThanOrEqualToConstant: 1060).isActive = true
        root.heightAnchor.constraint(greaterThanOrEqualToConstant: 700).isActive = true
        view = root

        addChild(sidebar)
        addChild(container)

        let sidebarView = sidebar.view
        let contentView = container.view
        sidebarView.translatesAutoresizingMaskIntoConstraints = false
        contentView.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(sidebarView)
        root.addSubview(divider)
        root.addSubview(contentView)

        NSLayoutConstraint.activate([
            sidebarView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebarView.topAnchor.constraint(equalTo: root.topAnchor),
            sidebarView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebarView.widthAnchor.constraint(equalToConstant: 220),

            divider.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor),
            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),

            contentView.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            contentView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: root.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        sidebar.onSelect = { [weak container] item in
            container?.show(item)
        }
        container.show(.queue)
    }
}

final class ContainerViewController: NSViewController {
    private let model: AppModel
    private var current: NSViewController?
    private var cache: [SidebarItem: NSViewController] = [:]

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        view.applyBackground(Theme.windowBackground)
    }

    func show(_ item: SidebarItem) {
        current?.view.removeFromSuperview()
        current?.removeFromParent()

        let controller: NSViewController
        if let cached = cache[item] {
            controller = cached
        } else {
            controller = make(item)
            cache[item] = controller
        }
        addChild(controller)
        controller.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controller.view)
        controller.view.pinEdges(to: view)
        current = controller
    }

    private func make(_ item: SidebarItem) -> NSViewController {
        switch item {
        case .queue: return QueueViewController(model: model)
        case .history: return HistoryViewController(model: model)
        case .presets: return PresetsViewController(model: model)
        case .stream: return StreamViewController(model: model)
        case .settings: return SettingsViewController(model: model)
        }
    }
}
