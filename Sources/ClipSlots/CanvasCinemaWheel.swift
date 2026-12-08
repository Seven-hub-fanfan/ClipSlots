import AppKit
import SwiftUI

struct CanvasCinemaWheelItem {
    let title: String
    var picture: NSImage?
    var isAutomatic = false
}

/// Discrete wheel moves commit immediately. Dragging follows the pointer
/// continuously and commits the center detent before the release spring.
struct CanvasCinemaWheel: View {
    enum Style {
        case equipment, specification
        var isEquipment: Bool { self == .equipment }
        var wheelThreshold: CGFloat { isEquipment ? 54 : 42 }
        var dragStep: CGFloat { isEquipment ? 76 : 54 }
    }

    let title: String
    let symbol: String
    let id: String
    let items: [CanvasCinemaWheelItem]
    let style: Style
    let columnWidth: CGFloat
    let height: CGFloat
    let scale: CGFloat
    let wraps: Bool
    @Binding var index: Int
    @State private var position: CGFloat
    @State private var dragOrigin: CGFloat?
    @State private var wheelDelta: CGFloat = 0
    @State private var lastScroll: TimeInterval?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(title: String, symbol: String, id: String, items: [CanvasCinemaWheelItem], style: Style,
         columnWidth: CGFloat, height: CGFloat, scale: CGFloat, index: Binding<Int>, wraps: Bool = true) {
        precondition(!items.isEmpty)
        self.title = title
        self.symbol = symbol
        self.id = id
        self.items = items
        self.style = style
        self.columnWidth = columnWidth
        self.height = height
        self.scale = scale
        self.wraps = wraps
        self._index = index
        self._position = State(initialValue: CGFloat(index.wrappedValue))
    }

    private var cardWidth: CGFloat { columnWidth * 0.8 }
    private var inputHeight: CGFloat { height + 8 * scale }
    private var dragStep: CGFloat { style.dragStep * max(0.6, scale) }

    var body: some View {
        VStack(spacing: 0) {
            arrow(-1)
            Spacer(minLength: 2)
            capsule.frame(height: inputHeight)
            Spacer(minLength: 2)
            arrow(1)
            Spacer(minLength: 3)
            AppLocalizedText(title)
                .font(.system(size: max(10, 14 * scale), weight: .regular))
                .foregroundStyle(CanvasSkin.tone(0x666665, 0xa5a5a5))
                .lineLimit(1).minimumScaleFactor(0.72)
                .accessibilityHidden(true)
        }
        .frame(width: columnWidth)
        .onChange(of: index) { value in
            let current = wrapped(Int(position.rounded()))
            guard current != value else { return }
            dragOrigin = nil
            clearScroll()
            let shift = value - current
            let closest = wraps ? ([shift, shift - items.count, shift + items.count].min { abs($0) < abs($1) } ?? shift) : shift
            present(position.rounded() + CGFloat(closest), animated: true)
        }
    }

