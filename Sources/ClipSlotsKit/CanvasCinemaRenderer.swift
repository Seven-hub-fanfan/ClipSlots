import AppKit
import Metal
import MetalKit

/// A single off-main executor bounds GPU work and image memory across both A/B monitors.
/// Cancellation is checked before submission and after completion so old wheel requests
/// cannot replace the latest selection.
public actor CanvasCinemaRenderer {
    public static let shared = CanvasCinemaRenderer()
    public enum Scene: Hashable, Sendable {
        case studio, closeUp, reference

        public var focusMetres: Double {
            switch self {
            case .studio: return 3
            case .closeUp: return 0.5
            case .reference: return 1.5
            }
        }
    }
    public struct Request: Hashable {
        public let optics: CanvasCinemaOptics
        public let scene: Scene
        public let refined: Bool
        public init(optics: CanvasCinemaOptics, nearScene: Bool = false, refined: Bool = true) {
            self.init(optics: optics, scene: nearScene ? .closeUp : .studio, refined: refined)
        }
        public init(optics: CanvasCinemaOptics, scene: Scene, refined: Bool = true) {
            self.optics = optics; self.scene = scene; self.refined = refined
        }
    }
    public struct Frame {
        public let image: NSImage
        public let milliseconds: Double
        public let cached: Bool
    }
    public enum RenderError: Error { case unavailable, missingShader, allocation, gpu(String) }
    private var device: MTLDevice?
    private var pipeline: MTLComputePipelineState?
    private var photoPipeline: MTLComputePipelineState?
    private var plates: (foreground: MTLTexture, background: MTLTexture)?
    private var library: MTLLibrary?
    private var queue: MTLCommandQueue?
    private var cache: [Request: NSImage] = [:]
    private var order: [Request] = []
    private var cacheBytes = 0
    private let byteLimit = 12 * 1024 * 1024

    public func frame(_ request: Request) throws -> Frame {
        try Task.checkCancellation()
        if let image = cache[request] {
            order.removeAll { $0 == request }; order.append(request)
            return Frame(image: image, milliseconds: 0, cached: true)
        }
        let start = CFAbsoluteTimeGetCurrent()
        if pipeline == nil {
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
                throw RenderError.unavailable
            }
            guard let url = CanvasCinemaOptics.previewResourceURL("OpticalPreview.metal") else {
                throw RenderError.missingShader
            }
            let library = try device.makeLibrary(source: String(contentsOf: url), options: nil)
            guard let function = library.makeFunction(name: "cinemaPreview") else { throw RenderError.missingShader }
            self.pipeline = try device.makeComputePipelineState(function: function)
            self.library = library
            self.device = device; self.queue = queue
        }
        try Task.checkCancellation()
        guard let device, let queue else { throw RenderError.unavailable }
        let isPhoto = request.scene == .reference
        if isPhoto && plates == nil {
            guard let foreground = CanvasCinemaOptics.previewResourceURL("FocusPlate.png"),
                  let background = CanvasCinemaOptics.previewResourceURL("Backdrop.jpg"),
                  let function = library?.makeFunction(name: "cinemaPhotoPreview") else { throw RenderError.missingShader }
            let loader = MTKTextureLoader(device: device)
            let options: [MTKTextureLoader.Option: Any] = [.SRGB: true, .generateMipmaps: true]
            plates = (try loader.newTexture(URL: foreground, options: options),
                      try loader.newTexture(URL: background, options: options))
            photoPipeline = try device.makeComputePipelineState(function: function)
        }
        guard let renderPipeline = isPhoto ? photoPipeline : pipeline else { throw RenderError.unavailable }
        let width = request.refined ? 640 : 384, height = width * 9 / 16
        let samples = request.refined ? (isPhoto ? 48 : 96) : (isPhoto ? 16 : 12)
        let optics = request.optics, lens = optics.lens
        let projection = CanvasCinemaProjection(optics: optics, focusMetres: request.scene.focusMetres)
        // Artistic character profiles, not measured coating/MTF/PSF coefficients.
        // Neutral digital bodies deliberately share a color response.
        let warm: Float = [.warm, .anamorphic, .signature, .summilux].contains(lens) ? 0.025 : 0
        let flare: Float = lens == .cSeries ? 0.11 : lens == .orion ? 0.075 : lens == .anamorphic ? 0.025 : 0
        let vintage: Float = lens == .vintage ? 0.055 : lens == .helios ? 0.035 : 0
        let grain: Float = optics.body == .super16 ? 0.032 : optics.body == .kodak5219 ? 0.022 :
            optics.body == .panaflex ? 0.016 : optics.body == .imax ? 0.008 : 0
        let minimum = lens?.minimumStop(at: optics.resolvedFocal.rawValue) ?? 1.2
        let values: [SIMD4<Float>] = [
            SIMD4(Float(projection.gateWidth * projection.squeeze / projection.imageDistanceMM),
                  Float(projection.gateHeight / projection.imageDistanceMM),
                  Float(projection.focusMetres), Float(projection.pupilRadiusMetres)),
            SIMD4(Float(width), Float(height), Float(samples), Float(projection.squeeze)),
            SIMD4(warm, flare, vintage, lens == .helios ? 0.72 : 0),
            // Keep the lens character bounded for creative f-stops wider
            // than a real lens can open. Geometry still uses the selected f-stop.
            SIMD4(Float(lens?.irisBlades ?? 0), Float(min(1, minimum / projection.fNumber)), grain,
                  request.scene == .closeUp ? 1.0 / 6 : 1),
        ]
        let bytes = width * height * 4
        guard let output = device.makeBuffer(length: bytes, options: .storageModeShared),
              let uniforms = values.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw RenderError.allocation
        }
        encoder.setComputePipelineState(renderPipeline)
        encoder.setBuffer(output, offset: 0, index: 0)
        encoder.setBuffer(uniforms, offset: 0, index: 1)
        if isPhoto, let plates {
            encoder.setTexture(plates.foreground, index: 0)
            encoder.setTexture(plates.background, index: 1)
        }
        let threads = MTLSize(width: 8, height: 8, depth: 1)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: threads)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted() // Actor executor, never MainActor.
        try Task.checkCancellation()
        if let error = command.error { throw RenderError.gpu(error.localizedDescription) }
        let data = Data(bytes: output.contents(), count: bytes)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw RenderError.allocation
        }
        let result = NSImage(cgImage: image, size: NSSize(width: width, height: height))
        while cacheBytes + bytes > byteLimit, let first = order.first {
            order.removeFirst()
            if let old = cache.removeValue(forKey: first) { cacheBytes -= Int(old.size.width * old.size.height) * 4 }
        }
        cache[request] = result; order.append(request); cacheBytes += bytes
        return Frame(image: result, milliseconds: (CFAbsoluteTimeGetCurrent() - start) * 1000, cached: false)
    }
}
