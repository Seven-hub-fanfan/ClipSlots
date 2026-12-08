import SwiftUI
import ClipSlotsKit

struct CanvasTimelineVideoSource {
    let node: CanvasNode
    let media: SlotContent.SlotAttachment

    func readableURL() async throws -> URL {
        guard let url = media.canvasLocalURL?.resolvingSymlinksInPath() else { throw CanvasToolError.missingMedia }
        let facts = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard facts.isRegularFile == true, let size = facts.fileSize,
              size > 0, size <= 512 * 1024 * 1024 else { throw CanvasToolError.missingMedia }
        let playback = CanvasVideoAsset.shared.url(for: url, fileName: media.name)
        guard try await CanvasToolMedia.inspect(playback).video else { throw CanvasToolError.missingMedia }
        return url
    }
}

@MainActor final class CanvasTimelineVideoPicker: ObservableObject {
    let session: CanvasToolSession
    @Published private(set) var urls: [String: URL] = [:]
    @Published private(set) var picked: Set<String> = []
    var scan: Task<Void, Never>?
    var press: (point: CGPoint, source: CanvasTimelineVideoSource?)?

    init(session: CanvasToolSession) { self.session = session }

    func confirmEligibility(_ url: URL, id: String) { urls[id] = url }
    func markPicked(_ id: String) -> Bool { urls[id] != nil && picked.insert(id).inserted }
    func unmark(_ id: String) { picked.remove(id) }
    deinit { scan?.cancel() }
}

@MainActor extension CanvasWorkspaceView {
    func openTimelineVideoPicker(_ node: CanvasNode) {
        guard timelineVideoPicker == nil, let live = canvas.node(id: node.id),
              live.createdAt == node.createdAt, live.kind == .timeline,
              !canvas.connectionPolicy.readOnly else { return }
        guard (live.tools?.timeline.clips.count ?? 0) < 500 else {
            store.transientUI.showToast("时间线最多可添加 500 个片段")
            return
        }
        let visible = Set(visibleNodes.map(\.id))
        let hidden = canvas.piledMemberIDs
        // Scan the visible nodes first; rolling the canvas then exposes
        // eligible offscreen nodes without another metadata scan.
        let candidates = canvas.nodes.compactMap { node -> CanvasTimelineVideoSource? in
            guard node.kind == .video, !hidden.contains(node.id),
                  let media = renderMedia(of: node), media.canvasIsVideoLike else { return nil }
            return .init(node: node, media: media)
        }
        guard !candidates.isEmpty else {
            store.transientUI.showToast("画布上没有可添加的视频")
            return
        }
        let prioritized = candidates.filter { visible.contains($0.node.id) } +
            candidates.filter { !visible.contains($0.node.id) }
        endInlineEditing()
        cancelCanvasPointer()
        addMenu = nil
        inlinePlayback.stop()
        inputRouter.claimKeyboardFocus()
        let picker = CanvasTimelineVideoPicker(session: CanvasToolSession(canvas: canvas, store: store, node: live, attachments: []))
        timelineVideoPicker = picker
        picker.scan = Task { [weak picker] in
            for source in prioritized {
                guard !Task.isCancelled, picker?.session.node != nil else { return }
                guard let url = try? await CanvasToolMedia.worker({ try await source.readableURL() }),
                      !Task.isCancelled else { continue }
                picker?.confirmEligibility(url, id: source.node.id)
            }
            guard !Task.isCancelled, let picker, timelineVideoPicker === picker, picker.urls.isEmpty else { return }
            closeTimelineVideoPicker()
            store.transientUI.showToast("画布上没有可添加的视频")
        }
    }

    func closeTimelineVideoPicker() {
        timelineVideoPicker?.scan?.cancel()
        timelineVideoPicker = nil
    }

    func timelineVideoFocusLayer(_ picker: CanvasTimelineVideoPicker, size: CGSize) -> some View {
        return CanvasTimelineFocusLayer(picker: picker, placements: timelineVideoPlacements(size: size),
                                       size: size, zoom: zoom, select: { enqueueTimelineVideo($0, picker: picker) })
    }

    private func timelineVideoPlacements(size: CGSize) -> [CanvasTimelineFocusLayer.Placement] {
        let bounds = CGRect(origin: .zero, size: size)
        return nodesInPaintOrder.compactMap { node -> CanvasTimelineFocusLayer.Placement? in
            guard node.kind == .video, let media = renderMedia(of: node), media.canvasIsVideoLike else { return nil }
            let frame = screenFrame(of: node)
            guard frame.intersects(bounds) else { return nil }
            return .init(source: .init(node: node, media: media), frame: frame)
        }
    }

