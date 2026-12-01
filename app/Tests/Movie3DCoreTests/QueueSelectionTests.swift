import Foundation
import Testing
@testable import Movie3DCore

@Suite("QueueSelection")
struct QueueSelectionTests {
    private let a = UUID()
    private let b = UUID()
    private let c = UUID()
    private let d = UUID()
    private let outside = UUID()

    private var visible: [UUID] { [a, b, c, d] }

    private func apply(_ selection: Set<UUID>, anchor: UUID?, primary: UUID?,
                       clicked: UUID, command: Bool = false, shift: Bool = false)
        -> QueueSelection.Result {
        QueueSelection.apply(
            selection: selection, anchor: anchor, primary: primary,
            clicked: clicked, visibleIDs: visible, command: command, shift: shift)
    }

    @Test("普通点击替换成单选并把点击项设为主选中")
    func plainClickReplacesSelection() {
        let result = apply([a, b], anchor: a, primary: b, clicked: c)
        #expect(result.selection == [c])
        #expect(result.anchor == c)
        #expect(result.primary == c)
    }

    @Test("⌘ 点击追加选中，再点一次取消")
    func commandClickToggles() {
        let added = apply([a], anchor: a, primary: a, clicked: c, command: true)
        #expect(added.selection == [a, c])
        #expect(added.primary == c)

        let removed = apply([a, c], anchor: c, primary: c, clicked: c, command: true)
        #expect(removed.selection == [a])
        // 主选中项被取消后，退回到仍选中的第一项。
        #expect(removed.primary == a)
    }

    @Test("⇧ 点击从锚点连选，方向反过来也一样")
    func shiftClickSelectsRange() {
        let forward = apply([b], anchor: b, primary: b, clicked: d, shift: true)
        #expect(forward.selection == [b, c, d])
        #expect(forward.anchor == b)
        #expect(forward.primary == d)

        let backward = apply([c], anchor: c, primary: c, clicked: a, shift: true)
        #expect(backward.selection == [a, b, c])
        #expect(backward.anchor == c)
        #expect(backward.primary == a)
    }

    @Test("没有锚点时用主选中项作为连选起点")
    func shiftUsesPrimaryWhenAnchorMissing() {
        let result = apply([c], anchor: nil, primary: c, clicked: a, shift: true)
        #expect(result.selection == [a, b, c])
        #expect(result.anchor == c)
        #expect(result.primary == a)
    }

    @Test("点击不在当前列表里的任务时保持原状")
    func clickingInvisibleKeepsSelection() {
        let result = apply([a], anchor: a, primary: a, clicked: outside, command: true)
        #expect(result.selection == [a])
        #expect(result.anchor == a)
        #expect(result.primary == a)
    }

    @Test("⌘ 取消唯一选中项后选中集合为空，主选中项也为空")
    func commandDeselectLastClearsPrimary() {
        let result = apply([a], anchor: a, primary: a, clicked: a, command: true)
        #expect(result.selection.isEmpty)
        #expect(result.primary == nil)
    }
}
