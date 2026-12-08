import AppKit
import SwiftUI
import QuartzCore
import ImageIO
import ClipSlotsKit

/// Only this small native layer animates while SwiftUI mounts the destination.
/// The outgoing workspace is removed normally, including its event monitors.
@MainActor
final class WorkspaceTransition: ObservableObject {
    weak var surface: WorkspaceLoadingView?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private(set) var isSwitching = false
    let preparation = CanvasEntryPreparation()
    let editorMounts = CanvasNodeMountQueue()
    let sections = CanvasNodeMountQueue()
    let sidebarMounts = CanvasNodeMountQueue()
    let navigation = WorkspaceNavigationState()
    private(set) var pendingMode: WorkspaceMode?

    func switchTo(_ mode: WorkspaceMode, preservesProjectChrome: Bool = false,
                  coverPresentation: WorkspaceStagePresentation = .framed,
                  beforePreparation: @escaping () async -> Void = {},
                  prepare: @escaping () async -> Bool,
                  commit: @escaping () -> Void) {
        guard mode.isSelectable else { return }
        task?.cancel()
        // Superseding a request must not first mount all of its cancelled
        // controls. Retire only what was actually displayed.
        sections.cancel()
        sidebarMounts.cancel()
        editorMounts.cancel()
        let ticket = UUID()
        generation = ticket
        isSwitching = true
        pendingMode = mode
        navigation.requestedMode = mode
        // Cinemap owns its first-home readiness surface. Warm re-entry reveals
        // the parked client without a full-window loading animation.
        if mode == .cinemap {
            surface?.hide()
        } else {
            surface?.show(title: mode == .canvas ? "正在准备画布" : "正在打开编辑区",
                          preservesProjectChrome: preservesProjectChrome, coverPresentation: coverPresentation)
        }
        task = Task { [weak self] in
            // Give the compositor the loading layer before any heavy mounting.
            await CanvasDisplayClock.shared.nextFrame()
            guard !Task.isCancelled, self?.generation == ticket else { return }
            await beforePreparation()
            guard !Task.isCancelled, self?.generation == ticket else { return }
            WorkspaceMountTrace.mark("prepare:\(mode.rawValue)")
            let ready = await prepare()
            guard !Task.isCancelled, let self, self.generation == ticket else { return }
            if ready {
                await self.editorMounts.retire()
                await self.sidebarMounts.retire()
                await self.sections.retire()
                guard !Task.isCancelled, self.generation == ticket else { return }
            }
            if ready {
                sections.reset()
                sections.enroll(mode == .agent || mode == .cinemap ? [] : mode == .edit
                    ? ["0-title-left", "1-actions", "2-footer"]
                    : ["0-canvas-nodes", "2-canvas-actions", "3-canvas-navigation",
                       "4-canvas-toolbar", "5-canvas-library"])
            } else {
                sections.resumePending()
                sidebarMounts.resumePending()
                editorMounts.resumePending()
            }
            if ready {
                if mode == .canvas { editorMounts.reset() }
                WorkspaceMountTrace.measure("commit:\(mode.rawValue)", commit)
            }
            await CanvasDisplayClock.shared.nextFrame()
            if ready {
                sections.update(ids: sections.pendingIDs.sorted())
                while !sections.pendingIDs.isEmpty && !Task.isCancelled {
                    await CanvasDisplayClock.shared.nextFrame()
                }
                sidebarMounts.update(ids: sidebarMounts.pendingIDs.sorted())
                while !sidebarMounts.pendingIDs.isEmpty && !Task.isCancelled {
                    await CanvasDisplayClock.shared.nextFrame()
                }
            }
            if mode == .edit && ready {
                editorMounts.update(ids: editorMounts.pendingIDs.sorted())
                while !editorMounts.pendingIDs.isEmpty && !Task.isCancelled {
                    await CanvasDisplayClock.shared.nextFrame()
                }
            } else if mode == .canvas && ready {
                while preparation.textSurfaces.isMounting && !Task.isCancelled {
                    await CanvasDisplayClock.shared.nextFrame()
                }
            }
            if !ready {
                while !sections.pendingIDs.isEmpty || !sidebarMounts.pendingIDs.isEmpty
                    || !editorMounts.pendingIDs.isEmpty {
                    guard !Task.isCancelled, self.generation == ticket else { return }
                    await CanvasDisplayClock.shared.nextFrame()
                }
            }
            await CanvasDisplayClock.shared.nextFrame()
            guard !Task.isCancelled, self.generation == ticket else { return }
            self.surface?.hide()
            WorkspaceMountTrace.mark("ready:\(mode.rawValue)")
            self.isSwitching = false
            self.pendingMode = nil
            self.navigation.requestedMode = nil
            self.task = nil
        }
    }

