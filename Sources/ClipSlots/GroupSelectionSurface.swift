import AppKit
import SwiftUI
import QuartzCore
import ClipSlotsKit

/// Geometry and animation live in the small group row, outside the slot grid.
/// A click commits the first Core Animation frame before loading the next group.
final class GroupSelectionMotion {
    weak var surface: GroupSelectionSurface.Host? { didSet { connect() } }
    weak var foreground: GroupSelectionSurface.Host? { didSet { connect() } }
    private func connect() {
        surface?.companion = foreground
        if let surface { foreground?.synchronize(from: surface) }
    }
    func select(_ id: String) { surface?.select(id, animated: true) }
    func press(_ id: String, down: Bool) { surface?.press(id, down: down) }
}

private struct GroupSelectionMotionKey: EnvironmentKey {
    static let defaultValue: GroupSelectionMotion? = nil
}

extension EnvironmentValues {
    var groupSelectionMotion: GroupSelectionMotion? {
        get { self[GroupSelectionMotionKey.self] }
        set { self[GroupSelectionMotionKey.self] = newValue }
    }
}

struct GroupTabBoundsKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>],
                       nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct GroupSelectionBackground: View {
    @ObservedObject var gate: SlotNavigationGate
    let currentID: String
    let frames: [String: CGRect]
    let motion: GroupSelectionMotion
    var labels: [String: String] = [:]
    var foreground = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.groupTabAppearance) private var appearance

    var body: some View {
        GroupSelectionSurface(frames: frames, selectedID: gate.requestedGroupID ?? currentID,
                              animated: !reduceMotion, motion: motion, appearance: appearance,
                              labels: labels, foreground: foreground)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct GroupSelectionSurface: NSViewRepresentable {
    let frames: [String: CGRect]
    let selectedID: String
    let animated: Bool
    let motion: GroupSelectionMotion
    var appearance: GroupTabAppearance = .connected
    var labels: [String: String] = [:]
    var foreground = false

    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.isForeground = foreground
        if foreground { motion.foreground = view } else { motion.surface = view }
        return view
    }

    func updateNSView(_ view: Host, context: Context) {
        if foreground { motion.foreground = view } else { motion.surface = view }
        view.configure(frames: frames, selectedID: selectedID, animated: animated,
                       appearance: appearance, labels: labels)
        if foreground, let primary = motion.surface { view.synchronize(from: primary) }
    }

    final class Host: NSView {
        private let selection = CAShapeLayer()
        private let inverse = CALayer()
        private let inverseMask = CAShapeLayer()
        weak var companion: Host?
        var isForeground = false {
            didSet { selection.isHidden = isForeground; inverse.isHidden = !isForeground }
        }
        private(set) var frames: [String: CGRect] = [:]
        private(set) var selectedID: String?
        private(set) var tabAppearance: GroupTabAppearance = .connected
        private var labels: [String: String] = [:]
        private var labelCacheKey = ""
        private var pressedID: String?
        private var animationsEnabled = true
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(selection)
            layer?.addSublayer(inverse)
            inverse.mask = inverseMask
            setAccessibilityElement(false)
            colors()
        }
        required init?(coder: NSCoder) { nil }

        func configure(frames: [String: CGRect], selectedID: String, animated: Bool,
                       appearance: GroupTabAppearance = .connected, labels: [String: String] = [:]) {
            let visualFrames = frames.mapValues { GroupTabMetrics.visualRect($0, appearance: appearance) }
            let changed = self.frames != visualFrames || self.tabAppearance != appearance
            self.frames = visualFrames
            self.tabAppearance = appearance
            self.labels = labels
            animationsEnabled = animated
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            colors()
            updateLabels()
            CATransaction.commit()
            guard !isForeground else { return }
            // Layout, rename and scrolling must not animate stale coordinates.
            select(selectedID, animated: animated && !changed)
        }

        private func displayFrame(_ frame: CGRect, id: String) -> CGRect {
            guard pressedID == id && animationsEnabled else { return frame }
            let inset = (1 - tabAppearance.pressScale) / 2
            return frame.insetBy(dx: frame.width * inset, dy: frame.height * inset)
        }

        func press(_ id: String, down: Bool) {
            pressedID = down ? id : nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let frame = frames[id] {
                if selectedID == id, !isAnimating {
                    setPath(restPath(displayFrame(frame, id: id)))
                }
            }
            CATransaction.commit()
        }

        private func restPath(_ rect: CGRect) -> CGPath {
            if tabAppearance == .connected {
                return GroupConnectedContour.path(left: rect.minX, right: rect.maxX,
                    frames: [rect], progress: 1, radius: tabAppearance.radius)
            }
            return GroupFluidContour.path(in: rect, radius: tabAppearance.radius)
        }

        private func setPath(_ path: CGPath?) {
            selection.path = path
            inverseMask.path = path
            companion?.selection.path = path
            companion?.inverseMask.path = path
        }
        private func stopAnimation() {
            selection.removeAnimation(forKey: "group-flow")
            inverseMask.removeAnimation(forKey: "group-flow")
            companion?.selection.removeAnimation(forKey: "group-flow")
            companion?.inverseMask.removeAnimation(forKey: "group-flow")
        }
        func synchronize(from primary: Host) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            selectedID = primary.selectedID
            selection.path = primary.selection.path
            inverseMask.path = primary.selection.path
            selection.removeAnimation(forKey: "group-flow")
            inverseMask.removeAnimation(forKey: "group-flow")
            if let animation = primary.selection.animation(forKey: "group-flow") {
                selection.add(animation, forKey: "group-flow")
                inverseMask.add(animation, forKey: "group-flow")
            }
            CATransaction.commit()
        }

        func select(_ id: String, animated: Bool) {
            guard let frame = frames[id] else {
                selectedID = id
                stopAnimation()
                setPath(nil)
                return
            }
            // Button actions run before SwiftUI delivers its release onChange.
            // The destination is already released even if pressedID still lags.
            let target = frame
            let same = selectedID == id
            if same && animated && selection.path != nil { return }
            let old = selection.presentation()?.path ?? selection.path
            let previousID = selectedID
            selectedID = id
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            stopAnimation()
            setPath(restPath(target))
            if animated && animationsEnabled, previousID != nil, let old,
               old.boundingBoxOfPath.width > 0 {
                let source = old.boundingBoxOfPath
                let keyframes = CAKeyframeAnimation(keyPath: "path")
                var paths: [CGPath] = [old]
                let steps: Int
                let duration = tabAppearance.transitionDuration
                if tabAppearance == .connected {
                    let ordered = frames.values.sorted { $0.minX < $1.minX }
                    steps = max(38, Int(ceil(duration * 60)))
                    for step in 1...steps {
                        let p = CGFloat(step) / CGFloat(steps)
                        let edges = GroupConnectedContour.edges(source: source, target: target, progress: p)
                        paths.append(step == steps ? selection.path! :
                            GroupConnectedContour.path(left: edges.0, right: edges.1,
                                frames: ordered, progress: p, radius: tabAppearance.radius))
                    }
                } else {
                    steps = 18
                    let travel = target.midX - source.midX
                    let stretch = tabAppearance == .wild ? min(120, abs(travel) * 0.72) : min(10, abs(travel) * 0.065)
                    for step in 1...steps {
                        let p = CGFloat(step) / CGFloat(steps)
                        let flex = CGFloat(sin(Double(p) * .pi))
                        let width = source.width + (target.width - source.width) * p + stretch * flex
                        let center = source.midX + travel * p
                        let rect = CGRect(x: center - width / 2,
                            y: source.minY + (target.minY - source.minY) * p, width: width,
                            height: source.height + (target.height - source.height) * p)
                        paths.append(step == steps ? selection.path! :
                            GroupFluidContour.path(in: rect, waist: (tabAppearance == .wild ? 3.8 : 0.65) * flex,
                                                   radius: tabAppearance.radius))
                    }
                    keyframes.timingFunction = CAMediaTimingFunction(controlPoints: 0.20, 0.72, 0.28, 1)
                }
                keyframes.values = paths
                keyframes.keyTimes = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
                keyframes.duration = duration
                keyframes.beginTime = selection.convertTime(CACurrentMediaTime(), from: nil)
                selection.add(keyframes, forKey: "group-flow")
                inverseMask.add(keyframes, forKey: "group-flow")
                companion?.selection.add(keyframes, forKey: "group-flow")
                companion?.inverseMask.add(keyframes, forKey: "group-flow")
            }
            companion?.selectedID = selectedID
            CATransaction.commit()
            CATransaction.flush()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            colors()
            updateLabels()
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            colors()
            updateLabels()
        }
        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            colors()
            updateLabels()
        }
        private func colors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                selection.fillColor = NSColor(Neu.sliderFill.opacity(tabAppearance.fillOpacity)).cgColor
                selection.strokeColor = NSColor(Neu.sliderInk.opacity(0.09)).cgColor
                selection.lineWidth = 0.55
                let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
                selection.contentsScale = scale
                inverseMask.contentsScale = scale
                CATransaction.commit()
            }
        }

        /// Text is rasterized only for geometry, name, scale or appearance changes.
        /// Both text and fill use the exact same CA keyframes, including interruptions.
        private func updateLabels() {
            guard isForeground else { return }
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let key = "\(tabAppearance.rawValue)|\(scale)|\(dark)|" + frames.keys.sorted().map {
                "\($0)|\(frames[$0]!)|\(labels[$0] ?? "")"
            }.joined(separator: ";")
            inverse.frame = bounds
            inverseMask.frame = bounds
            guard key != labelCacheKey else { return }
            labelCacheKey = key
            inverse.sublayers?.forEach { $0.removeFromSuperlayer() }
            for id in frames.keys.sorted() {
                guard let rect = frames[id], let name = labels[id] else { continue }
                let renderer = ImageRenderer(content:
                    GroupTabLabel(name: name, selected: true, appearance: tabAppearance, maximumWidth: rect.width)
                        .foregroundColor(Neu.sliderInk).frame(width: rect.width, height: rect.height)
                        .environment(\.colorScheme, dark ? .dark : .light))
                renderer.scale = scale
                guard let image = renderer.cgImage else { continue }
                let label = CALayer()
                label.frame = rect
                label.contents = image
                label.contentsScale = scale
                inverse.addSublayer(label)
            }
        }

        var visiblePath: CGPath? { selection.presentation()?.path ?? selection.path }
        var visibleTextMask: CGPath? {
            if let companion { return companion.visibleTextMask }
            return inverseMask.presentation()?.path ?? inverseMask.path
        }
        var isAnimating: Bool {
            guard let animation = selection.animation(forKey: "group-flow") else { return false }
            // AppKit can retain a completed animation for another transaction.
            // A settled fill must already accept the next immediate press.
            return selection.convertTime(CACurrentMediaTime(), from: nil)
                < animation.beginTime + animation.duration
        }
    }
}

