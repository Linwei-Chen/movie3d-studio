import Foundation

/// 批量清理队列的纯逻辑，放在 Core 里以便单测覆盖选中项、运行状态等边界。
public enum QueueCleanup {
    public struct Result: Equatable {
        public let jobs: [Job]
        public let removedQueued: Int
        public let removedInterrupted: Int
        public let selectedJobID: UUID?
        public let shouldStopQueue: Bool

        public var removedCount: Int { removedQueued + removedInterrupted }

        public init(jobs: [Job], removedQueued: Int, removedInterrupted: Int,
                    selectedJobID: UUID?, shouldStopQueue: Bool) {
            self.jobs = jobs
            self.removedQueued = removedQueued
            self.removedInterrupted = removedInterrupted
            self.selectedJobID = selectedJobID
            self.shouldStopQueue = shouldStopQueue
        }
    }

    /// 清空队列：默认连同上次退出留下的「已中断」任务一起清理，避免清空后
    /// 队列页仍残留无法开始的卡片。正在转换/暂停的任务、已完成/失败的历史记录
    /// 不受影响。
    public static func clear(
        jobs: [Job],
        selectedJobID: UUID?,
        currentJobID: UUID?,
        includeInterrupted: Bool = true
    ) -> Result {
        let removed = jobs.filter { job in
            job.state == .queued || (includeInterrupted && job.state == .interrupted)
        }
        let removedIDs = Set(removed.map(\.id))
        guard !removedIDs.isEmpty else {
            return Result(jobs: jobs, removedQueued: 0, removedInterrupted: 0,
                          selectedJobID: selectedJobID, shouldStopQueue: false)
        }

        let remaining = jobs.filter { !removedIDs.contains($0.id) }
        let selected: UUID?
        if let selectedJobID, removedIDs.contains(selectedJobID) {
            // 排队任务会被整批清掉，所以优先把选中项交给仍在进行中的当前任务；
            // 没有当前任务时，再退到队列页仍会显示的运行/暂停/中断卡片。
            selected = remaining.first(where: { $0.id == currentJobID })?.id
                ?? remaining.first(where: {
                    $0.state == .running || $0.state == .paused || $0.state == .interrupted
                })?.id
        } else {
            selected = selectedJobID
        }

        // currentJobID 正常指向 running/paused；若它恰好被清掉（状态文件异常），
        // 也要停止队列，避免界面显示“运行中”却没有实际任务。
        let currentStillExists = currentJobID.map { id in
            remaining.contains(where: { $0.id == id })
        } ?? false

        return Result(
            jobs: remaining,
            removedQueued: removed.filter { $0.state == .queued }.count,
            removedInterrupted: removed.filter { $0.state == .interrupted }.count,
            selectedJobID: selected,
            shouldStopQueue: !currentStillExists
        )
    }
}