    func cancel() {
        generation = UUID()
        task?.cancel(); task = nil
        editorMounts.resumePending()
        sections.resumePending()
        sidebarMounts.resumePending()
        isSwitching = false
        pendingMode = nil
        navigation.requestedMode = nil
        surface?.hide()
    }
}

struct WorkspaceLoadingSurface: NSViewRepresentable {
    let transition: WorkspaceTransition
    var keepsNavigationVisible = false
    var navigationWidth = CanvasWorkspaceModeSwitcher.preferredWidth
    var sidebarWidth: CGFloat = 0
    func makeNSView(context: Context) -> WorkspaceLoadingView {
        let view = WorkspaceLoadingView()
        view.keepsNavigationVisible = keepsNavigationVisible
        view.navigationWidth = navigationWidth
        view.availableSidebarWidth = sidebarWidth
        transition.surface = view
        return view
    }
    func updateNSView(_ view: WorkspaceLoadingView, context: Context) {
        view.keepsNavigationVisible = keepsNavigationVisible
        view.navigationWidth = navigationWidth
        view.availableSidebarWidth = sidebarWidth
    }
    static func dismantleNSView(_ view: WorkspaceLoadingView, coordinator: ()) {
        view.hide()
    }
}

/// Keep the single navigation instance above both the loading cover and its
/// exit fade. The native cover also leaves these SwiftUI buttons reachable.
struct WorkspaceLoadingOverlay<Navigation: View>: ViewModifier {
    let transition: WorkspaceTransition
    var sidebarWidth: CGFloat = 0
    let navigation: Navigation
    @State private var navigationWidth = CanvasWorkspaceModeSwitcher.preferredWidth
    func body(content: Content) -> some View {
        content
            .overlay {
                WorkspaceLoadingSurface(transition: transition, keepsNavigationVisible: true,
                                        navigationWidth: navigationWidth, sidebarWidth: sidebarWidth)
            }
            .overlay(alignment: .top) {
                navigation.background(GeometryReader { geometry in
                    Color.clear.preference(key: WorkspaceNavigationWidthPreference.self,
                                           value: geometry.size.width)
                })
            }
            .onPreferenceChange(WorkspaceNavigationWidthPreference.self) { value in
                if value > 0 && abs(value - navigationWidth) > 0.5 { navigationWidth = value }
            }
    }
}

private struct WorkspaceNavigationWidthPreference: PreferenceKey {
    static var defaultValue: CGFloat = CanvasWorkspaceModeSwitcher.preferredWidth
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

final class WorkspaceLoadingView: NSView {
    struct Frames: @unchecked Sendable {
        let images: [CGImage]
        let lightImages: [CGImage]
        let times: [NSNumber]
        let duration: Double

        func animation(using rasters: [CGImage], start: CFTimeInterval,
                       hold: CFTimeInterval = 0) -> CAKeyframeAnimation? {
            guard rasters.count == times.count, let rest = rasters.last else { return nil }
            let motion = CAKeyframeAnimation(keyPath: "contents")
            motion.values = rasters + [rest]
            motion.keyTimes = (hold > 0
                ? times.map { NSNumber(value: $0.doubleValue * duration / (duration + hold)) }
                : times) + [1]
            motion.calculationMode = .discrete
            motion.beginTime = start
            motion.duration = duration + hold
            if hold > 0 { motion.repeatCount = .infinity }
            return motion
        }
    }
    // One cached, display-size C1 sequence serves the overlay and both project
    // homes. The bundled asset includes an exact resting frame.
    fileprivate static let animationFrames: Frames? = {
        guard let url = ClipFlowBrandResources.workspaceLoadingURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var images: [CGImage] = [], lightImages: [CGImage] = [], durations: [Double] = []
        for index in 0..<CGImageSourceGetCount(source) {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, [
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any],
                  let webp = properties["{WebP}"] as? [String: Any],
                  let delay = (webp["UnclampedDelayTime"] ?? webp["DelayTime"]) as? NSNumber,
                  let (dark, light) = themedFrames(image) else { return nil }
            images.append(dark); lightImages.append(light)
            durations.append(max(0.01, delay.doubleValue))
        }
        guard !images.isEmpty else { return nil }
        let total = durations.reduce(0, +)
        var elapsed = 0.0
        let times = durations.map { duration -> NSNumber in
            defer { elapsed += duration }
            return NSNumber(value: elapsed / total)
        }
        return Frames(images: images, lightImages: lightImages, times: times, duration: total)
    }()