/// Reuse the group's continuous capsule. Split only the long horizontal
/// edges into matching cubic segments so their middle can form a fluid waist.
/// At rest these segments are straight, without residual stretching.
enum GroupFluidContour {
    static func path(in rect: CGRect, waist: CGFloat = 0, radius: CGFloat = 14) -> CGPath {
        let original = RoundedRectangle(cornerRadius: radius,
                                        style: .continuous).path(in: rect).cgPath
        let path = CGMutablePath()
        var current = CGPoint.zero
        original.applyWithBlock { pointer in
            let element = pointer.pointee
            switch element.type {
            case .moveToPoint:
                current = element.points[0]
                path.move(to: current)
            case .addLineToPoint:
                let end = element.points[0]
                if abs(current.y - end.y) < 0.001 && abs(end.x - current.x) > 1 {
                    let dx = end.x - current.x
                    let middle = CGPoint(x: current.x + dx / 2,
                                         y: current.y + (current.y < rect.midY ? waist : -waist))
                    path.addCurve(to: middle,
                                  control1: CGPoint(x: current.x + dx / 6, y: current.y),
                                  control2: CGPoint(x: current.x + dx / 3, y: middle.y))
                    path.addCurve(to: end,
                                  control1: CGPoint(x: current.x + dx * 2 / 3, y: middle.y),
                                  control2: CGPoint(x: current.x + dx * 5 / 6, y: end.y))
                } else { path.addLine(to: end) }
                current = end
            case .addQuadCurveToPoint:
                path.addQuadCurve(to: element.points[1], control: element.points[0])
                current = element.points[1]
            case .addCurveToPoint:
                path.addCurve(to: element.points[2], control1: element.points[0], control2: element.points[1])
                current = element.points[2]
            case .closeSubpath:
                path.closeSubpath()
            @unknown default: break
            }
        }
        return path
    }
}

