import Testing
@testable import Movie3DCore

@Suite("AutoThrottlePolicy")
struct AutoThrottlePolicyTests {
    @Test("前台连续两次忙才降到 25%")
    func busyLowersAfterTwoSamples() {
        var policy = AutoThrottlePolicy()
        #expect(policy.update(foregroundBusy: true) == 1.0)
        #expect(policy.update(foregroundBusy: true) == 0.25)
    }

    @Test("全程空闲不会自己降速")
    func idleFromFullSpeedStaysFull() {
        var policy = AutoThrottlePolicy()
        for _ in 0..<10 {
            #expect(policy.update(foregroundBusy: false) == 1.0)
        }
    }

    @Test("前台空闲后逐步恢复到 100%")
    func idleRampsBackUp() {
        var policy = AutoThrottlePolicy()
        _ = policy.update(foregroundBusy: true)
        _ = policy.update(foregroundBusy: true)
        #expect(policy.update(foregroundBusy: false) == 0.25)
        #expect(policy.update(foregroundBusy: false) == 0.25)
        #expect(policy.update(foregroundBusy: false) == 0.5)
        #expect(policy.update(foregroundBusy: false) == 0.5)
        #expect(policy.update(foregroundBusy: false) == 0.75)
        #expect(policy.update(foregroundBusy: false) == 0.75)
        #expect(policy.update(foregroundBusy: false) == 1.0)
    }

    @Test("恢复过程中再次变忙会回到 25%")
    func busyDuringRampResets() {
        var policy = AutoThrottlePolicy()
        _ = policy.update(foregroundBusy: true)
        _ = policy.update(foregroundBusy: true)
        for _ in 0..<3 {
            _ = policy.update(foregroundBusy: false)
        }
        #expect(policy.target == 0.5)
        #expect(policy.update(foregroundBusy: true) == 0.5)
        #expect(policy.update(foregroundBusy: true) == 0.25)
    }

    @Test("reset 后重新从全速开始")
    func resetRestoresFullSpeed() {
        var policy = AutoThrottlePolicy()
        _ = policy.update(foregroundBusy: true)
        _ = policy.update(foregroundBusy: true)
        policy.reset()
        #expect(policy.target == 1.0)
    }
}
