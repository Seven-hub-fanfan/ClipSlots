import AppKit
import SwiftUI
import ClipSlotsKit

/// Both wheels edit the same mount. Each thumbnail varies only the body so
/// a lens, focal length or iris change doesn't reorder or reload the rail.
struct CanvasCinemaCameraThumbnails: View {
    let bodies: [CanvasCinemaOptics.Body?]
    @Binding var index: Int
    let width: CGFloat
    let height: CGFloat
    @State private var position: CGFloat
    @State private var dragOrigin: CGFloat?
    @State private var scrollDelta: CGFloat = 0
    @State private var lastScroll: TimeInterval = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(bodies: [CanvasCinemaOptics.Body?], index: Binding<Int>, width: CGFloat, height: CGFloat) {
        self.bodies = bodies
        _index = index
        _position = State(initialValue: CGFloat(index.wrappedValue))
        self.width = width; self.height = height
    }

    private var last: Int { bodies.count - 1 }
    private var stride: CGFloat { height / 3 }

    var body: some View {
        ZStack {
            CanvasCinemaFilmstrip(bodies: bodies, position: position, index: index, width: width, height: height)
                .allowsHitTesting(false).accessibilityHidden(true)
            CanvasCinemaWheelInput(id: "camera-thumbnails", onScroll: scroll, onStart: {
                scrollDelta = 0
                dragOrigin = position.rounded()
            }, onDrag: { travel in
                if let origin = dragOrigin { move(origin - travel / stride, animated: false) }
            }, onEnd: { travel, y, velocity in
                guard let origin = dragOrigin else { return }
                dragOrigin = nil
                if abs(travel) > 5 {
                    let glide = min(1.3, max(-1.3, -velocity / stride * 0.12))
                    move((origin - travel / stride + glide).rounded())
                } else {
                    let track = CanvasCinemaFilmstrip.anchor(position, count: bodies.count)
                    move((track + (y - height / 2) / stride).rounded())
                }
            }, onNudge: { move(CGFloat(index + $0)) })
        }
        .frame(width: width, height: height)
        .onChange(of: index) { next in
            guard Int(position.rounded()) != next else { return }
            dragOrigin = nil
            scrollDelta = 0
            present(CGFloat(next), animated: true)
        }
        .help("机身光学模拟 · 同一镜头、焦段和光圈")
        .accessibilityElement(children: .ignore)
        .localizedAccessibilityLabel("机身样片")
        .accessibilityValue(bodies[min(last, max(0, index))]?.laperTitle ?? "Auto")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: move(CGFloat(index + 1))
            case .decrement: move(CGFloat(index - 1))
            @unknown default: break
            }
        }
        .accessibilityIdentifier("canvas-cinema-camera-thumbnails")
    }

    private func move(_ requested: CGFloat, animated: Bool = true) {
        let next = min(CGFloat(last), max(0, requested))
        present(next, animated: animated)
        let selected = Int(next.rounded())
        if index != selected { index = selected }
    }

    private func present(_ next: CGFloat, animated: Bool) {
        withAnimation(animated && !reduceMotion ? .easeOut(duration: 0.19) : nil) { position = next }
    }

    private func scroll(_ event: NSEvent) {
        guard dragOrigin == nil, event.scrollingDeltaY != 0 else { return }
        let change = -event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas {
            scrollDelta = 0
            move(CGFloat(index + (change > 0 ? 1 : -1)))
            return
        }
        if event.timestamp - lastScroll > 0.17 || change * scrollDelta < 0 { scrollDelta = 0 }
        lastScroll = event.timestamp
        scrollDelta += change
        let threshold: CGFloat = 16
        if abs(scrollDelta) >= threshold {
            let direction = scrollDelta > 0 ? 1 : -1
            scrollDelta -= CGFloat(direction) * threshold
            if abs(scrollDelta) > threshold { scrollDelta = 0 }
            move(CGFloat(index + direction))
        }
    }
}

private struct CanvasCinemaFilmstrip: View, Animatable {
    let bodies: [CanvasCinemaOptics.Body?]
    var position: CGFloat
    let index: Int
    let width: CGFloat
    let height: CGFloat

    // At either end keep neighboring cards visible instead of leaving a
    // blank detent. Away from the ends, the selected card sits at the center.
    static func anchor(_ position: CGFloat, count: Int) -> CGFloat {
        return count < 3 ? position : min(CGFloat(count - 2), max(1, position))
    }

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        let track = Self.anchor(position, count: bodies.count), center = Int(track.rounded())
        let stride = height / 3
        let cardWidth = width - max(10, width * 0.10)
        let cardHeight = stride * 0.87
        let radius = max(5, width * 0.066)
        let frame = RoundedRectangle(cornerRadius: max(10, width * 0.09))
        ZStack {
            frame.fill(CanvasSkin.tone(0xf1f1f0, 0x151515))
            ForEach(max(0, center - 2)...min(bodies.count - 1, center + 2), id: \.self) { slot in
                let selected = slot == index
                let shape = RoundedRectangle(cornerRadius: radius)
                let body = bodies[slot]
                ZStack(alignment: .bottomLeading) {
                    Color(white: 0.10)
                    CanvasCinemaBodyThumbnail(camera: body)
                        .frame(width: cardWidth, height: cardHeight)
                    LinearGradient(colors: [.clear, .black.opacity(0.84)], startPoint: .top, endPoint: .bottom)
                        .frame(height: cardHeight * 0.54)
                    Text(verbatim: body?.laperTitle ?? "Auto")
                        .font(.system(size: max(7, min(11, width * 0.074)), weight: selected ? .semibold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.74)
                        .foregroundStyle(.white)
                        .padding(.horizontal, max(4, width * 0.05)).padding(.bottom, max(3, height * 0.018))
                }
                .frame(width: cardWidth, height: cardHeight)
                .clipShape(shape)
                .overlay(shape.strokeBorder(selected ? .white.opacity(0.92) : .white.opacity(0.16),
                                            lineWidth: selected ? 1.5 : 0.75))
                .opacity(selected ? 1 : 0.68)
                .scaleEffect(selected ? 1 : 0.93)
                .offset(y: (CGFloat(slot) - track) * stride)
            }
        }
        .frame(width: width, height: height)
        .clipShape(frame)
        .overlay(frame.strokeBorder(CanvasSkin.tone(0xd6d6d5, 0x383838)))
    }
}

private struct CanvasCinemaBodyThumbnail: View {
    let camera: CanvasCinemaOptics.Body?
    @State private var photo: NSImage?
    var body: some View {
        GeometryReader { proxy in
            if let photo {
                Image(nsImage: photo).resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            } else if let camera, let portrait = CanvasCinemaPortraits.image(camera.portraitID) {
                Image(nsImage: portrait).resizable().scaledToFit()
                    .frame(width: proxy.size.width, height: proxy.size.height * 0.82)
            }
        }
        .task(id: camera) {
            photo = nil
            var optics = CanvasCinemaOptics.laperDefaults
            optics.body = camera
            if let frame = try? await CanvasCinemaRenderer.shared.frame(.init(optics: optics, scene: .reference, refined: false)),
               !Task.isCancelled {
                photo = frame.image
            }
        }
    }
}