/// The original navigation's independent leading/trailing edges and gap bridge.
/// A smooth union gives the bridge rounded shoulders without a per-frame bitmap
/// filter. The sampled cubic contour has fixed topology throughout every move.
enum GroupConnectedContour {
    static func edges(source: CGRect, target: CGRect, progress p: CGFloat) -> (CGFloat, CGFloat) {
        let lead = 1 - pow(1 - min(1, p * 1.3), 3)
        let trail = 1 - pow(1 - max(0, (p - 0.22) / 0.78), 3)
        let rightward = target.midX > source.midX
        return (source.minX + (target.minX - source.minX) * (rightward ? trail : lead),
                source.maxX + (target.maxX - source.maxX) * (rightward ? lead : trail))
    }
    static func bridgeHeight(progress p: CGFloat, height: CGFloat) -> CGFloat {
        (8 + 9 * sin(.pi * min(1, p * 1.1))) * height / 30
    }
    static func path(left: CGFloat, right: CGFloat, frames: [CGRect],
                     progress: CGFloat, radius: CGFloat = 8) -> CGPath {
        guard let first = frames.first, right > left else { return CGMutablePath() }
        let h = first.height, midY = first.midY
        var pieces: [(CGFloat, CGFloat, CGFloat, CGFloat)] = []
        for (index, frame) in frames.enumerated() {
            let l = max(left, frame.minX), r = min(right, frame.maxX)
            if r > l { pieces.append((l, r, h, min(radius, (r - l) / 2))) }
            if index + 1 < frames.count {
                let l = max(left, frame.maxX - 4), r = min(right, frames[index + 1].minX + 4)
                let bh = bridgeHeight(progress: progress, height: h)
                if r > l { pieces.append((l, r, bh, min(bh / 2, (r - l) / 2))) }
            }
        }
        func halfHeight(_ x: CGFloat) -> CGFloat {
            func distance(_ y: CGFloat) -> CGFloat {
                var result = CGFloat.greatestFiniteMagnitude
                for (l, r, height, corner) in pieces {
                    let qx = abs(x - (l + r) / 2) - (r - l) / 2 + corner
                    let qy = y - height / 2 + corner
                    let d = hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - corner
                    let blend: CGFloat = 2.5
                    let a = max(0, blend - abs(result - d)) / blend
                    result = min(result, d) - a * a * blend / 4
                }
                return result
            }
            var low: CGFloat = 0, high = h / 2
            for _ in 0..<12 {
                let middle = (low + high) / 2
                if distance(middle) <= 0.00001 { low = middle } else { high = middle }
            }
            return (low + high) / 2
        }
        let steps = 128
        let xs = (0...steps).map { left + (right - left) * CGFloat($0) / CGFloat(steps) }
        let heights = xs.map(halfHeight)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: left, y: midY - heights[0]))
        // Hermite slopes keep curved shoulders smooth and the sampling topology fixed.
        func trace(_ sign: CGFloat, reversed: Bool) {
            let indexes = reversed ? Array((0...steps).reversed()) : Array(0...steps)
            for index in 1...steps {
                let a = indexes[index - 1], b = indexes[index]
                let delta = xs[b] - xs[a]
                func slope(_ i: Int) -> CGFloat {
                    let l = max(0, i - 1), r = min(steps, i + 1)
                    return sign * (heights[r] - heights[l]) / max(0.0001, xs[r] - xs[l])
                }
                let y1 = midY + sign * heights[a], y2 = midY + sign * heights[b]
                path.addCurve(to: CGPoint(x: xs[b], y: y2),
                    control1: CGPoint(x: xs[a] + delta / 3, y: y1 + slope(a) * delta / 3),
                    control2: CGPoint(x: xs[b] - delta / 3, y: y2 - slope(b) * delta / 3))
            }
        }
        trace(-1, reversed: false)
        path.addLine(to: CGPoint(x: right, y: midY + heights[steps]))
        trace(1, reversed: true)
        path.closeSubpath()
        return path
    }
}
