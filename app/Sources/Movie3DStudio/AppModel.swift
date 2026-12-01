import Foundation
import AppKit
import CoreGraphics
import Darwin
import Movie3DCore

enum SidebarItem: String, CaseIterable, Identifiable {
    case queue, history, presets, stream, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .queue: return "转换队列"
        case .history: return "历史记录"
        case .presets: return "预设"
        case .stream: return "Quest 串流"
        case .settings: return "设置"
        }
    }

    var icon: String {
        switch self {
        case .queue: return "rectangle.stack"
        case .history: return "clock.arrow.circlepath"
        case .presets: return "slider.horizontal.3"
        case .stream: return "visionpro"
        case .settings: return "gearshape"
        }
    }
}

extension Notification.Name {
    static let movie3dOpenFiles = Notification.Name("Movie3DStudio.openFiles")
    static let movie3dWillTerminate = Notification.Name("Movie3DStudio.willTerminate")
}


final class AppModel {
    static let shared = AppModel()
    var settings: AppSettings
    var jobs: [Job]
    var presets: [Preset]
    var selection: SidebarItem? = .queue
    var selectedJobID: UUID?
    var queueRunning = false
    var currentJobID: UUID?
    var stageText = ""
    var engineReport: EngineReport?
    var isCheckingEngine = false
    var toast: String?
    var showJobDetail = false
    var showFileImporter = false
    var showFolderImporter = false
    var historyFilter: HistoryFilter = .all

