import SwiftUI
import AppKit
import ClipSlotsKit

/// Pointer motion only publishes when the target changes. No disk reads and no
/// canvas node scans take place here.
@MainActor final class CanvasLibraryArchiveSession: ObservableObject {
    struct Target: Equatable {
        let pageID: String
        var groupID: String?
        var slot: Int?
    }
    struct Region: Equatable {
        let target: Target
        let frame: CGRect
    }
    @Published private(set) var target: Target?
    @Published private(set) var expandedPageID: String?
    var regions: [String: Region] = [:]
    var fallbackPageID: String?
    var viewport = CGRect.zero
    var autoscrollPoint: CGPoint? { active ? point : nil }
    private var dwell: Task<Void, Never>?
    private var point = CGPoint.zero
    private var active = false
    private struct NativeRegion {
        weak var view: NSView?
        let target: Target
        let coordinateView: () -> NSView?
    }
    private var nativeRegions: [String: NativeRegion] = [:]
    func registerNative(_ key: String, view: NSView, target: Target, coordinateView: @escaping () -> NSView?) {
        nativeRegions[key] = .init(view: view, target: target, coordinateView: coordinateView)
    }
    func unregisterNative(_ key: String, view: NSView) {
        if nativeRegions[key]?.view === view { nativeRegions.removeValue(forKey: key) }
    }
    /// Mounted AppKit bounds stay accurate across scroll, window moves and view updates.
    func nativeTarget(at point: CGPoint, group: String, excluding: String) -> (key: String, target: Target)? {
        for (key, region) in nativeRegions where key != excluding && region.target.groupID == group {
            guard let view = region.view, view.window != nil, !view.isHiddenOrHasHiddenAncestor,
                  (view as? CanvasLibraryNativeSurface)?.librarySurfaceIdentifier == "library-asset-\(key)",
                  let coordinateView = region.coordinateView(),
                  coordinateView.convert(view.bounds.intersection(view.visibleRect), from: view).contains(point) else { continue }
            return (key, region.target)
        }
        return nil
    }
    func update(_ point: CGPoint) {
        self.point = point
        active = true
        let next = regions.values.filter {
            $0.frame.contains(point)
        }
            .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }?.target
            ?? target.map { Target(pageID: $0.pageID, groupID: $0.groupID) }
            ?? fallbackPageID.map { Target(pageID: $0) }
        guard next != target else { return }
        let previousPage = target?.pageID
        target = next
        if next?.pageID != previousPage {
            dwell?.cancel()
            let page = next?.pageID
            dwell = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(280))
                guard !Task.isCancelled, let self, self.active, self.target?.pageID == page else { return }
                self.expandedPageID = page
            }
        }
    }
    func updateRegions(_ regions: [String: Region]) {
        self.regions = regions
        if active { update(point) }
    }
    func end() {
        active = false; dwell?.cancel(); dwell = nil
        target = nil; expandedPageID = nil
    }
}

struct CanvasLibraryViewportPreference: PreferenceKey {
    static var defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

/// Uses the existing scroll view and scrolls only during a library drag. The
/// timer never publishes SwiftUI state or decodes content.
struct LibraryDragAutoscroll: NSViewRepresentable {
    let session: CanvasLibraryArchiveSession
    final class Host: NSView {
        var session: CanvasLibraryArchiveSession?
        var timer: Timer?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        @objc func tick() {
            guard let session, let point = session.autoscrollPoint,
                  session.viewport.contains(point), let scroll = enclosingScrollView,
                  let document = scroll.documentView else { return }
            let direction: CGFloat
            if point.y < session.viewport.minY + 26 { direction = -1 }
            else if point.y > session.viewport.maxY - 26 { direction = 1 }
            else { return }
            let clip = scroll.contentView
            let sign: CGFloat = document.isFlipped ? 1 : -1
            let maximum = max(document.bounds.height - clip.bounds.height, 0)
            let next = min(max(clip.bounds.origin.y + direction * sign * 12, 0), maximum)
            guard next != clip.bounds.origin.y else { return }
            clip.scroll(to: CGPoint(x: clip.bounds.origin.x, y: next))
            scroll.reflectScrolledClipView(clip)
        }
    }
    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.session = session
        let timer = Timer(timeInterval: 1 / 30, target: host, selector: #selector(Host.tick), userInfo: nil, repeats: true)
        host.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        return host
    }
    func updateNSView(_ host: Host, context: Context) { host.session = session }
    static func dismantleNSView(_ host: Host, coordinator: ()) {
        host.timer?.invalidate(); host.timer = nil; host.session = nil
    }
}

struct CanvasLibraryArchiveRegions: PreferenceKey {
    static var defaultValue: [String: CanvasLibraryArchiveSession.Region] = [:]
    static func reduce(value: inout [String: CanvasLibraryArchiveSession.Region],
                       nextValue: () -> [String: CanvasLibraryArchiveSession.Region]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    func libraryArchiveRegion(_ id: String, page: String, group: String? = nil, slot: Int? = nil) -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: CanvasLibraryArchiveRegions.self,
                value: [id: .init(target: .init(pageID: page, groupID: group, slot: slot),
                    frame: geometry.frame(in: .named(CanvasWorkspaceView.spaceName)))])
        })
    }
}