    // The compact Agent mark shares the decoded animation. The alpha frames
    // take their ink from the host, so no black or light tile leaks into chat.
    fileprivate static let inlineMasks: [CGImage] = {
        guard let images = animationFrames?.images else { return [] }
        let side = 48, count = side * side * 4
        var masks: [CGImage] = []
        for image in images {
            guard let context = CGContext(data: nil, width: side, height: side,
                bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                let data = context.data else { return [] }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            let pixels = data.assumingMemoryBound(to: UInt8.self)
            for i in stride(from: 0, to: count, by: 4) {
                let luma = (54 * Int(pixels[i]) + 183 * Int(pixels[i + 1]) + 19 * Int(pixels[i + 2]) + 128) / 256
                let alpha = UInt8(clamping: (luma * 255 + 122) / 244)
                for channel in 0..<4 { pixels[i + channel] = alpha }
            }
            guard let mask = context.makeImage() else { return [] }
            masks.append(mask)
        }
        return masks
    }()
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let darkPalette = palette { UInt8($0) }
    private static let lightPalette = palette { UInt8(clamping: (236 * 244 - 168 * $0 + 122) / 244) }

    private static func palette(_ tone: (Int) -> UInt8) -> CGColorSpace? {
        let colors = (0..<256).flatMap { input -> [UInt8] in
            let value = tone(input)
            return [value, value, value]
        }
        return colors.withUnsafeBufferPointer { table in
            CGColorSpace(indexedBaseSpace: sRGB, last: 255, colorTable: table.baseAddress!)
        }
    }
    private static func themedFrames(_ image: CGImage) -> (CGImage, CGImage)? {
        // The monochrome C1 frames share one full-resolution byte per pixel
        // across both themes. The palettes keep #000/#f4 and #ec/#44 exact.
        guard let darkPalette, let lightPalette else { return nil }
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        let count = image.width * image.height
        var shades = Data(count: count)
        shades.withUnsafeMutableBytes { bytes in
            let values = bytes.bindMemory(to: UInt8.self)
            for index in 0..<count {
                let offset = index * 4
                let red = 54 * Int(pixels[offset])
                let green = 183 * Int(pixels[offset + 1])
                let blue = 19 * Int(pixels[offset + 2])
                values[index] = UInt8((red + green + blue + 128) / 256)
            }
        }
        guard let provider = CGDataProvider(data: shades as CFData) else { return nil }
        func raster(_ colors: CGColorSpace) -> CGImage? {
            CGImage(width: image.width, height: image.height, bitsPerComponent: 8,
                    bitsPerPixel: 8, bytesPerRow: image.width, space: colors,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        guard let dark = raster(darkPalette), let light = raster(lightPalette) else { return nil }
        return (dark, light)
    }
    let symbol = CALayer()
    let envelope = CALayer()
    private(set) var frames: Frames?
    private var active = false
    private var playbackStart: CFTimeInterval = 0
    private var playbackReduced = false
    private var generation = UUID()
    private let coverMask = CAShapeLayer()
    var keepsNavigationVisible = false
    var navigationWidth = CanvasWorkspaceModeSwitcher.preferredWidth
    var availableSidebarWidth: CGFloat = 0
    private(set) var preservedSidebarWidth: CGFloat = 0
    private(set) var preservesProjectChrome = false
    private var coverPresentation: WorkspaceStagePresentation = .framed
    private var roundsProjectCover: Bool { preservesProjectChrome && coverPresentation == .framed }
    var coveredRect: CGRect {
        guard preservesProjectChrome else { return bounds }
        let leading = min(bounds.width, max(0, preservedSidebarWidth))
        let top = min(bounds.height, coverPresentation.topInset)
        return CGRect(x: bounds.minX + leading, y: bounds.minY + top,
                      width: max(0, bounds.width - leading - coverPresentation.gutter),
                      height: max(0, bounds.height - top - coverPresentation.gutter))
    }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard active else { return nil }
        guard roundsProjectCover
            ? WorkspaceStageMetrics.contains(point, in: coveredRect)
            : coveredRect.contains(point) else { return nil }
        if keepsNavigationVisible {
            let navigation = CGRect(x: bounds.midX - navigationWidth / 2,
                y: bounds.minY + CinemapDesktopChrome.navigationTopInset,
                width: navigationWidth, height: CinemapDesktopChrome.navigationHeight)
            if navigation.contains(point) { return nil }
        }
        return self
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
        layer?.opacity = 0
        layer?.masksToBounds = true
        coverMask.fillColor = NSColor.white.cgColor
        layer?.mask = coverMask
        layer?.addSublayer(envelope)
        envelope.addSublayer(symbol)
        symbol.contentsGravity = .resizeAspect
        frames = Self.animationFrames
        updateAppearance()
        setAccessibilityIdentifier("workspace-loading")
        setAccessibilityRole(.progressIndicator)
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackingScale()
        updateAppearance()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateBackingScale()
    }
    private func updateBackingScale() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        coverMask.frame = bounds
        coverMask.path = roundsProjectCover
            ? RoundedRectangle(cornerRadius: WorkspaceStageMetrics.radius, style: .continuous).path(in: coveredRect).cgPath
            : CGPath(rect: coveredRect, transform: nil)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        for rendered in [layer, envelope, symbol].compactMap({ $0 }) {
            rendered.contentsScale = scale
        }
        symbol.minificationFilter = .trilinear
        symbol.magnificationFilter = .linear
        CATransaction.commit()
    }
    private var isLight: Bool {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua
    }
    private func updateAppearance() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.backgroundColor = (isLight
            ? NSColor(srgbRed: 236.0 / 255, green: 236.0 / 255, blue: 236.0 / 255, alpha: 1)
            : NSColor.black).cgColor
        if active || symbol.contents != nil { updateMorph() }
        CATransaction.commit()
    }
    func prepareAnimation() async {
        frames = Self.animationFrames
    }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        envelope.bounds = CGRect(x: 0, y: 0, width: 148, height: 148)
        envelope.position = CGPoint(x: coveredRect.midX, y: coveredRect.midY)
        symbol.frame = envelope.bounds
        updateBackingScale()
        CATransaction.commit()
    }
    func show(title: String, preservesProjectChrome: Bool = false, coverPresentation: WorkspaceStagePresentation = .framed) {
        self.preservesProjectChrome = preservesProjectChrome
        self.coverPresentation = coverPresentation
        preservedSidebarWidth = preservesProjectChrome ? availableSidebarWidth : 0
        isHidden = false
        needsLayout = true
        // The cover already has the window's bounds. Reposition its layers
        // locally; forcing the whole SwiftUI tree to lay out here blocks the
        // first fluid navigation frame before page preparation even begins.
        layout()
        generation = UUID()
        active = true
        frames = Self.animationFrames
        setAccessibilityLabel(title)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // Cover the destination before preparation or mounting can begin.
        // Only the ready workspace is revealed by hide().
        layer?.removeAllAnimations()
        layer?.opacity = 1
        envelope.opacity = 1
        envelope.removeAllAnimations()
        CATransaction.commit()
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        play(reduced: reduced)
    }
    private func play(reduced: Bool) {
        playbackReduced = reduced
        playbackStart = symbol.convertTime(CACurrentMediaTime(), from: nil)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        symbol.removeAllAnimations()
        updateAppearance()
        CATransaction.commit()
    }
    private func updateMorph() {
        guard let frames else { return }
        let images = isLight ? frames.lightImages : frames.images
        guard let rest = images.last else { return }
        // The model layer holds the approved mark so a slow load does not
        // trigger a restart, and reduced motion shows the same resting image.
        symbol.contents = rest
        symbol.removeAnimation(forKey: "morph")
        let elapsed = symbol.convertTime(CACurrentMediaTime(), from: nil) - playbackStart
        // Theme changes replace colors at the current point in the same pass.
        guard !playbackReduced, elapsed < frames.duration,
              let morph = frames.animation(using: images, start: playbackStart) else { return }
        symbol.add(morph, forKey: "morph")
    }
    private func fade(_ target: CALayer?, from: Float, to: Float, duration: Double) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from; animation.toValue = to
        animation.duration = duration; animation.beginTime = CACurrentMediaTime()
        animation.fillMode = .backwards
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0, 0, 0.58, 1)
        target?.add(animation, forKey: "visibility")
    }
    func hide() {
        guard active else { return }
        active = false
        generation = UUID()
        let ticket = generation
        let opacity = layer?.presentation()?.opacity ?? 1
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.opacity = 0
        CATransaction.commit()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            releaseAnimation()
        } else {
            // Fade the opaque preparation cover only. A full-window filter
            // blurred this glyph and the freshly mounted controls together.
            fade(layer, from: opacity, to: 0, duration: 0.18)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, self.generation == ticket, !self.active else { return }
                self.releaseAnimation()
            }
        }
    }
    private func releaseAnimation() {
        // A transparent full-window NSView still occludes WebKit's native
        // surfaces. End the cover's visibility as well as its layer animation.
        isHidden = true
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.removeAllAnimations(); envelope.removeAllAnimations(); symbol.removeAllAnimations()
        symbol.contents = nil; frames = nil
        CATransaction.commit()
    }
}

