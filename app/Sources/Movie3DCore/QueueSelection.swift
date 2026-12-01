import Foundation

/// 队列多选的纯逻辑：普通点击单选、⌘ 点击加减选、⇧ 点击按当前顺序连选。
/// 放在 Core 里是为了让选中集合、锚点、主选中项的边界能被单测覆盖。
public enum QueueSelection {
    public struct Result: Equatable {
        public let selection: Set<UUID>
        public let anchor: UUID?
        public let primary: UUID?

        public init(selection: Set<UUID>, anchor: UUID?, primary: UUID?) {
            self.selection = selection
            self.anchor = anchor
            self.primary = primary
        }
    }

    /// - Parameters:
    ///   - selection: 当前选中集合
    ///   - anchor: ⇧ 连选的起点
    ///   - primary: 当前主选中项（供空格预览等使用）
    ///   - clicked: 这次点击的任务
    ///   - visibleIDs: 队列页当前从上到下的任务顺序
    public static func apply(selection: Set<UUID>,
                             anchor: UUID?,
                             primary: UUID?,
                             clicked: UUID,
                             visibleIDs: [UUID],
                             command: Bool,
                             shift: Bool) -> Result {
        guard visibleIDs.contains(clicked) else {
            return Result(selection: selection, anchor: anchor, primary: primary)
        }

        var selection = selection
        var anchor = anchor
        if shift, let start = anchor ?? primary,
           let startIndex = visibleIDs.firstIndex(of: start),
           let clickedIndex = visibleIDs.firstIndex(of: clicked) {
            let range = startIndex <= clickedIndex ? startIndex...clickedIndex : clickedIndex...startIndex
            selection = Set(visibleIDs[range])
            anchor = start
        } else if command {
            if selection.contains(clicked) {
                selection.remove(clicked)
            } else {
                selection.insert(clicked)
            }
            anchor = clicked
        } else {
            selection = [clicked]
            anchor = clicked
        }

        let resolvedPrimary: UUID?
        if selection.contains(clicked) {
            resolvedPrimary = clicked
        } else if let primary, selection.contains(primary) {
            resolvedPrimary = primary
        } else {
            resolvedPrimary = visibleIDs.first { selection.contains($0) }
        }
        return Result(selection: selection, anchor: anchor, primary: resolvedPrimary)
    }
}
