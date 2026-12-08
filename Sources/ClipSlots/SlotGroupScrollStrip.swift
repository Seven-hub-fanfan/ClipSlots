import AppKit
import SwiftUI

struct SlotGroupScrollStrip<Tabs: View>: View {
    let ids: [String]
    let currentID: String
    @ObservedObject var gate: SlotNavigationGate
    let canScroll: () -> Bool
    @ViewBuilder var tabs: (CGFloat) -> Tabs
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var edges = GroupStripEdges()

    private var selectedID: String { gate.requestedGroupID ?? currentID }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    tabs(max(34, geometry.size.width - Self.fadeClearance))
                        .fixedSize(horizontal: true, vertical: false)
                        .background(GroupStripScrollProbe(canScroll: canScroll, onEdges: { next in
                            if next != edges { edges = next }
                        }))
                }
                .overlay(alignment: .leading) {
                    if edges.leading { fade(from: .leading, to: .trailing) }
                }
                .overlay(alignment: .trailing) {
                    if edges.trailing { fade(from: .trailing, to: .leading) }
                }
                .onAppear {
                    DispatchQueue.main.async { reader.scrollTo(selectedID) }
                }
                .onChange(of: selectedID) { id in
                    withAnimation(reduceMotion ? nil : Anim.navigationReveal) { reader.scrollTo(id) }
                }
                .onChange(of: ids) { _ in reader.scrollTo(selectedID) }
                .onChange(of: geometry.size.width) { _ in reader.scrollTo(selectedID) }
            }
        }
        .frame(height: GroupTabMetrics.hitHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("space-group-strip")
    }

    private static var fadeWidth: CGFloat { 22 }
    private static var fadeClearance: CGFloat { fadeWidth + 4 }

    private func fade(from start: UnitPoint, to end: UnitPoint) -> some View {
        LinearGradient(colors: [WorkspaceStageMetrics.homeBackground, WorkspaceStageMetrics.homeBackground.opacity(0)],
                       startPoint: start, endPoint: end)
            .frame(width: Self.fadeWidth)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct GroupStripEdges: Equatable {
    var leading = false
    var trailing = false
}

/// The probe lives inside the native scroll document without becoming a hit target.
/// Offsets only invalidate SwiftUI when an edge changes; horizontal pans keep native inertia.
struct GroupStripScrollProbe: NSViewRepresentable {
    let canScroll: () -> Bool
    let onEdges: (GroupStripEdges) -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.canScroll = canScroll
        view.onEdges = onEdges
        view.attach()
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: NSView {
        var canScroll: () -> Bool = { false }
        var onEdges: (GroupStripEdges) -> Void = { _ in }
        private weak var scroll: NSScrollView?
        private var monitor: Any?
        private var boundsObserver: NSObjectProtocol?
        private var edgeUpdatePending = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { detach() }
            else { DispatchQueue.main.async { [weak self] in self?.attach() } }
        }
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            refreshEdges()
        }

        func attach() {
            guard window != nil, let enclosingScrollView else { return }
            if scroll !== enclosingScrollView {
                detach()
                scroll = enclosingScrollView
                let clip = enclosingScrollView.contentView
                clip.postsBoundsChangedNotifications = true
                boundsObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                    object: clip, queue: .main) { [weak self] _ in self?.refreshEdges() }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    self?.handle(event) == true ? nil : event
                }
            }
            refreshEdges()
        }

        private func refreshEdges() {
            guard scroll != nil, !edgeUpdatePending else { return }
            edgeUpdatePending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.edgeUpdatePending = false
                self.onEdges(self.hiddenEdges)
            }
        }

        var hiddenEdges: GroupStripEdges {
            guard let clip = scroll?.contentView, let document = scroll?.documentView else { return .init() }
            let visible = clip.bounds
            let content = document.convert(document.bounds, to: clip)
            return .init(leading: visible.minX > content.minX + 1, trailing: visible.maxX < content.maxX - 1)
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.isKeyWindow, window.attachedSheet == nil
            else { return false }
            return route(event, at: event.locationInWindow)
        }

        func route(_ event: NSEvent, at pointInWindow: CGPoint) -> Bool {
            guard canScroll(), let scroll, let document = scroll.documentView else { return false }
            let clip = scroll.contentView
            let vertical = event.scrollingDeltaY
            guard abs(vertical) > abs(event.scrollingDeltaX),
                  clip.visibleRect.contains(clip.convert(pointInWindow, from: nil)),
                  event.modifierFlags.isDisjoint(with: [.shift, .command, .option, .control]) else { return false }

            // Turn vertical wheel travel into horizontal viewport travel. Native
            // horizontal input still goes to AppKit, including its momentum.
            let content = document.convert(document.bounds, to: clip)
            let viewport = clip.bounds
            let end = content.maxX - viewport.width
            guard end > content.minX + 1 else { return false }
            let distance = event.hasPreciseScrollingDeltas ? vertical : vertical * 42
            let x = min(end, max(content.minX, viewport.minX - distance))
            if x != viewport.minX {
                clip.scroll(to: CGPoint(x: x, y: viewport.minY))
                scroll.reflectScrolledClipView(clip)
            }
            return true
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
            monitor = nil
            boundsObserver = nil
            scroll = nil
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        }
    }
}