    private func arrow(_ direction: Int) -> some View {
        Button { nudge(direction) } label: {
            Image(systemName: direction < 0 ? "chevron.up" : "chevron.down")
                .font(.system(size: max(7, 9 * scale), weight: .bold))
                .foregroundStyle(CanvasSkin.tone(0x585857, direction < 0 && index == 0 ? 0x626262 : 0xb3b3b3))
                .frame(width: max(23, 38 * scale), height: max(13, 19 * scale))
                .background(CanvasSkin.tone(0xe5e5e3, direction < 0 && index == 0 ? 0x1c1c1c : 0x232323), in: Capsule())
                .frame(width: min(columnWidth, 64 * scale), height: max(20, 27 * scale))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(items.count < 2 || !wraps && (direction < 0 ? index == 0 : index == items.count - 1))
        .localizedAccessibilityLabel(direction < 0 ? "上一项" : "下一项")
        .accessibilityIdentifier("canvas-cinema-\(id)-\(direction < 0 ? "previous" : "next")")
    }

    private var capsule: some View {
        ZStack {
            CanvasCinemaWheelFaces(position: position, items: items, symbol: symbol, style: style,
                                  width: cardWidth, height: height, scale: scale, wraps: wraps)
                .frame(width: cardWidth, height: height)
            CanvasCinemaWheelInput(id: id, onScroll: scroll, onStart: {
                clearScroll()
                dragOrigin = position
            }, onDrag: { travel in
                guard let origin = dragOrigin else { return }
                move(origin - travel / dragStep, animated: false)
            }, onEnd: { travel, location, velocity in
                guard let origin = dragOrigin else { return }
                dragOrigin = nil
                if abs(travel) > 5 {
                    let inertia = max(-3, min(3, -velocity / dragStep * 0.14))
                    move((origin - travel / dragStep + inertia).rounded(), animated: true)
                } else {
                    // The upper/lower edges can select the adjacent item.
                    let offset = location - inputHeight / 2
                    let direction = abs(offset) > height * 0.32 ? (offset < 0 ? -1 : 1) : 0
                    nudge(direction)
                }
            }, onNudge: nudge)
            .frame(width: columnWidth - 4, height: inputHeight)
        }
        .accessibilityElement(children: .ignore)
        .localizedAccessibilityLabel(title)
        .accessibilityValue(items[index].title)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(1)
            case .decrement: nudge(-1)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("canvas-cinema-\(id)")
    }

    private func wrapped(_ slot: Int) -> Int { (slot % items.count + items.count) % items.count }

    private func present(_ next: CGFloat, animated: Bool) {
        if animated && !reduceMotion {
            withAnimation(.interpolatingSpring(mass: 0.85, stiffness: 380, damping: 40, initialVelocity: 0)) {
                position = next
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { position = next }
        }
    }

    private func move(_ next: CGFloat, animated: Bool) {
        guard items.count > 1 else { return }
        let target = wraps ? next : min(CGFloat(items.count - 1), max(0, next))
        present(target, animated: animated)
        let picked = wrapped(Int(target.rounded()))
        if index != picked { index = picked }
    }

    private func clearScroll() { wheelDelta = 0; lastScroll = nil }

    private func nudge(_ direction: Int) {
        clearScroll()
        move(position.rounded() + CGFloat(direction), animated: true)
    }

    private func scroll(_ event: NSEvent) {
        guard dragOrigin == nil, items.count > 1, event.scrollingDeltaY != 0 else { return }
        if !event.hasPreciseScrollingDeltas {
            nudge(event.scrollingDeltaY > 0 ? -1 : 1)
            return
        }
        let threshold = (wraps ? style.wheelThreshold : 15) * max(0.6, scale)
        let delta = -event.scrollingDeltaY
        if lastScroll.map({ event.timestamp - $0 > 0.17 }) ?? true || wheelDelta * delta < 0 { wheelDelta = 0 }
        lastScroll = event.timestamp
        wheelDelta += max(-threshold, min(threshold, delta))
        if abs(wheelDelta) >= threshold {
            let step: CGFloat = wheelDelta < 0 ? -1 : 1
            wheelDelta = 0
            move(position.rounded() + step, animated: true)
        }
    }
}

private struct CanvasCinemaWheelFaces: View, Animatable {
    var position: CGFloat
    let items: [CanvasCinemaWheelItem]
    let symbol: String
    let style: CanvasCinemaWheel.Style
    let width: CGFloat
    let height: CGFloat
    let scale: CGFloat
    let wraps: Bool
    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        let center = Int(position.rounded())
        let outline = RoundedRectangle(cornerRadius: height / 2, style: .circular)
        let inner = RoundedRectangle(cornerRadius: max(0, height / 2 - 2.6 * scale), style: .circular)
        ZStack {
            outline.fill(LinearGradient(colors: [CanvasSkin.tone(0xefefed, 0x131313),
                                                  CanvasSkin.tone(0xe5e5e3, 0x202020)],
                                          startPoint: .top, endPoint: .bottom))
            ForEach((center - 2)...(center + 2), id: \.self) { slot in
                let relative = CGFloat(slot) - position
                let distance = abs(relative)
                let closest = max(0, 1 - distance)
                let phase = max(-1.42, min(1.42, relative * (style.isEquipment ? 0.62 : 0.56)))
                let travel = sin(phase) * height * (style.isEquipment ? 0.93 : 0.91)
                let shrink = style.isEquipment ? 0.38 : 0.26
                let item = items[(slot % items.count + items.count) % items.count]
                if distance < 1.6 && (items.count > 1 || slot == center) && (wraps || items.indices.contains(slot)) {
                    face(item)
                        .frame(width: width - 12, height: height)
                        .rotation3DEffect(.degrees(Double(max(-64, min(64, -relative * 26)))),
                                          axis: (x: 1, y: 0, z: 0), perspective: 0.24)
                        .scaleEffect(max(0.38, 1 - shrink * min(1, distance) - 0.2 * max(0, distance - 1)))
                        .opacity(max(0, (distance < 1 ? 0.18 : 0) + 0.82 * pow(closest, 0.77)))
                        .blur(radius: distance < 0.08 ? 0 : distance * (style.isEquipment ? 2.15 : 1.2))
                        .offset(y: travel)
                        .zIndex(Double(10 - distance))
                }
            }
        }
        .clipShape(outline)
        .overlay(outline.strokeBorder(CanvasSkin.tone(0xa5a5a4, 0x747474)))
        .overlay(inner.strokeBorder(CanvasSkin.tone(0xd4d4d3, 0x303030)).padding(2.6 * scale))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func face(_ item: CanvasCinemaWheelItem) -> some View {
        if let picture = item.picture {
            VStack(spacing: 2 * scale) {
                Image(nsImage: picture).resizable().scaledToFit()
                    .frame(height: height * 0.64)
                    .shadow(color: .black.opacity(0.38), radius: 4 * scale, y: 3 * scale)
                caption(item.title, selected: true)
            }
        } else if item.isAutomatic {
            VStack(spacing: height * 0.14) {
                Image(systemName: symbol)
                    .font(.system(size: height * 0.29, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [CanvasSkin.tone(0x676766, 0xaeaeae),
                                                              CanvasSkin.tone(0x838382, 0x858585)],
                                                    startPoint: .top, endPoint: .bottom))
                    .overlay {
                        if symbol == "viewfinder" {
                            Text("A").font(.system(size: height * 0.145, weight: .semibold))
                                .foregroundStyle(CanvasSkin.tone(0x707070, 0x9c9c9c))
                        }
                    }
                    .frame(height: height * 0.34)
                caption(item.title, selected: false)
            }
            .offset(y: height * 0.07)
        } else {
            Text(verbatim: item.title)
                .font(.system(size: min(height * 0.33, width * 0.24), weight: .semibold, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.48)
        }
    }

    private func caption(_ text: String, selected: Bool) -> some View {
        Text(verbatim: text)
            .font(.system(size: max(8, 12 * scale), weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? CanvasSkin.chromeInk : CanvasSkin.tone(0x666665, 0xa9a9a9))
            .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.75)
            .padding(.horizontal, 4)
    }
}

struct CanvasCinemaWheelInput: NSViewRepresentable {
    let id: String
    let onScroll: (NSEvent) -> Void
    let onStart: () -> Void
    let onDrag: (CGFloat) -> Void
    let onEnd: (CGFloat, CGFloat, CGFloat) -> Void
    let onNudge: (Int) -> Void

    func makeNSView(context: Context) -> InputView { InputView() }
    func updateNSView(_ view: InputView, context: Context) {
        view.actions = self
        view.identifier = NSUserInterfaceItemIdentifier("canvas-cinema-wheel-input-\(id)")
    }

    final class InputView: NSView {
        var actions: CanvasCinemaWheelInput?
        private var downY: CGFloat?
        private var lastY: CGFloat = 0
        private var lastTime: TimeInterval = 0
        private var velocity: CGFloat = 0

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func scrollWheel(with event: NSEvent) { actions?.onScroll(event) }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            let y = convert(event.locationInWindow, from: nil).y
            downY = y
            lastY = y
            lastTime = event.timestamp
            velocity = 0
            actions?.onStart()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let downY else { return }
            let y = convert(event.locationInWindow, from: nil).y
            let travel = y - downY
            if abs(travel) > 5 {
                NSCursor.closedHand.set()
                actions?.onDrag(travel)
            }
            velocity = velocity * 0.55 + (y - lastY) / max(0.008, event.timestamp - lastTime) * 0.45
            lastY = y
            lastTime = event.timestamp
        }

        override func mouseUp(with event: NSEvent) {
            guard let downY else { return }
            self.downY = nil
            let y = convert(event.locationInWindow, from: nil).y
            actions?.onEnd(y - downY, y, event.timestamp - lastTime < 0.08 ? velocity : 0)
            window?.invalidateCursorRects(for: self)
            if bounds.contains(convert(event.locationInWindow, from: nil)) { NSCursor.openHand.set() }
        }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 125: actions?.onNudge(1)
            case 126: actions?.onNudge(-1)
            case 121: actions?.onNudge(3)
            case 116: actions?.onNudge(-3)
            default: super.keyDown(with: event)
            }
        }
    }
}
