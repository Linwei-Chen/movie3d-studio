import AppKit
import UniformTypeIdentifiers
import Movie3DCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        buildMenu()
        windowController = MainWindowController(model: model)
        windowController?.showWindow(nil)
        windowController?.window?.makeKeyAndOrderFront(nil)
        windowController?.window?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)

    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            AppModel.shared.addFiles(urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        Task { @MainActor in
            AppModel.shared.shutdown()
        }
    }

    private func buildMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 Movie3D Studio",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 Movie3D Studio",
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 Movie3D Studio",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        // File
        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "文件")
        let addVideo = NSMenuItem(title: "添加视频…", action: #selector(addVideos), keyEquivalent: "o")
        addVideo.target = self
        fileMenu.addItem(addVideo)
        let addFolder = NSMenuItem(title: "添加文件夹…", action: #selector(addFolder), keyEquivalent: "O")
        addFolder.target = self
        fileMenu.addItem(addFolder)
        fileMenu.addItem(.separator())
        let reveal = NSMenuItem(title: "在 Finder 中打开输出目录", action: #selector(openOutputFolder), keyEquivalent: "")
        reveal.target = self
        fileMenu.addItem(reveal)
        fileItem.submenu = fileMenu

        // Edit (standard text editing)
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        // Conversion
        let conversionItem = NSMenuItem()
        mainMenu.addItem(conversionItem)
        let conversionMenu = NSMenu(title: "转换")
        let start = NSMenuItem(title: "开始 / 继续队列", action: #selector(startQueue), keyEquivalent: "r")
        start.target = self
        conversionMenu.addItem(start)
        let pause = NSMenuItem(title: "完成当前任务后暂停队列", action: #selector(pauseQueue), keyEquivalent: "")
        pause.target = self
        conversionMenu.addItem(pause)
        let cancel = NSMenuItem(title: "取消当前任务", action: #selector(cancelCurrent), keyEquivalent: ".")
        cancel.target = self
        conversionMenu.addItem(cancel)
        conversionMenu.addItem(.separator())
        let env = NSMenuItem(title: "环境检查…", action: #selector(showEnvironment), keyEquivalent: "")
        env.target = self
        conversionMenu.addItem(env)
        conversionItem.submenu = conversionMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func addVideos() {
        let panel = NSOpenPanel()
        panel.message = "选择要转换为 3D 的视频"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = videoTypes()
        if panel.runModal() == .OK {
            AppModel.shared.addFiles(panel.urls)
        }
    }

    @objc private func addFolder() {
        let panel = NSOpenPanel()
        panel.message = "选择包含视频的文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            AppModel.shared.addFolderInternal(url, recursive: AppModel.shared.settings.recursiveDefault)
        }
    }

    @objc private func openOutputFolder() {
        let model = AppModel.shared
        let path = model.settings.outputDirMode == .fixedFolder
            ? PathRules.expand(model.settings.outputDir)
            : NSHomeDirectory() + "/Movies"
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func startQueue() { AppModel.shared.startQueue() }
    @objc private func pauseQueue() { AppModel.shared.pauseQueue() }
    @objc private func cancelCurrent() { AppModel.shared.cancelCurrent() }

    @objc private func showEnvironment() {
        guard let window = NSApp.keyWindow,
              let root = window.contentViewController else { return }
        let controller = EnvironmentViewController(model: AppModel.shared)
        root.presentAsSheet(controller)
    }

    private func videoTypes() -> [UTType] {
        var types: [UTType] = [.movie, .video, .mpeg4Movie, .quickTimeMovie, .mpeg2Video]
        for ext in ["mkv", "ts", "m2ts", "avi", "webm", "wmv", "flv", "3gp", "ogv"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }
}
