import AppKit

enum QueueDrag {
    static let type = NSPasteboard.PasteboardType("com.movie3d.queue-job")

    static func jobID(from info: NSDraggingInfo) -> UUID? {
        info.draggingPasteboard.string(forType: type).flatMap(UUID.init)
    }
}

/// 卡片左侧的小拖动手柄。只负责发起拖拽，落点由 JobCardView 处理。
final class QueueDragHandle: NSView, NSDraggingSource {
    let jobID: UUID
    weak var cardView: NSView?
    private var downPoint: NSPoint?

    init(jobID: UUID) {
        self.jobID = jobID
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.tertiaryLabelColor.setFill()
        let dot: CGFloat = 2
        let gap: CGFloat = 4
        let startX = (bounds.width - (dot * 2 + gap)) / 2
        let startY = (bounds.height - (dot * 3 + gap * 2)) / 2
        for row in 0..<3 {
            for column in 0..<2 {
                let rect = NSRect(x: startX + CGFloat(column) * (dot + gap),
                                  y: startY + CGFloat(row) * (dot + gap),
                                  width: dot, height: dot)
                NSBezierPath(ovalIn: rect).fill()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        downPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard abs(point.x - start.x) + abs(point.y - start.y) > 3 else { return }
        downPoint = nil

        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(jobID.uuidString, forType: QueueDrag.type)
        let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        let frame: NSRect
        let contents: NSImage?
        if let card = cardView {
            frame = convert(card.bounds, from: card)
            contents = Self.snapshot(of: card)
        } else {
            frame = bounds
            contents = Self.snapshot(of: self)
        }
        draggingItem.setDraggingFrame(frame, contents: contents)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .move
    }

    private static func snapshot(of view: NSView) -> NSImage? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }
}
