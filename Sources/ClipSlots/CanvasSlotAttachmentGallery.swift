import AppKit
import SwiftUI
import ClipSlotsKit

private enum SlotGalleryStyle: String {
    case filmstrip, arc

    var title: String { self == .filmstrip ? "横向轮播" : "弧形卡片" }
}

struct CanvasSlotGalleryLayoutMenu: View {
    @AppStorage("canvas.slotPreviewStyle") private var style: SlotGalleryStyle = .arc

    var body: some View {
        Menu {
            Button(localized: SlotGalleryStyle.arc.title) { style = .arc }
            Button(localized: SlotGalleryStyle.filmstrip.title) { style = .filmstrip }
        } label: {
            AppLocalizedText("卡片排布")
        }
    }
}

struct CanvasSlotPosterCaption: View {
    let text: String
    let scale: CGFloat
    let overArtwork: Bool

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 13 * scale, weight: .medium))
            .foregroundStyle(overArtwork ? Color.white : CanvasSkin.ink)
            .lineLimit(3)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 19 * scale)
            .padding(.vertical, 16 * scale)
    }
}

/// Interactive attachment previews keep browsing state separate from the stored
/// input order. Only the explicit primary-input action can reorder inputs.
struct CanvasSlotAttachmentGallery: View {
    let nodeID: String
    let attachments: [SlotContent.SlotAttachment]
    var bodyFileIDs: Set<UUID> = []
    let caption: String
    let textVisible: Bool
    let renderScale: CGFloat
    let onEdit: () -> Void
    let onOpen: (SlotContent.SlotAttachment) -> Void
    let onManage: () -> Void
    let onPromote: (UUID) -> Void
    let onRemove: (UUID) -> Void
    let onToast: (String) -> Void
    let onDragChanged: (CGSize, CGPoint) -> Void
    let onDragEnded: (CGSize, CGPoint) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.canvasGalleryRouter) private var galleryRouter
    @AppStorage("canvas.slotPreviewStyle") private var style: SlotGalleryStyle = .arc
    @State private var position: CGFloat = 0
    @State private var page = 0
    @State private var hoverPoint: CGPoint?
    @State private var captionHovered = false
    @State private var focusedID: UUID?
    @State private var settleTask: Task<Void, Never>?
    @State private var filePreview: SlotContent.SlotAttachment?

    private var currentIndex: Int {
        max(0, min(attachments.count - 1, page))
    }
    private func s(_ value: CGFloat) -> CGFloat { value * renderScale }

    var body: some View {
        GeometryReader { geometry in
            if let first = attachments.first {
                let width = max(1, geometry.size.width)
                let height = max(1, geometry.size.height)
                let shown = displayedCards(width: width, height: height)
                ZStack(alignment: .bottom) {
                    if attachments.count == 1 {
                        card(first, front: true, radius: s(CanvasSkin.cardRadius), maxPixel: 960)
                            .frame(width: width, height: height)
                    } else {
                        lane(shown, width: width, height: height)
                    }
                    if textVisible && !caption.isEmpty && (isOverArtwork(shown, width: width, height: height)
                                                           || captionHovered) {
                        LinearGradient(stops: [.init(color: .black.opacity(0.87), location: 0),
                                               .init(color: .black.opacity(0.64), location: 0.24),
                                               .init(color: .black.opacity(0.25), location: 0.57),
                                               .init(color: .clear, location: 1)],
                                       startPoint: .bottom, endPoint: .top)
                            .frame(height: height * 0.83)
                            .allowsHitTesting(false).accessibilityHidden(true)
                        Button(action: onEdit) {
                            CanvasSlotPosterCaption(text: caption, scale: renderScale, overArtwork: true)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("slot-poster-caption-\(nodeID)")
                        .canvasControlRegion("slot-gallery-hit-\(nodeID)/caption")
                        .onHover { if galleryRouter == nil { captionHovered = $0 } }
                    }
                }
                .frame(width: width, height: height)
                .background(CanvasGalleryScrollInput(nodeID: nodeID, canScroll: attachments.count > 1,
                    scroll: scroll, hover: { point, isCaption in
                        hoverPoint = point.map { CGPoint(x: $0.x * width, y: $0.y * height) }
                        captionHovered = isCaption
                    }))
                .onContinuousHover { phase in
                    guard galleryRouter == nil else { return }
                    switch phase {
                    case .active(let point): hoverPoint = point
                    case .ended:
                        hoverPoint = nil
                        captionHovered = false
                    }
                }
            }
        }
        .clipped()
        .onChange(of: attachments.map(\.id)) { ids in
            settleTask?.cancel()
            let index = focusedID.flatMap { ids.firstIndex(of: $0) } ?? currentIndex
            page = index
            position = CGFloat(index)
            focusedID = ids.indices.contains(index) ? ids[index] : nil
        }
        .onChange(of: style) { _ in snap(to: currentIndex, animated: false) }
        .onDisappear { settleTask?.cancel() }
        .sheet(item: $filePreview) { attachment in
            CanvasSlotFilePreview(attachment: attachment, onClose: { filePreview = nil })
        }
    }

    private struct GalleryCard {
        let index: Int
        let attachment: SlotContent.SlotAttachment
        let center: CGPoint
        let size: CGSize
        let tilt: Double
        let distance: CGFloat

        func contains(_ point: CGPoint) -> Bool {
            let x = point.x - center.x, y = point.y - center.y
            let angle = CGFloat(tilt) * .pi / 180
            let cosine = cos(angle), sine = sin(angle)
            let localX = x * cosine + y * sine
            let localY = -x * sine + y * cosine
            return abs(localX) <= size.width / 2 && abs(localY) <= size.height / 2
        }
    }

    private func displayedCards(width: CGFloat, height: CGFloat) -> [GalleryCard] {
        let arc = style == .arc
        let visualPosition = arc ? CGFloat(currentIndex) : position
        let count = attachments.count
        let ratio: CGFloat = arc ? 4 / 3 : 16 / 9
        let metrics: [(x: CGFloat, y: CGFloat, width: CGFloat, tilt: CGFloat)] = arc
            ? [(0, 0.46, 0.49, 0), (0.22, 0.54, 0.39, 13), (0.37, 0.65, 0.25, 24), (0.60, 0.70, 0.22, 30)]
            : [(0, 0.47, 0.63, 0), (0.36, 0.47, 0.50, 0), (0.60, 0.47, 0.43, 0), (0.84, 0.47, 0.43, 0)]
        let offsets = count < 5 ? Array((-2...2).filter {
            let lower = -(count / 2), upper = (count - 1) / 2
            return (lower...upper).contains($0)
        }) : Array(-3...3)
        return offsets.compactMap { offset in
            let rawIndex = currentIndex + offset
            let index = (rawIndex % count + count) % count
            // Keep the same attachment identity while it travels between lanes.
            guard !((count == 5 || count == 6) && abs(offset) == 3 && (count == 5 || offset == -3))
                else { return nil }
            let distance = CGFloat(rawIndex) - visualPosition
            let amount = min(3, abs(distance))
            let base = min(2, Int(amount))
            let fraction = amount - CGFloat(base)
            let a = metrics[base], b = metrics[base + 1]
            func blend(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * fraction }
            let direction: CGFloat = distance < 0 ? -1 : 1
            let shortShift: CGFloat = count == 2 ? width * (arc ? 0.075 : 0.10) : 0
            let x = width * (0.5 + direction * blend(a.x, b.x)) + shortShift
            let cardWidth = min(width * blend(a.width, b.width), height * ratio * 0.82)
            return GalleryCard(index: index, attachment: attachments[index],
                               center: CGPoint(x: x, y: height * blend(a.y, b.y)),
                               size: CGSize(width: cardWidth, height: cardWidth / ratio),
                               tilt: Double(direction * blend(a.tilt, b.tilt)), distance: amount)
        }
    }

    private func isOverArtwork(_ displayed: [GalleryCard], width: CGFloat, height: CGFloat) -> Bool {
        guard let hoverPoint, CGRect(x: 0, y: 0, width: width, height: height).contains(hoverPoint) else { return false }
        return attachments.count == 1 || displayed.contains { $0.contains(hoverPoint) }
    }

    private func lane(_ displayed: [GalleryCard], width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            ForEach(displayed, id: \.attachment.id) { entry in
                let isVisible = entry.distance < 2.55
                card(entry.attachment, front: entry.index == currentIndex, radius: s(11), maxPixel: 640)
                    .frame(width: entry.size.width, height: entry.size.height)
                    .overlay {
                        RoundedRectangle(cornerRadius: s(11))
                            .fill(.black.opacity(Double(max(0, min(1, entry.distance - 1))) * 0.15))
                            .allowsHitTesting(false)
                    }
                    .rotationEffect(.degrees(entry.tilt))
                    .position(entry.center)
                    .zIndex(Double(3 - entry.distance))
                    .accessibilityHidden(!isVisible)
                    .allowsHitTesting(isVisible)
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0),
                                   .init(color: .clear, location: 0.01),
                                   .init(color: .white.opacity(0.27), location: 0.04),
                                   .init(color: .white, location: 0.12),
                                   .init(color: .white, location: 0.88),
                                   .init(color: .white.opacity(0.27), location: 0.96),
                                   .init(color: .clear, location: 0.99),
                                   .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .contentShape(Rectangle())
    }

    private func card(_ attachment: SlotContent.SlotAttachment, front: Bool, radius: CGFloat, maxPixel: CGFloat) -> some View {
        Button { open(attachment) } label: {
            artwork(attachment, maxPixel: maxPixel)
        }
        .buttonStyle(SlotGalleryCardButton(radius: radius, scale: renderScale, front: front,
                                           single: attachments.count == 1))
        .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(CanvasWorkspaceView.spaceName))
            .onChanged { onDragChanged($0.translation, $0.location) }
            .onEnded { onDragEnded($0.translation, $0.location) })
        .accessibilityLabel(attachment.name)
        .accessibilityAddTraits(front ? .isSelected : [])
        .accessibilityIdentifier(front ? "slot-gallery-cover-\(nodeID)" : "slot-gallery-file-\(attachment.id)")
        .canvasControlRegion("slot-gallery-hit-\(nodeID)/\(attachment.id)")
        .contextMenu { actions(for: attachment) }
    }

    private func scroll(_ event: NSEvent) {
        guard attachments.count > 1 else { return }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        let delta = abs(dx) > abs(dy) ? dx : dy
        if event.phase == .cancelled || event.momentumPhase == .cancelled {
            snap(to: currentIndex)
            return
        }
        if !event.hasPreciseScrollingDeltas {
            if delta != 0 { snap(to: currentIndex + (delta < 0 ? 1 : -1)) }
            return
        }
        if delta != 0 {
            // Precise scrolling moves with the fingers; no easing on individual ticks.
            let proposed = min(CGFloat(attachments.count - 1), max(0, position - delta / 92))
            if proposed != position {
                position = proposed
                page = max(0, min(attachments.count - 1, Int(proposed.rounded())))
                focusedID = attachments[currentIndex].id
            }
        }
        settleTask?.cancel()
        let finished = event.momentumPhase.contains(.ended)
        if finished {
            snap(to: currentIndex)
        } else {
            settleTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(155))
                guard !Task.isCancelled else { return }
                snap(to: currentIndex)
            }
        }
    }

    private func snap(to index: Int, animated: Bool = true) {
        settleTask?.cancel()
        guard attachments.indices.contains(index) else { return }
        focusedID = attachments[index].id
        withAnimation(animated && style == .filmstrip && !reduceMotion ? .easeOut(duration: 0.27) : nil) {
            page = index
            position = CGFloat(index)
        }
    }

    private func artwork(_ attachment: SlotContent.SlotAttachment, maxPixel: CGFloat) -> some View {
        CanvasSkin.tone(0xe4e5e8, 0x17181a)
            .overlay {
                if attachment.canvasIsImageLike || attachment.canvasIsVideoLike {
                    CanvasAttachmentPreviewImage(attachment: attachment, maxPixel: maxPixel,
                                                 contentMode: .fill)
                    .overlay(alignment: .bottomLeading) {
                        if attachment.canvasIsVideoLike {
                            Image(systemName: "play.fill")
                                .font(.system(size: s(8), weight: .semibold))
                                .padding(s(4)).foregroundStyle(.white)
                                .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: s(4)))
                                .padding(s(4))
                        }
                    }
                } else {
                    VStack(spacing: s(4)) {
                        Image(systemName: attachment.canvasFallbackSymbol).font(.system(size: s(18)))
                        Text(attachment.name).font(.system(size: s(9), weight: .medium))
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.horizontal, s(6))
                    .foregroundStyle(CanvasSkin.secondaryInk)
                }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func actions(for attachment: SlotContent.SlotAttachment) -> some View {
        Button(localized: "打开预览") { open(attachment) }
        Button(localized: "复制") { copy(attachment) }
        let isBodyFile = bodyFileIDs.contains(attachment.id)
        if !isBodyFile && attachments.first(where: { !bodyFileIDs.contains($0.id) })?.id != attachment.id {
            Button(localized: "设为首个入参") { onPromote(attachment.id) }
        }
        if attachments.count > 1 { CanvasSlotGalleryLayoutMenu() }
        Button(localized: "编辑提示词", action: onEdit)
        Button(localized: "管理入参文件", action: onManage)
        if !isBodyFile {
            Divider()
            Button(role: .destructive) { onRemove(attachment.id) } label: { AppLocalizedText("删除") }
        }
    }

    private func open(_ attachment: SlotContent.SlotAttachment) {
        if attachment.canvasIsImageLike || attachment.canvasIsVideoLike {
            onOpen(attachment)
        } else {
            filePreview = attachment
        }
    }

    private func copy(_ attachment: SlotContent.SlotAttachment) {
        if let url = attachment.canvasPlaybackURL {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([url as NSURL])
            onToast("已复制文件")
        } else if attachment.canvasIsImageLike, let data = attachment.resolveData(), let image = NSImage(data: data) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
            onToast("已复制图片")
        } else {
            onToast("这个入参文件已断链，无法复制")
        }
    }
}

