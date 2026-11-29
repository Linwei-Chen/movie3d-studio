import Foundation

/// 前台优先模式的简单状态机。
///
/// 用户正在操作其他应用、连续两个采样都忙时降到 25%，避免转片抢 GPU/CPU；
/// 前台空闲后按 50% → 75% → 100% 逐步恢复。全程空闲时保持 100%，不会自己降速。
public struct AutoThrottlePolicy: Sendable {
    public private(set) var target: Double = 1.0
    private var busySamples = 0
    private var idleSamples = 0

    public init() {}

    public mutating func reset() {
        target = 1.0
        busySamples = 0
        idleSamples = 0
    }

    public mutating func update(foregroundBusy: Bool) -> Double {
        if foregroundBusy {
            busySamples += 1
            idleSamples = 0
            // 连续两次忙才降速，避免一次瞬时波动就砍半。
            if busySamples >= 2 {
                target = 0.25
            }
        } else {
            idleSamples += 1
            busySamples = 0
            // 已经从低档位降下来才需要恢复；全程空闲时保持 100%。
            guard target < 1.0, idleSamples >= 3 else { return target }
            // 3 秒后回到 50%，之后每 2 秒升一档。
            switch idleSamples {
            case 3: target = max(target, 0.5)
            case 5: target = max(target, 0.75)
            case 7...: target = 1.0
            default: break
            }
        }
        return target
    }
}