    enum HistoryFilter: String, CaseIterable, Identifiable {
        case all, done, failed, canceled
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "全部"
            case .done: return "成功"
            case .failed: return "失败"
            case .canceled: return "取消/中断"
            }
        }
    }

    let stream: StreamService
    private let store: StateStore
    private let bridgeURL: URL
    private let serverURL: URL
    private var runner: JobRunner?
    private var caffeinate: Process?
    private var lastSizeCheck = Date.distantPast
    private var lastProgressSave = Date.distantPast
    private var toastToken = 0
    private var observers: [NSObjectProtocol] = []
    /// ffprobe 是阻塞的外部进程，限制并发，避免一次导入几百个文件时
    /// 拉起同样多的进程把 CPU/磁盘打满。
    private let metadataQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Movie3D Studio.metadata"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 4
        return queue
    }()
    private var pendingSave: DispatchWorkItem?
    private var saveScheduled = false
    private(set) var autoThrottleShare: Double = 1.0
    private var autoThrottleTimer: Timer?
    private var autoThrottlePolicy = AutoThrottlePolicy()
    private var autoCPUSamples: [pid_t: (ticks: UInt64, at: Date)] = [:]
    private var lastSystemCPUSample: (busy: UInt64, total: UInt64)?

    init() {
        let resourceRoot = ProcessInfo.processInfo.environment["M3D_RESOURCES"]
            .map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.resourceURL
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        bridgeURL = resourceRoot.appendingPathComponent("bridge/runner.py")
        serverURL = resourceRoot.appendingPathComponent("server/serve_range.py")

        store = StateStore()
        let state = store.load()
        settings = state.settings
        // 旧状态没有这个字段：默认限制到 8K 宽，避免 6K/8K 源片生成
        // Quest 3 解不动的超宽 SBS。用户可在设置里改成“自动”或其它宽度。
        if settings.maxOutputWidth == nil {
            settings.maxOutputWidth = 7680
        }
        jobs = state.jobs
        presets = state.presets
        stream = StreamService(serverURL: serverURL)

        for index in jobs.indices where jobs[index].state.isActive {
            jobs[index].state = .interrupted
            jobs[index].errorMessage = "上次退出时仍在转换"
            jobs[index].finishedAt = Date()
        }
        // 默认选中第一个排队任务，预设页的“应用到选中任务”开箱即可用。
        if selectedJobID == nil {
            selectedJobID = jobs.first(where: { $0.state == .queued })?.id
        }
        store.pruneLogs()
        save()

        observers.append(NotificationCenter.default.addObserver(
            forName: .movie3dOpenFiles, object: nil, queue: .main) { [weak self] note in
                guard let urls = note.object as? [URL] else { return }
                Task { @MainActor in self?.addFiles(urls) }
            })
        observers.append(NotificationCenter.default.addObserver(
            forName: .movie3dWillTerminate, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.shutdown() }
            })

        Task { await checkEngine() }
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Derived

    var queuedJobs: [Job] { jobs.filter { $0.state == .queued } }
    var activeJobs: [Job] { jobs.filter { $0.state.isActive } }
    var historyJobs: [Job] {
        let terminal = jobs.filter { $0.state.isTerminal }
            .sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
        switch historyFilter {
        case .all: return terminal
        case .done: return terminal.filter { $0.state == .done }
        case .failed: return terminal.filter { $0.state == .failed }
        case .canceled: return terminal.filter { [.canceled, .interrupted].contains($0.state) }
        }
    }
    var currentJob: Job? { currentJobID.flatMap { id in jobs.first { $0.id == id } } }
    var defaultPreset: Preset {
        presets.first { $0.id == settings.defaultPresetID } ?? presets.first ?? Preset.builtins[0]
    }
    var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1"
    }

    // MARK: - Persistence

    func save() {
        pendingSave?.cancel()
        pendingSave = nil
        saveScheduled = false
        store.save(PersistedState(settings: settings, jobs: jobs, presets: presets))
    }

    /// 批量导入时每个 ffprobe 都会带回一点新信息；如果每回来一个就全量写
    /// state.json，几百个文件会变成几百次主线程磁盘写。这里合并成最多每秒一次。
    private func scheduleSave(after delay: TimeInterval = 1.0) {
        saveScheduled = true
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.saveScheduled else { return }
            self.save()
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 临时提示只显示几秒，避免“已完成/已添加”一直占着状态栏。
    func showToast(_ message: String) {
        toastToken += 1
        let token = toastToken
        toast = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.toastToken == token else { return }
            self.toast = nil
        }
    }

    private func presentAlert(_ message: String, informative: String? = nil) {
        let alert = NSAlert()
        alert.messageText = message
        if let informative { alert.informativeText = informative }
        alert.alertStyle = .warning
        alert.runModal()
    }

    private func confirmOverwrite(_ count: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = "覆盖已有输出？"
        alert.informativeText = "有 \(count) 个输出文件已存在，继续会直接替换它们。"
        alert.addButton(withTitle: "覆盖")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .warning
        return alert.runModal() == .alertFirstButtonReturn
    }

    func commitSettings() {
        save()
        if let report = engineReport, !report.canRun {
            Task { await checkEngine() }
        }
    }

    // MARK: - Import

    func addFiles(_ urls: [URL]) {
        var added = 0
        var seen = Set(jobs.map { PathRules.canonicalPath($0.sourceURL) })
        if settings.collisionPolicy == .overwrite {
            let preset = defaultPreset
            var existing = Set<String>()
            for url in urls where PathRules.isCandidate(url) {
                let canonical = PathRules.canonicalPath(url)
                guard !seen.contains(canonical) else { continue }
                if let output = resolvedOutputURL(for: url, options: preset.options,
                                                  presetName: preset.name),
                   FileManager.default.fileExists(atPath: output.path) {
                    existing.insert(output.path)
                }
            }
            if !existing.isEmpty, !confirmOverwrite(existing.count) {
                return
            }
        }
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                // 文件夹可能很大，枚举放到后台，避免按钮点下后主线程冻结。
                addFolder(url)
                continue
            }
            guard PathRules.isCandidate(url) else { continue }
            let canonical = PathRules.canonicalPath(url)
            guard !seen.contains(canonical) else { continue }
            let preset = defaultPreset
            guard let output = resolvedOutputURL(for: url, options: preset.options,
                                                 presetName: preset.name) else { continue }
            let temp = preset.options.stream ? output : PathRules.tempURL(for: output)
            var job = Job(sourcePath: url.path,
                          outputPath: output.path,
                          tempPath: temp.path,
                          options: preset.options,
                          presetName: preset.name,
                          logPath: "")
            job.logPath = store.logURL(jobID: job.id).path
            jobs.append(job)
            seen.insert(canonical)
            added += 1
            probeMetadata(jobID: job.id)
        }
        save()
        if added > 0 {
            if selectedJobID == nil {
                selectedJobID = jobs.first(where: { $0.state == .queued })?.id
            }
            showToast("已添加 \(added) 个文件")
        }
    }

    /// 后台递归扫描文件夹，完成后回到主线程一次性入队。扫描期间不阻塞界面。
    /// 「添加文件夹」的语义就是把这个文件夹里（含所有子文件夹）的视频都加进来。
    func addFolder(_ url: URL) {
        showToast("正在扫描文件夹…")
        Task.detached(priority: .userInitiated) {
            let found = FolderScan.candidates(in: url, recursive: true)
            await MainActor.run { [weak self] in
                guard let self else { return }
                if found.isEmpty {
                    self.showToast("没有找到可转换的视频")
                } else {
                    self.addFiles(found)
                }
            }
        }
    }

    private func probeMetadata(jobID: UUID) {
        guard let job = jobs.first(where: { $0.id == jobID }) else { return }
        let path = job.sourcePath
        let ffprobe = PathRules.expand(settings.ffprobePath)
        metadataQueue.addOperation { [weak self] in
            let result = try? MetadataProbe.probe(path: path, ffprobe: ffprobe)
            Task { @MainActor [weak self] in
                self?.applyProbeResult(jobID: jobID, result: result)
            }
        }
    }

    private func applyProbeResult(jobID: UUID, result: VideoMeta?) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        if let meta = result {
            jobs[index].meta = meta
        } else if jobs[index].state == .queued {
            jobs[index].state = .failed
            jobs[index].errorMessage = "无法读取视频信息（文件损坏或路径不可访问）"
            jobs[index].finishedAt = Date()
        }
        scheduleSave()
    }

    private func resolvedOutputURL(for source: URL,
                                   options: ConversionOptions,
                                   presetName: String) -> URL? {
        if options.stream {
            let dir = URL(fileURLWithPath: PathRules.expand(settings.streamDir))
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let base = source.deletingPathExtension().lastPathComponent + "_3D_SBS"
            var candidate = dir.appendingPathComponent(base + ".mp4")
            var index = 1
            // .done 标记也算占用：文件被删但标记残留时，不能复用同一个名字，
            // 否则新转换会被索引页误标成“已完成”。
            while (FileManager.default.fileExists(atPath: candidate.path)
                   || FileManager.default.fileExists(atPath: candidate.path + ".done"))
                  && index < 999 {
                candidate = dir.appendingPathComponent("\(base) (\(index)).mp4")
                index += 1
            }
            return candidate
        }
        return PathRules.outputURL(for: source, settings: settings, presetName: presetName)
    }

    // MARK: - Editing

    func outputURL(for jobID: UUID, options: ConversionOptions, presetName: String?) -> URL? {
        guard let job = jobs.first(where: { $0.id == jobID }) else { return nil }
        return resolvedOutputURL(for: job.sourceURL, options: options,
                                 presetName: presetName ?? "preset")
    }


    func updateOptions(jobID: UUID, options: ConversionOptions) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }),
              !jobs[index].state.isActive else { return }
        jobs[index].options = options
        // 只调整“还没开始”的任务的输出路径；已完成任务的播放链接不能被改坏，
        // 重跑时 retry() 会重新计算输出名。
        if jobs[index].state == .queued,
           let output = resolvedOutputURL(for: jobs[index].sourceURL,
                                          options: options,
                                          presetName: jobs[index].presetName ?? "preset") {
            jobs[index].outputPath = output.path
            jobs[index].tempPath = (options.stream ? output : PathRules.tempURL(for: output)).path
        }
        save()
    }

    func renameJobPreset(jobID: UUID, name: String?) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[index].presetName = name
        save()
    }

    func removeJobs(_ ids: Set<UUID>) {
        let removable = jobs.filter { ids.contains($0.id) && !$0.state.isActive }.map(\.id)
        jobs.removeAll { removable.contains($0.id) }
        if let selected = selectedJobID, removable.contains(selected) {
            selectedJobID = nil
        }
        save()
    }

    func clearFinished() {
        jobs.removeAll { [.done, .failed, .canceled, .interrupted, .skipped].contains($0.state) }
        if let selected = selectedJobID,
           !jobs.contains(where: { $0.id == selected }) {
            selectedJobID = nil
        }
        save()
    }

    /// 队列页可批量清理的任务：尚未开始 + 上次退出留下的已中断。
    var clearableQueueCount: Int {
        jobs.filter { $0.state == .queued || $0.state == .interrupted }.count
    }

    /// 清掉尚未开始和已中断的队列任务；当前运行/暂停的任务和历史记录不动。
    func clearQueuedJobs() {
        let result = QueueCleanup.clear(
            jobs: jobs,
            selectedJobID: selectedJobID,
            currentJobID: currentJobID,
            includeInterrupted: true
        )
        guard result.removedCount > 0 else { return }
        jobs = result.jobs
        selectedJobID = result.selectedJobID
        if result.shouldStopQueue {
            queueRunning = false
            stopSleepAssertion()
        }
        save()
        showToast("已清理 \(result.removedCount) 个未开始或已中断的任务")
    }

    // MARK: - Queue

    func startQueue() {
        // 菜单/工具条的“开始 / 继续”也负责恢复当前暂停的任务。
        if let id = currentJobID,
           let index = jobs.firstIndex(where: { $0.id == id }),
           jobs[index].state == .paused {
            if !queueRunning {
                queueRunning = true
                startSleepAssertion()
            }
            resumeCurrent()
            return
        }
        guard !queueRunning else { return }
        guard !queuedJobs.isEmpty else {
            showToast("没有待转换的任务")
            return
        }
        queueRunning = true
        startSleepAssertion()
        processNext()
    }

    func pauseQueue() {
        guard queueRunning else { return }
        queueRunning = false
        stopSleepAssertion()
        showToast(currentJobID == nil ? "队列已暂停" : "当前任务完成后停止")
    }

    var queuedJobCount: Int { queuedJobs.count }

    /// 排队位置（从 1 开始）；只在 queued 任务里有值。
    func queuePosition(of jobID: UUID) -> Int? {
        queuedJobs.firstIndex(where: { $0.id == jobID }).map { $0 + 1 }
    }

    /// 在当前排队任务中上移/下移一格，正在转换和历史任务不受影响。
    @discardableResult
    func moveQueuedJob(_ jobID: UUID, by offset: Int) -> Bool {
        var order = queuedJobs.map(\.id)
        guard let position = order.firstIndex(of: jobID) else { return false }
        let target = position + offset
        guard order.indices.contains(target) else { return false }
        order.swapAt(position, target)
        return applyQueuedOrder(order)
    }

    /// 把任务移到队列最前面。
    @discardableResult
    func moveQueuedJobToTop(_ jobID: UUID) -> Bool {
        var order = queuedJobs.map(\.id)
        guard let position = order.firstIndex(of: jobID), position > 0 else { return false }
        order.remove(at: position)
        order.insert(jobID, at: 0)
        return applyQueuedOrder(order)
    }

    /// 拖拽落点：从上方拖下来放在目标后面，从下方拖上去放在目标前面。
    @discardableResult
    func moveQueuedJob(_ jobID: UUID, toward targetID: UUID) -> Bool {
        guard jobID != targetID else { return false }
        var order = queuedJobs.map(\.id)
        guard let source = order.firstIndex(of: jobID),
              let originalTarget = order.firstIndex(of: targetID) else { return false }
        let movingDown = source < originalTarget
        order.remove(at: source)
        guard let target = order.firstIndex(of: targetID) else { return false }
        order.insert(jobID, at: movingDown ? target + 1 : target)
        return applyQueuedOrder(order)
    }

    /// 只重排 jobs 数组里 queued 任务的槽位，其他状态的位置不动。
    private func applyQueuedOrder(_ order: [UUID]) -> Bool {
        let queued = queuedJobs
        guard order.count == queued.count,
              Set(order) == Set(queued.map(\.id)) else { return false }
        var byID = Dictionary(uniqueKeysWithValues: queued.map { ($0.id, $0) })
        var iterator = order.makeIterator()
        for index in jobs.indices where jobs[index].state == .queued {
            guard let id = iterator.next(), let job = byID.removeValue(forKey: id) else {
                return false
            }
            jobs[index] = job
        }
        save()
        return true
    }

    private func processNext() {
        guard queueRunning, runner == nil else { return }
        guard let job = jobs.first(where: { $0.state == .queued }) else {
            queueRunning = false
            currentJobID = nil
            stopSleepAssertion()
            showToast("队列已处理完")
            return
        }
        start(job.id)
    }

    func start(_ jobID: UUID, force: Bool = false) {
        guard runner == nil,
              let index = jobs.firstIndex(where: { $0.id == jobID }),
              jobs[index].state == .queued else { return }

        guard FileManager.default.fileExists(atPath: jobs[index].sourcePath) else {
            failJob(index, message: "源文件不存在或不可访问")
            advanceQueue()
            return
        }
        // 元数据探测是异步的；如果用户加完文件立刻开始，这里补一次同步探测，
        // 否则 4K 源的编码器选择和时长校验会拿到空值。
        if jobs[index].meta == nil {
            let ffprobe = PathRules.expand(settings.ffprobePath)
            if let meta = try? MetadataProbe.probe(path: jobs[index].sourcePath, ffprobe: ffprobe) {
                jobs[index].meta = meta
                save()
            } else {
                failJob(index, message: "无法读取视频信息（文件损坏或路径不可访问）")
                advanceQueue()
                return
            }
        }
        var job = jobs[index]
        let validation = CommandBuilder.validate(job.options, sourceMeta: job.meta)
        guard validation.isEmpty else {
            failJob(index, message: validation.joined(separator: "；"))
            advanceQueue()
            return
        }
        // 文件可能在“加入队列”之后才出现；autoRename 此时应重新取名，而不是跳过。
        if !force, !job.options.stream, PathRules.looksComplete(job.outputURL) {
            switch settings.collisionPolicy {
            case .autoRename:
                guard let output = resolvedOutputURL(for: job.sourceURL,
                                                     options: job.options,
                                                     presetName: job.presetName ?? "preset") else {
                    failJob(index, message: "输出文件重名过多，找不到可用文件名")
                    advanceQueue()
                    return
                }
                jobs[index].outputPath = output.path
                jobs[index].tempPath = PathRules.tempURL(for: output).path
                job = jobs[index]
            case .skip:
                jobs[index].state = .skipped
                jobs[index].errorMessage = "输出文件已存在"
                jobs[index].finishedAt = Date()
                save()
                advanceQueue()
                return
            case .overwrite:
                break
            }
        }
        let tempExists = FileManager.default.fileExists(atPath: job.tempPath)
        if tempExists, !force {
            jobs[index].state = .interrupted
            jobs[index].errorMessage = "存在未完成的临时文件；确认重转请在详情里点“重试”"
            jobs[index].finishedAt = Date()
            save()
            advanceQueue()
            return
        }
        if force, tempExists {
            try? FileManager.default.removeItem(atPath: job.tempPath)
        }

        let outputDir = job.outputURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        } catch {
            failJob(index, message: "无法创建输出目录：\(error.localizedDescription)")
            advanceQueue()
            return
        }

        if job.options.stream {
            // 清掉可能残留的完成/分片标记，避免索引页把刚开始的转换标成“已完成”。
            try? FileManager.default.removeItem(atPath: job.outputPath + ".done")
            try? FileManager.default.removeItem(atPath: job.outputPath + ".finalizing")
            try? FileManager.default.removeItem(atPath: job.outputPath + ".fragmented")
            if settings.streamAutoStart, !stream.running {
                startStream()
            }
        }

        jobs[index].state = .running
        jobs[index].startedAt = Date()
        jobs[index].finishedAt = nil
        jobs[index].errorMessage = nil
        jobs[index].warningMessage = nil
        jobs[index].progress = JobProgress()
        jobs[index].attempts += 1
        currentJobID = jobID
        stageText = "启动引擎…"
        save()

        let runner = JobRunner(job: job, settings: settings,
                               python: PathRules.expand(settings.pythonPath),
                               bridge: bridgeURL,
                               logURL: URL(fileURLWithPath: job.logPath),
                               jobJSONURL: store.jobJSONURL(jobID: jobID))
        runner.onStage = { [weak self] stage in
            self?.stageText = stage
        }
        runner.onWarning = { [weak self] message in
            guard let self, let index = self.jobs.firstIndex(where: { $0.id == jobID }) else { return }
            self.jobs[index].warningMessage = message
            self.save()
        }
        runner.onProgress = { [weak self] progress in
            guard let self, let index = self.jobs.firstIndex(where: { $0.id == jobID }) else { return }
            self.jobs[index].progress.framesDone = progress.framesDone
            self.jobs[index].progress.framesTotal = progress.framesTotal
            self.jobs[index].progress.fps = progress.fps
            self.jobs[index].progress.etaSeconds = progress.etaSeconds
            self.jobs[index].progress.elapsedSeconds = progress.elapsedSeconds
            if Date().timeIntervalSince(self.lastSizeCheck) > 1.0 {
                self.lastSizeCheck = Date()
                let path = self.jobs[index].options.stream
                    ? self.jobs[index].outputPath : self.jobs[index].tempPath
                if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                   let number = attrs[.size] as? NSNumber {
                    self.jobs[index].progress.outputBytes = number.int64Value
                }
            }
            // 定期落盘，App 意外退出后重启仍能看到大致进度。
            if Date().timeIntervalSince(self.lastProgressSave) > 5.0 {
                self.lastProgressSave = Date()
                self.save()
            }
        }
        runner.onOutcome = { [weak self] outcome in
            self?.finish(jobID: jobID, outcome: outcome)
        }
        do {
            try runner.start()
            self.runner = runner
            startAutoThrottleIfNeeded()
        } catch {
            failJob(index, message: "无法启动引擎：\(error.localizedDescription)")
            currentJobID = nil
            advanceQueue()
        }
    }

    private func failJob(_ index: Int, message: String) {
        jobs[index].state = .failed
        jobs[index].errorMessage = message
        jobs[index].finishedAt = Date()
        save()
    }

    private func finish(jobID: UUID, outcome: JobRunner.Outcome) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else {
            runner = nil
            currentJobID = nil
            return
        }
        jobs[index].finishedAt = Date()
        switch outcome {
        case .done(let output, let warning):
            jobs[index].state = .done
            jobs[index].outputPath = output
            // 启动阶段的警告（例如专家参数被忽略）要保留；完成阶段的
            // 重封装警告优先覆盖它。
            if let warning, !warning.isEmpty {
                jobs[index].warningMessage = warning
            }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: output),
               let number = attrs[.size] as? NSNumber {
                jobs[index].progress.outputBytes = number.int64Value
            }
            showToast("已完成：\(jobs[index].displayName)")
        case .cancelled:
            jobs[index].state = .canceled
        case .failed(let message):
            jobs[index].state = .failed
            jobs[index].errorMessage = message
        }
        stopAutoThrottle()
        runner = nil
        currentJobID = nil
        stageText = ""
        save()
        advanceQueue()
    }

    private func advanceQueue() {
        stopAutoThrottle()
        runner = nil
        currentJobID = nil
        stageText = ""
        if queueRunning {
            if jobs.contains(where: { $0.state == .failed }) && settings.failurePolicy == .stop {
                // only stop when the *latest* task failed; this is good enough for MVP
                if let lastFinished = jobs.filter({ $0.finishedAt != nil }).max(by: { ($0.finishedAt ?? .distantPast) < ($1.finishedAt ?? .distantPast) }),
                   lastFinished.state == .failed {
                    queueRunning = false
                    stopSleepAssertion()
                    save()
                    return
                }
            }
            processNext()
        } else {
            stopSleepAssertion()
        }
    }

    func pauseCurrent() {
        guard let id = currentJobID,
              let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        runner?.pause()
        jobs[index].state = .paused
        save()
    }

    func resumeCurrent() {
        guard let id = currentJobID,
              let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        runner?.resume()
        jobs[index].state = .running
        save()
    }

    func cancelCurrent() {
        runner?.cancel()
    }

    func retry(_ jobID: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }),
              !jobs[index].state.isActive else { return }
        let job = jobs[index]

        // 重跑不覆盖已有成片：正常任务按冲突策略重新取输出名；
        // 串流任务如果有 .done 标记也算已完成，需要换一个新名字。
        var output: URL?
        if job.options.stream {
            let completed = job.state == .done
                || FileManager.default.fileExists(atPath: job.outputPath + ".done")
            output = completed
                ? resolvedOutputURL(for: job.sourceURL, options: job.options,
                                    presetName: job.presetName ?? "preset")
                : job.outputURL
        } else {
            output = resolvedOutputURL(for: job.sourceURL, options: job.options,
                                       presetName: job.presetName ?? "preset")
        }
        guard let output else {
            showToast("输出文件已存在，当前冲突策略为“跳过”")
            return
        }
        if settings.collisionPolicy == .overwrite,
           FileManager.default.fileExists(atPath: output.path),
           !confirmOverwrite(1) {
            return
        }
        jobs[index].outputPath = output.path
        jobs[index].tempPath = (job.options.stream ? output : PathRules.tempURL(for: output)).path
        jobs[index].state = .queued
        jobs[index].progress = JobProgress()
        jobs[index].errorMessage = nil
        jobs[index].warningMessage = nil
        save()
        if !queueRunning {
            queueRunning = true
            startSleepAssertion()
        }
        if runner == nil {
            start(jobID, force: true)
        }
    }

    // MARK: - Presets

    func setDefaultPreset(_ id: String) {
        settings.defaultPresetID = id
        save()
    }

    /// 设置固定 GPU 预算；正在转换时立即下发到桥接进程，不用重跑任务。
    func setGPUShare(_ fraction: Double) {
        let value = min(max(fraction, 0.01), 1.0)
        let wasAuto = settings.gpuAutoEnabled
        settings.gpuAuto = false
        guard wasAuto || abs(settings.gpuShareFraction - value) > 0.001 else { return }
        stopAutoThrottle()
        settings.gpuShare = value
        save()
        runner?.setThrottle(value)
        autoThrottleShare = value
        if value >= 0.999 {
            showToast("GPU 已恢复全速")
        } else {
            showToast("GPU 预算设为 \(Int((value * 100).rounded()))%，转换会相应变慢")
        }
    }

    func setGPUAuto(_ enabled: Bool) {
        guard settings.gpuAutoEnabled != enabled else { return }
        settings.gpuAuto = enabled
        save()
        if enabled {
            autoThrottlePolicy.reset()
            autoThrottleShare = 1.0
            startAutoThrottleIfNeeded()
            // 串流任务不参与自动降速，保持启动时的全速。
            if autoThrottleTimer == nil { runner?.setThrottle(1.0) }
            showToast("已开启前台优先：使用其他应用时自动降速")
        } else {
            stopAutoThrottle()
            autoThrottleShare = settings.gpuShareFraction
            runner?.setThrottle(settings.gpuShareFraction)
            showToast("已切回固定 GPU 预算")
        }
    }

    // MARK: - 前台优先调度

    private func startAutoThrottleIfNeeded() {
        guard settings.gpuAutoEnabled, runner != nil, autoThrottleTimer == nil,
              let id = currentJobID,
              let job = jobs.first(where: { $0.id == id }),
              !job.options.stream else { return }
        autoThrottlePolicy.reset()
        autoThrottleShare = 1.0
        autoCPUSamples.removeAll()
        lastSystemCPUSample = nil
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.autoThrottleTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        autoThrottleTimer = timer
        autoThrottleTick()
    }

    private func stopAutoThrottle() {
        autoThrottleTimer?.invalidate()
        autoThrottleTimer = nil
        autoThrottleShare = 1.0
    }

    private func autoThrottleTick() {
        guard settings.gpuAutoEnabled, runner != nil,
              let id = currentJobID,
              let job = jobs.first(where: { $0.id == id }),
              !job.options.stream else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let isSelf = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        let idle = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState,
            eventType: CGEventType(rawValue: ~0) ?? .mouseMoved
        )
        let frontCPU = front.map { cpuFraction(of: $0.processIdentifier) } ?? 0
        let cores = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
        let bridgeCPU = runner?.processIdentifier.map { cpuFraction(of: $0) } ?? 0
        let selfCPU = cpuFraction(of: getpid())
        let systemCPU = systemCPUFraction()
        let otherCPU = max(0, systemCPU - (bridgeCPU + selfCPU) / cores)
        // Studio 在前台时直接全速；用户操作其他应用、前台进程明显在算东西，
        // 或后台还有别的进程持续吃 CPU（例如本地推理服务）时降速。
        let backgroundBusy = otherCPU > 0.12 && idle < 30.0
        let busy = !isSelf && (idle < 3.0 || frontCPU > 0.05 || backgroundBusy)
        let target = isSelf ? 1.0 : autoThrottlePolicy.update(foregroundBusy: busy)
        if isSelf {
            autoThrottlePolicy.reset()
        }
        if abs(target - autoThrottleShare) > 0.001 {
            autoThrottleShare = target
            runner?.setThrottle(target)
        }
        // 只保留最近采样过的 PID，避免长时间运行累积无用的进程记录。
        if autoCPUSamples.count > 16 {
            let cutoff = Date().addingTimeInterval(-10)
            autoCPUSamples = autoCPUSamples.filter { $0.value.at >= cutoff }
        }
    }

    /// 返回进程最近一个采样周期占单核的比例，用于判断它是否在忙。
    private func cpuFraction(of pid: pid_t) -> Double {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        guard result == 0 else { return 0 }
        let ticks = info.ri_user_time &+ info.ri_system_time
        let now = Date()
        let previous = autoCPUSamples[pid]
        autoCPUSamples[pid] = (ticks, now)
        guard let previous, ticks >= previous.ticks else { return 0 }
        let elapsed = now.timeIntervalSince(previous.at)
        guard elapsed > 0.2 else { return 0 }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let seconds = Double(ticks - previous.ticks)
            * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
        return seconds / elapsed
    }

    /// 整机 CPU 忙碌比例（0–1，按全部核心计）。
    private func systemCPUFraction() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let busy = UInt64(info.cpu_ticks.0)
            + UInt64(info.cpu_ticks.1)
            + UInt64(info.cpu_ticks.3)
        let total = busy + UInt64(info.cpu_ticks.2)
        defer { lastSystemCPUSample = (busy, total) }
        guard let previous = lastSystemCPUSample,
              total >= previous.total, busy >= previous.busy,
              total > previous.total else { return 0 }
        return Double(busy - previous.busy) / Double(total - previous.total)
    }

    func savePreset(named name: String, options: ConversionOptions) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        presets.append(Preset(id: UUID().uuidString, name: trimmed,
                              builtin: false, options: options))
        save()
        showToast("已保存预设：\(trimmed)")
    }

    func deletePreset(_ id: String) {
        guard let preset = presets.first(where: { $0.id == id }), !preset.builtin else { return }
        presets.removeAll { $0.id == id }
        if settings.defaultPresetID == id {
            settings.defaultPresetID = "standard"
        }
        save()
    }

    func applyPreset(_ preset: Preset, to jobID: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }),
              !jobs[index].state.isActive else { return }
        jobs[index].options = preset.options
        jobs[index].presetName = preset.name
        if jobs[index].state == .queued,
           let output = resolvedOutputURL(for: jobs[index].sourceURL,
                                          options: preset.options,
                                          presetName: preset.name) {
            jobs[index].outputPath = output.path
            jobs[index].tempPath = (preset.options.stream ? output : PathRules.tempURL(for: output)).path
        }
        save()
        showToast("已应用预设：\(preset.name)")
    }

    // MARK: - Stream

    func startStream() {
        stream.start(directory: settings.streamDir,
                     port: settings.streamPort,
                     bindLAN: settings.streamBindLAN,
                     adbPath: PathRules.expand(settings.adbPath))
    }

    func stopStream() {
        stream.stop(adbPath: PathRules.expand(settings.adbPath))
    }

    func refreshADB() {
        stream.refreshADB(adbPath: PathRules.expand(settings.adbPath))
    }

    // MARK: - Engine check

    func checkEngine() async {
        guard !isCheckingEngine else { return }
        isCheckingEngine = true
        let settings = self.settings
        let report = await Task.detached(priority: .userInitiated) {
            EngineCheck.run(settings: settings)
        }.value
        engineReport = report
        isCheckingEngine = false
    }

    // MARK: - Helpers

    func openOutput(_ job: Job) {
        let url = job.outputURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            presentAlert("输出文件不存在", informative: url.path)
        }
    }

    func revealOutput(_ job: Job) {
        let url = job.outputURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            presentAlert("输出文件不存在", informative: url.path)
        }
    }

    func revealSource(_ job: Job) {
        guard FileManager.default.fileExists(atPath: job.sourcePath) else {
            presentAlert("源文件不存在", informative: job.sourcePath)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([job.sourceURL])
    }

    func previewSource(_ job: Job) {
        guard FileManager.default.fileExists(atPath: job.sourcePath) else {
            presentAlert("源文件不存在", informative: job.sourcePath)
            return
        }
        QuickLookPreviewer.shared.preview(job.sourceURL)
    }

    func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        showToast("已复制")
    }

    func logTail(for job: Job, lines: Int = 400) -> String {
        guard let text = try? String(contentsOfFile: job.logPath, encoding: .utf8) else {
            return "（还没有日志）"
        }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .suffix(lines).joined(separator: "\n")
    }

    func fileSizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func startSleepAssertion() {
        guard settings.preventSleep, caffeinate == nil else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        process.arguments = ["-dimsu"]
        do { try process.run(); caffeinate = process } catch { }
    }

    private func stopSleepAssertion() {
        caffeinate?.terminate()
        caffeinate = nil
    }

    func shutdown() {
        stopAutoThrottle()
        runner?.hardStop()
        stopSleepAssertion()
        stream.stop(adbPath: PathRules.expand(settings.adbPath))
        save()
    }
}