    func routeTimelineVideoPointer(_ event: NSEvent, at point: CGPoint,
                                  picker: CanvasTimelineVideoPicker) -> Bool {
        let bounds = inputRouter.anchorView?.bounds ?? CGRect(origin: .zero, size: viewSize)
        switch event.type {
        case .leftMouseDown:
            guard bounds.contains(point) else { return false }
            let target = timelineVideoPlacements(size: bounds.size).last {
                picker.urls[$0.id] != nil && $0.frame.contains(point)
            }
            picker.press = (point, target?.source)
            return true
        case .leftMouseUp:
            guard let press = picker.press else { return false }
            picker.press = nil
            guard bounds.contains(point), hypot(point.x - press.point.x, point.y - press.point.y) <= 8 else { return true }
            if let source = press.source { enqueueTimelineVideo(source, picker: picker) }
            else { closeTimelineVideoPicker() }
            return true
        case .leftMouseDragged:
            return picker.press != nil
        case .rightMouseDown:
            return bounds.contains(point)
        default:
            return false
        }
    }

    private func enqueueTimelineVideo(_ source: CanvasTimelineVideoSource, picker: CanvasTimelineVideoPicker) {
        let id = source.node.id
        guard timelineVideoPicker === picker, let url = picker.urls[id], picker.markPicked(id) else { return }
        let previous = timelineVideoWrite
        timelineVideoWrite = Task {
            // Keep click order even when exiting and quickly reopening
            // the picker. A completed click survives dismissal.
            await previous?.value
            do {
                guard picker.session.node != nil, let live = canvas.node(id: id), live.createdAt == source.node.createdAt,
                      let media = previewableMedia(of: live), media.id == source.media.id,
                      media.canvasLocalURL?.resolvingSymlinksInPath() == url else { throw CanvasToolError.missingMedia }
                try await picker.session.ingest(url, canvasVideoName: media.name)
            } catch {
                picker.unmark(id)
                store.transientUI.showToast(error.localizedDescription)
            }
        }
    }
}

private struct CanvasTimelineFocusLayer: View {
    struct Placement: Identifiable {
        let source: CanvasTimelineVideoSource
        let frame: CGRect
        var id: String { source.node.id }
    }
    @ObservedObject var picker: CanvasTimelineVideoPicker
    let placements: [Placement]
    let size: CGSize
    let zoom: CGFloat
    let select: (CanvasTimelineVideoSource) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Backdrop materials blur broad areas into a single color,
            // erasing pale cards. The underlying canvas already has a light blur.
            CanvasSkin.tone(0x171717, 0x000000).opacity(0.055)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            ForEach(placements) { placement in
                if let url = picker.urls[placement.id] {
                    CanvasTimelineFocusCard(source: placement.source, url: url, size: placement.frame.size,
                                            zoom: zoom, picked: picker.picked.contains(placement.id)) {
                        select(placement.source)
                    }
                    .position(x: placement.frame.midX, y: placement.frame.midY)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("canvas-timeline-pick-layer")
    }
}

private struct CanvasTimelineFocusCard: View {
    let source: CanvasTimelineVideoSource
    let url: URL
    let size: CGSize
    let zoom: CGFloat
    let picked: Bool
    let select: () -> Void
    @State private var hovered = false
    @State private var poster: NSImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(22, max(4, zoom * 14)), style: .continuous)
        Button(action: select) {
            ZStack(alignment: .topTrailing) {
                CanvasSkin.cardEmptyFill
                if let poster {
                    Image(nsImage: poster).resizable().scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                } else {
                    Image(systemName: "film").font(.system(size: min(32, size.height * 0.34)))
                        .foregroundStyle(CanvasSkin.secondaryInk)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Image(systemName: picked ? "checkmark" : "plus")
                    .font(.system(size: min(15, max(7, zoom * 13)), weight: .semibold))
                    .frame(width: min(29, size.width * 0.26), height: min(29, size.height * 0.33))
                    .foregroundStyle(picked ? Color.black : Color.white)
                    .background(picked ? Color.white : Color.black.opacity(0.72), in: Circle())
                    .padding(min(9, size.height * 0.08))
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(picked || hovered ? 0.94 : 0.58),
                                        lineWidth: picked || hovered ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(Text(verbatim: source.media.name))
        .accessibilityAddTraits(picked ? [.isSelected] : [])
        .accessibilityIdentifier("canvas-timeline-pick-\(source.node.id)")
        .task(id: source.media.canvasSourceIdentity) {
            let path = url.path, name = source.media.name
            let result = await Task.detached(priority: .userInitiated) {
                VideoThumbnailProvider.thumbnail(forFile: path, fileName: name)
            }.value
            if !Task.isCancelled { poster = result }
        }
    }
}
