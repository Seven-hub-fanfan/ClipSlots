import AppKit
import SwiftUI

/// A local overlay shared by slot and asset browsers; it doesn't change the system preference.
struct ScrollTrackAutoFade: NSViewRepresentable {
    struct ClippedEdges: Equatable {
        var top = false
        var bottom = false
    }
    var initiallyHidden = false
    var onClippingChange: ((ClippedEdges) -> Void)?
    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.initiallyHidden = initiallyHidden
        anchor.onClippingChange = onClippingChange
        return anchor
    }
    func updateNSView(_ view: Anchor, context: Context) {
        view.onClippingChange = onClippingChange
        view.attach()
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    // Only the sidebar opts into a glyph without a background slot. AppKit
    // still drives scroll position, dragging, contrast and thumb geometry.
    final class ThumbOnlyScroller: NSScroller {
        override class var isCompatibleWithOverlayScrollers: Bool { true }
        override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
    }

    final class Anchor: NSView {
        private static let usesScrollLayer: Bool = {
            #if DEBUG
            return ProcessInfo.processInfo.environment["CLIPSLOTS_PROBE_LEGACY_SCROLL_LAYER"] != "1"
            #else
            return true
            #endif
        }()
        private static let usesClipLayer: Bool = {
            #if DEBUG
            return ProcessInfo.processInfo.environment["CLIPSLOTS_PROBE_LEGACY_CLIP_LAYER"] != "1"
            #else
            return true
            #endif
        }()
        private static let usesDocumentLayer: Bool = {
            #if DEBUG
            return ProcessInfo.processInfo.environment["CLIPSLOTS_PROBE_LEGACY_DOCUMENT_LAYER"] != "1"
            #else
            return true
            #endif
        }()
        private weak var scroll: NSScrollView?
        private var observer: NSObjectProtocol?
        private var layoutObservers: [NSObjectProtocol] = []
        private(set) var clippedEdges: ClippedEdges?
        private var fade: DispatchWorkItem?
        private var lastOrigin: CGPoint?
        private var lastScrollTime: TimeInterval = 0
        var initiallyHidden = false
        var onClippingChange: ((ClippedEdges) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }
        func attach() {
            guard let target = enclosingScrollView else { return }
            if scroll === target {
                if onClippingChange != nil { configureSidebarThumb(target) }
                return
            }
            detach()
            scroll = target
            if Self.usesScrollLayer, !target.wantsLayer { target.wantsLayer = true }
            if Self.usesClipLayer, !target.contentView.wantsLayer { target.contentView.wantsLayer = true }
            if Self.usesDocumentLayer, let document = target.documentView, !document.wantsLayer {
                document.wantsLayer = true
            }
            target.scrollerStyle = .overlay
            target.autohidesScrollers = true
            if onClippingChange != nil { configureSidebarThumb(target) }
            if initiallyHidden {
                lastScrollTime = 0
                target.verticalScroller?.alphaValue = 0
            }
            target.contentView.postsBoundsChangedNotifications = true
            lastOrigin = target.contentView.bounds.origin
            observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                object: target.contentView, queue: .main) { [weak self] _ in
                    self?.scrolled()
                    self?.readClippedEdges()
                }
            if onClippingChange != nil {
                for view in [target.contentView, target.documentView].compactMap({ $0 }) {
                    view.postsFrameChangedNotifications = true
                    layoutObservers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                        object: view, queue: .main) { [weak self] _ in self?.readClippedEdges() })
                }
                readClippedEdges()
            }
        }
        private func configureSidebarThumb(_ target: NSScrollView) {
            if let scroller = target.verticalScroller, !(scroller is ThumbOnlyScroller) {
                let thumb = ThumbOnlyScroller(frame: scroller.frame)
                thumb.controlSize = scroller.controlSize
                thumb.knobStyle = scroller.knobStyle
                thumb.alphaValue = initiallyHidden ? 0 : scroller.alphaValue
                target.verticalScroller = thumb
            }
            if target.scrollerStyle != .overlay { target.scrollerStyle = .overlay }
            if let scroller = target.verticalScroller, scroller.scrollerStyle != .overlay {
                scroller.scrollerStyle = .overlay
            }
        }
        private func readClippedEdges() {
            guard onClippingChange != nil, let scroll, let document = scroll.documentView else { return }
            let visible = scroll.documentVisibleRect
            let minClipped = visible.minY > document.bounds.minY + 1
            let maxClipped = visible.maxY < document.bounds.maxY - 1
            let edges = document.isFlipped ? ClippedEdges(top: minClipped, bottom: maxClipped)
                : ClippedEdges(top: maxClipped, bottom: minClipped)
            guard edges != clippedEdges else { return }
            let wasOverflowing = clippedEdges.map { $0.top || $0.bottom } ?? false
            clippedEdges = edges
            DispatchQueue.main.async { [weak self] in
                guard let self, self.clippedEdges == edges else { return }
                if self.initiallyHidden, !wasOverflowing, self.lastScrollTime == 0 {
                    self.scroll?.verticalScroller?.alphaValue = 0
                }
                self.onClippingChange?(edges)
            }
        }
        private func scrolled() {
            guard let scroll, scroll.contentView.bounds.origin != lastOrigin else { return }
            lastOrigin = scroll.contentView.bounds.origin
            if onClippingChange != nil, !(clippedEdges.map { $0.top || $0.bottom } ?? false) { return }
            lastScrollTime = ProcessInfo.processInfo.systemUptime
            if scroll.verticalScroller?.alphaValue != 1 {
                scroll.verticalScroller?.layer?.removeAllAnimations()
                scroll.verticalScroller?.alphaValue = 1
            }
            scheduleFade(after: 0.8)
        }
        private func scheduleFade(after seconds: Double) {
            guard fade == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                self?.fade = nil
                self?.finishFade()
            }
            fade = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
        private func finishFade() {
            let remaining = 0.8 - (ProcessInfo.processInfo.systemUptime - lastScrollTime)
            if remaining > 0 { scheduleFade(after: remaining); return }
            guard let scroller = scroll?.verticalScroller else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.28
                scroller.animator().alphaValue = 0
            }
        }
        func detach() {
            fade?.cancel(); fade = nil
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            layoutObservers.forEach { NotificationCenter.default.removeObserver($0) }
            layoutObservers.removeAll()
            clippedEdges = nil
            scroll?.verticalScroller?.alphaValue = 1
            scroll = nil
        }
        deinit {
            fade?.cancel()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            layoutObservers.forEach { NotificationCenter.default.removeObserver($0) }
        }
    }
}
