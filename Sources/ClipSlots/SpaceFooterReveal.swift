import AppKit
import SwiftUI

enum SpaceFooterLayout {
    static let height: CGFloat = 56
    static let orbBottomInset: CGFloat = 12
    // Leave the launcher's full 44-point target and a gap outside hover tracking.
    static let orbExclusionWidth = AppTheme.pagePadding + 44 + 12
}

/// Observe the edge without intercepting grid clicks or wheel events.
struct SpaceFooterReveal<Controls: View>: View {
    @ViewBuilder let controls: (FocusState<Bool>.Binding) -> Controls
    @State private var hovering = false
    @FocusState private var actionFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled

    var body: some View {
        let visible = hovering || actionFocused || voiceOverEnabled || switchControlEnabled
        controls($actionFocused)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: visible)
            .frame(height: SpaceFooterLayout.height, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SpaceFooterTracking(hovering: $hovering))
            .padding(.trailing, SpaceFooterLayout.orbExclusionWidth)
    }
}

private struct SpaceFooterTracking: NSViewRepresentable {
    @Binding var hovering: Bool
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {
        view.onHover = { hovering = $0 }
    }

    final class Host: NSView {
        var onHover: ((Bool) -> Void)?
        private var region: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let region { removeTrackingArea(region) }
            let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                      owner: self)
            addTrackingArea(next)
            region = next
        }

        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { onHover?(false) }
    }
}
