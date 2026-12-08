import AppKit
import CoreImage
import SwiftUI
import ClipSlotsKit

/// The canvas's same-image backdrop, rendered once off the main thread.
/// Only the background fills/crops; the foreground keeps its original composition.
enum SlotThumbnailAmbientRenderer {
    static let maximumPixel = 256
    static let overscan: CGFloat = 1.24
    static let blurPoints: CGFloat = 26
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let queue = DispatchQueue(label: "com.clipslots.thumbnail-ambient", qos: .userInitiated)
    private static let cache = ResourceCache<NSImage>(category: .mainThumb, countLimit: 64)

    struct Request: Hashable {
        let contentKey: String
        let width: Int
        let height: Int
        init(contentKey: String, size: CGSize) {
            self.contentKey = contentKey
            // Quantize layout so fractional changes do not create new blur jobs.
            width = max(1, Int(size.width.rounded()))
            height = max(1, Int(size.height.rounded()))
        }
    }

    static func image(_ source: NSImage, request: Request) async -> NSImage? {
        if Task.isCancelled { return nil }
        if let hit = cache.object(forKey: request) { return hit }
        return await withCheckedContinuation { continuation in
            queue.async {
                if let hit = cache.object(forKey: request) {
                    continuation.resume(returning: hit)
                    return
                }
                let result = autoreleasepool {
                    render(source, size: CGSize(width: request.width, height: request.height))
                }
                if let result {
                    cache.setObject(result, forKey: request, cost: ClipSlotsImageIO.pixelCost(of: result))
                }
                continuation.resume(returning: result)
            }
        }
    }

    static func render(_ source: NSImage, size: CGSize) -> NSImage? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let rasterScale = min(1, CGFloat(maximumPixel) / max(size.width, size.height))
        let target = CGRect(x: 0, y: 0, width: max(1, (size.width * rasterScale).rounded()),
                            height: max(1, (size.height * rasterScale).rounded()))
        let fill = max(target.width / CGFloat(cg.width), target.height / CGFloat(cg.height)) * overscan
        let transform = CGAffineTransform(a: fill, b: 0, c: 0, d: fill,
            tx: (target.width - CGFloat(cg.width) * fill) / 2,
            ty: (target.height - CGFloat(cg.height) * fill) / 2)
        // Clamp before scaling: clamping the transformed fractional extent can
        // repeat a transparent resampling edge and leave a dark fringe.
        let backdrop = CIImage(cgImage: cg).clampedToExtent()
            .transformed(by: transform)
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurPoints * rasterScale])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.15])
            .cropped(to: target)
        guard let output = context.createCGImage(backdrop, from: target) else { return nil }
        return NSImage(cgImage: output, size: size)
    }

    #if DEBUG || CINEMAP_INSPECTION
    static var cachedCount: Int { cache.count }
    static var cachedCost: Int { cache.totalCost }
    static func clearCache() { cache.removeAll() }
    #endif
}

struct SlotThumbnailAmbient: View {
    let image: NSImage
    let contentKey: String
    @Environment(\.colorScheme) private var colorScheme
    @State private var loaded: (SlotThumbnailAmbientRenderer.Request, NSImage)?

    var body: some View {
        GeometryReader { geometry in
            let request = SlotThumbnailAmbientRenderer.Request(contentKey: contentKey, size: geometry.size)
            ZStack {
                Color.clear
                // A reused card cannot display the old group's background while
                // the next request runs. Visible results survive cache pressure.
                if let loaded, loaded.0.contentKey == request.contentKey {
                    Image(nsImage: loaded.1)
                        .resizable()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        // Black at 66% leaves 34% brightness, matching canvas.
                        .overlay(Color.black.opacity(colorScheme == .dark ? 0.66 : 0))
                        .opacity(colorScheme == .dark ? 1 : 0.18)
                }
            }
            .task(id: request) {
                let result = await SlotThumbnailAmbientRenderer.image(image, request: request)
                guard !Task.isCancelled else { return }
                loaded = result.map { (request, $0) }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
