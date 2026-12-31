import AppKit
import SwiftUI

/// AppKit owns the drag session, including cancellation outside any SwiftUI drop destination.
struct ToolboxTileDragSurface: NSViewRepresentable {
    let id: String
    let symbol: String
    let onStart: () -> Bool
    let onEnd: () -> Void

    func makeNSView(context: Context) -> DragView { DragView() }

    func updateNSView(_ view: DragView, context: Context) {
        view.toolID = id
        view.symbol = symbol
        view.onStart = onStart
        view.onEnd = onEnd
    }

    final class DragView: NSView, NSDraggingSource {
        var toolID = ""
        var symbol = ""
        var onStart: () -> Bool = { false }
        var onEnd: () -> Void = {}
        private var startingPoint: NSPoint?
        private var finish: (() -> Void)?

        override func mouseDown(with event: NSEvent) {
            startingPoint = convert(event.locationInWindow, from: nil)
        }

        override func mouseUp(with event: NSEvent) {
            startingPoint = nil
        }

        override func mouseDragged(with event: NSEvent) {
            guard let startingPoint, finish == nil else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard hypot(point.x - startingPoint.x, point.y - startingPoint.y) >= 4,
                  onStart() else { return }
            self.startingPoint = nil
            finish = onEnd

            let item = NSPasteboardItem()
            item.setString(toolID, forType: .string)
            let draggingItem = NSDraggingItem(pasteboardWriter: item)
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                ?? NSImage(size: NSSize(width: 32, height: 32))
            let frame = NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32)
            draggingItem.setDraggingFrame(frame, contents: image)
            let session = beginDraggingSession(with: [draggingItem], event: event, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = true
        }

        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? [.copy, .move] : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                             operation: NSDragOperation) {
            let completion = finish
            finish = nil
            startingPoint = nil
            completion?()
        }
    }
}
