import Foundation
import Testing
@testable import Movie3DCore

@Suite("QueueCleanup")
struct QueueCleanupTests {
    private func makeJob(_ name: String, state: JobState) -> Job {
        var job = Job(
            sourcePath: "/tmp/\(name).mp4",
            outputPath: "/tmp/\(name)_3D_SBS.mp4",
            tempPath: "/tmp/\(name)_3D_SBS.part.mp4",
            options: ConversionOptions(),
            presetName: "测试",
            logPath: "/tmp/\(name).log"
        )
        job.state = state
        return job
    }

    @Test("默认只移除排队任务，保留运行、暂停和已中断")
    func removesOnlyQueuedWhenInterruptedExcluded() {
        let queued = makeJob("queued", state: .queued)
        let running = makeJob("running", state: .running)
        let paused = makeJob("paused", state: .paused)
        let interrupted = makeJob("interrupted", state: .interrupted)
        let done = makeJob("done", state: .done)

        let result = QueueCleanup.clear(
            jobs: [queued, running, paused, interrupted, done],
            selectedJobID: nil,
            currentJobID: running.id,
            includeInterrupted: false
        )

        #expect(result.removedQueued == 1)
        #expect(result.removedInterrupted == 0)
        #expect(result.jobs.map(\.id) == [running.id, paused.id, interrupted.id, done.id])
        #expect(!result.shouldStopQueue)
    }

    @Test("清空队列会连同已中断任务一起移除")
    func removesInterruptedToo() {
        let queued = makeJob("queued", state: .queued)
        let interrupted = makeJob("interrupted", state: .interrupted)
        let paused = makeJob("paused", state: .paused)

        let result = QueueCleanup.clear(
            jobs: [queued, interrupted, paused],
            selectedJobID: nil,
            currentJobID: paused.id,
            includeInterrupted: true
        )

        #expect(result.removedQueued == 1)
        #expect(result.removedInterrupted == 1)
        #expect(result.removedCount == 2)
        #expect(result.jobs.map(\.id) == [paused.id])
    }

    @Test("选中的排队任务被移除后回退到当前运行任务")
    func selectionFallsBackToCurrentJob() {
        let selected = makeJob("selected", state: .queued)
        let next = makeJob("next", state: .queued)
        let running = makeJob("running", state: .running)

        let result = QueueCleanup.clear(
            jobs: [running, selected, next],
            selectedJobID: selected.id,
            currentJobID: running.id
        )

        // 所有排队任务都会被移除，因此选中项交给仍在队列页显示的当前任务。
        #expect(result.selectedJobID == running.id)
        #expect(result.jobs.map(\.id) == [running.id])
    }

    @Test("没有当前任务时回退到已中断卡片")
    func selectionFallsBackToInterrupted() {
        let selected = makeJob("selected", state: .queued)
        let interrupted = makeJob("interrupted", state: .interrupted)

        let result = QueueCleanup.clear(
            jobs: [selected, interrupted],
            selectedJobID: selected.id,
            currentJobID: nil,
            includeInterrupted: false
        )

        #expect(result.selectedJobID == interrupted.id)
        #expect(result.jobs.map(\.id) == [interrupted.id])
    }

    @Test("没有剩余排队任务时清空选中状态")
    func selectionClearsWhenNoQueuedRemain() {
        let selected = makeJob("selected", state: .queued)
        let done = makeJob("done", state: .done)

        let result = QueueCleanup.clear(
            jobs: [selected, done],
            selectedJobID: selected.id,
            currentJobID: nil
        )

        #expect(result.selectedJobID == nil)
        #expect(result.jobs.map(\.id) == [done.id])
    }

    @Test("选中正在运行的任务时保持选中")
    func selectionKeepsActiveJob() {
        let running = makeJob("running", state: .running)
        let queued = makeJob("queued", state: .queued)

        let result = QueueCleanup.clear(
            jobs: [running, queued],
            selectedJobID: running.id,
            currentJobID: running.id
        )

        #expect(result.selectedJobID == running.id)
        #expect(result.jobs.map(\.id) == [running.id])
    }

    @Test("没有当前任务时要求停止队列")
    func stopsQueueWithoutCurrentJob() {
        let queued = makeJob("queued", state: .queued)

        let result = QueueCleanup.clear(
            jobs: [queued],
            selectedJobID: queued.id,
            currentJobID: nil
        )

        #expect(result.shouldStopQueue)
        #expect(result.jobs.isEmpty)
    }

    @Test("当前任务仍在时保持队列运行")
    func keepsQueueRunningWithCurrentJob() {
        let queued = makeJob("queued", state: .queued)
        let running = makeJob("running", state: .running)

        let result = QueueCleanup.clear(
            jobs: [queued, running],
            selectedJobID: nil,
            currentJobID: running.id
        )

        #expect(!result.shouldStopQueue)
    }

    @Test("没有可清理任务时原样返回")
    func noOpWithoutClearableJobs() {
        let running = makeJob("running", state: .running)
        let done = makeJob("done", state: .done)

        let result = QueueCleanup.clear(
            jobs: [running, done],
            selectedJobID: done.id,
            currentJobID: running.id
        )

        #expect(result.removedCount == 0)
        #expect(result.jobs.map(\.id) == [running.id, done.id])
        #expect(result.selectedJobID == done.id)
        #expect(!result.shouldStopQueue)
    }
}
