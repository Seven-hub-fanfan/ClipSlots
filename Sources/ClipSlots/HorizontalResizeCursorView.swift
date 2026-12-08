import AppKit

/// Own the cursor on the same native surface that receives resize events.
class HorizontalResizeCursorView: NSView {
    private var resizeTrackingArea: NSTrackingArea?
    private(set) var resizeCursorIsDragging = false
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let resizeTrackingArea { removeTrackingArea(resizeTrackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                 options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .cursorUpdate],
                                 owner: self, userInfo: nil)
        resizeTrackingArea = area
        addTrackingArea(area)
        window?.invalidateCursorRects(for: self)
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
    override func mouseExited(with event: NSEvent) {
        if !resizeCursorIsDragging { NSCursor.arrow.set() }
    }

    func beginResizeCursor() {
        resizeCursorIsDragging = true
        NSCursor.resizeLeftRight.set()
    }

    func endResizeCursor(with event: NSEvent) {
        resizeCursorIsDragging = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        (inside ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
        window?.invalidateCursorRects(for: self)
    }
}