private struct SlotGalleryCardButton: ButtonStyle {
    let radius: CGFloat
    let scale: CGFloat
    let front: Bool
    let single: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return configuration.label
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(.white.opacity(0.94), lineWidth: (single ? 0.75 : 1.35) * scale)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(single ? 0 : front ? 0.25 : 0.15),
                    radius: 4 * scale, x: 0, y: 3 * scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(shape)
    }
}

/// Register visible galleries with the existing canvas event monitor rather
/// than creating a monitor per node or a view that steals pointer presses.
struct CanvasGalleryWheelHandler {
    let token: UUID
    let canScroll: Bool
    let scroll: (NSEvent) -> Void
    let hover: (CGPoint?, Bool) -> Void
}

private struct CanvasGalleryRouterKey: EnvironmentKey {
    static let defaultValue: CanvasInputRouter? = nil
}

extension EnvironmentValues {
    var canvasGalleryRouter: CanvasInputRouter? {
        get { self[CanvasGalleryRouterKey.self] }
        set { self[CanvasGalleryRouterKey.self] = newValue }
    }
}

private struct CanvasGalleryScrollInput: NSViewRepresentable {
    let nodeID: String
    let canScroll: Bool
    let scroll: (NSEvent) -> Void
    let hover: (CGPoint?, Bool) -> Void
    @Environment(\.canvasGalleryRouter) private var router