/// Standalone page readiness uses ClipFlow's C1 splice animation, just like a
/// workspace transition. Slot skeletons remain confined to the Space grid.
struct WorkspaceLoadingPlaceholder: NSViewRepresentable {
    func makeNSView(context: Context) -> WorkspaceLoadingView {
        let view = WorkspaceLoadingView()
        view.show(title: "正在准备页面")
        return view
    }
    func updateNSView(_ view: WorkspaceLoadingView, context: Context) {}
    static func dismantleNSView(_ view: WorkspaceLoadingView, coordinator: ()) { view.hide() }
}

/// Small status mark, paired with the Agent's existing processing text.
struct AgentProcessingMark: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> Host {
        let view = Host(frame: .zero)
        view.reducesMotion = reduceMotion
        return view
    }
    func updateNSView(_ view: Host, context: Context) { view.reducesMotion = reduceMotion }
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.stop() }

    final class Host: NSView {
        let glyph = CALayer()
        let stencil = CALayer()
        var reducesMotion = false {
            didSet { if oldValue != reducesMotion { updatePlayback() } }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            glyph.mask = stencil
            stencil.contentsGravity = .resizeAspect
            stencil.minificationFilter = .linear
            stencil.magnificationFilter = .linear
            layer?.addSublayer(glyph)
            updateInk()
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateInk()
            updatePlayback()
        }
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateInk()
        }
        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            needsLayout = true
        }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glyph.frame = bounds
            stencil.frame = glyph.bounds
            stencil.contentsScale = window?.backingScaleFactor ?? 2
            CATransaction.commit()
        }
        private func updateInk() {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let level: CGFloat = (dark ? 244 : 68) / 255
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glyph.backgroundColor = NSColor(srgbRed: level, green: level, blue: level, alpha: 1).cgColor
            CATransaction.commit()
        }
        private func updatePlayback() {
            guard window != nil else { stop(); return }
            let masks = WorkspaceLoadingView.inlineMasks
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            stencil.removeAnimation(forKey: "processing")
            stencil.contents = masks.last
            glyph.isHidden = masks.isEmpty
            if !reducesMotion,
               let motion = WorkspaceLoadingView.animationFrames?.animation(using: masks,
                    start: stencil.convertTime(CACurrentMediaTime(), from: nil), hold: 0.72) {
                stencil.add(motion, forKey: "processing")
            }
            CATransaction.commit()
        }
        func stop() {
            stencil.removeAnimation(forKey: "processing")
            stencil.contents = nil
        }
    }
}
