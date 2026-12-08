import SwiftUI
import ClipSlotsKit

extension CanvasWorkspaceView {
    func beginAudioReferencePick(_ node: CanvasNode) {
        guard node.kind == .audio, !canvas.connectionPolicy.readOnly else { return }
        audioReferenceTarget = node.id
        inputRouter.anchorView?.window?.makeFirstResponder(nil)
    }

    private func acceptsAudioReference(_ source: CanvasNode, target: String) -> Bool {
        guard source.id != target, linkConnectionRejection(from: source.id, to: target) == nil,
              let destination = canvas.node(id: target) else { return false }
        if source.kind == .text { return true }
        guard let fields = ModelWorkspaceStore.shared.canvasProfile(for: destination)?.mapping?.referenceFields
        else { return false }
        // Generic media support and kind-specific mappings are both used by
        // the model request bridge.
        let key = source.kind == .slot ? "image" : source.kind.rawValue
        return fields["reference"] != nil || fields[key] != nil
    }

    func routeAudioReferencePointer(_ event: NSEvent, at point: CGPoint, target: String) -> Bool {
        switch event.type {
        case .leftMouseDown: return true
        case .leftMouseDragged: return true
        case .leftMouseUp:
            let candidate = nodeBody(at: point)
            audioReferenceTarget = nil
            if let source = candidate, acceptsAudioReference(source, target: target) {
                let already = canvas.incomingEdges(of: target).contains { $0.fromNodeId == source.id }
                if !already, let reason = canvas.connect(from: source.id, to: target) {
                    store.transientUI.showToast(reason.message)
                }
                canvas.select(id: target, additive: false)
            }
            return true
        case .rightMouseDown: audioReferenceTarget = nil; return true
        default: return false
        }
    }

    @ViewBuilder func audioReferenceFocusLayer(target: String, size: CGSize) -> some View {
        CanvasAbsoluteLayout {
            Rectangle().fill(.black.opacity(0.12)).frame(width: size.width, height: size.height)
            ForEach(visibleNodes.filter { acceptsAudioReference($0, target: target) }) { node in
                let frame = screenFrame(of: node)
                ZStack {
                    RoundedRectangle(cornerRadius: 13).fill(CanvasSkin.chromeFill)
                    if let media = renderMedia(of: node) {
                        CanvasAttachmentPreviewImage(attachment: media, maxPixel: 240, contentMode: .fill)
                    } else if node.kind == .text || node.kind == .slot {
                        Text(verbatim: renderText(for: node)).font(.system(size: 13))
                            .foregroundStyle(CanvasSkin.ink).lineLimit(5).padding(11)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        Image(systemName: node.kind.symbolName).font(.system(size: 24)).foregroundStyle(CanvasSkin.secondaryInk)
                    }
                }.frame(width: frame.width, height: frame.height)
                    .clipShape(RoundedRectangle(cornerRadius: 13))
                    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(CanvasSkin.accent.opacity(0.6)))
                    .offset(x: frame.minX, y: frame.minY)
            }
        }.allowsHitTesting(false)
    }
}