    final class RegistrationView: NSView {
        let token = UUID()
        weak var router: CanvasInputRouter?
        var nodeID: String?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func unregister() {
            if let nodeID, let router, router.galleryScrollHandlers[nodeID]?.token == token {
                router.galleryScrollHandlers[nodeID] = nil
            }
        }
    }

    func makeNSView(context: Context) -> RegistrationView { RegistrationView() }

    func updateNSView(_ view: RegistrationView, context: Context) {
        if view.router !== router || view.nodeID != nodeID { view.unregister() }
        view.router = router
        view.nodeID = nodeID
        router?.galleryScrollHandlers[nodeID] = .init(token: view.token, canScroll: canScroll, scroll: scroll, hover: hover)
    }

    static func dismantleNSView(_ view: RegistrationView, coordinator: ()) { view.unregister() }
}

private struct CanvasSlotFilePreview: View {
    let attachment: SlotContent.SlotAttachment
    let onClose: () -> Void
    @State private var path: URL?
    @State private var text: String?
    @State private var ready = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: attachment.canvasFallbackSymbol).foregroundStyle(.secondary)
                Text(attachment.canvasDisplayName).font(.system(size: 14, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark").frame(width: 34, height: 32)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
                .accessibilityIdentifier("slot-gallery-file-close")
            }.padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
            Group {
                if let text {
                    ScrollView {
                        Text(text).textSelection(.enabled).font(.system(size: 13))
                            .frame(maxWidth: .infinity, alignment: .topLeading).padding(20)
                    }
                } else if let path {
                    CanvasFileQuickLook(url: path)
                } else if !ready {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: attachment.canvasFallbackSymbol)
                        .font(.system(size: 34)).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 360, idealWidth: 560, minHeight: 230, idealHeight: 400)
        .task(id: attachment.id) {
            let prepared = await Task.detached(priority: .userInitiated) { () -> (URL?, String?) in
                if attachment.type == .url { return (nil, attachment.url) }
                if let url = attachment.canvasPlaybackURL {
                    let plainTextTypes = ["txt", "md", "markdown", "csv", "tsv", "json", "log", "srt", "vtt"]
                    if (attachment.type == .text || plainTextTypes.contains(url.pathExtension.lowercased())),
                       let handle = try? FileHandle(forReadingFrom: url) {
                        defer { try? handle.close() }
                        if let data = try? handle.read(upToCount: 1_048_577), data.count <= 1_048_576,
                           let text = String(data: data, encoding: .utf8) {
                            return (nil, text)
                        }
                    }
                    return (url, nil)
                }
                if let data = attachment.data, data.count <= 1_048_576 {
                    return (nil, String(data: data, encoding: .utf8))
                }
                return (nil, nil)
            }.value
            guard !Task.isCancelled else { return }
            path = prepared.0
            text = prepared.1
            ready = true
        }
    }
}
