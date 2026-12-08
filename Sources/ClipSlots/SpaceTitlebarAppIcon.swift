import AppKit
import SwiftUI
import ClipSlotsKit

struct SpaceTitlebarAppIcon: View {
    @Environment(\.colorScheme) private var scheme
    private static let dark = ClipFlowBrandResources.titlebarMarkURL(isDark: true).flatMap { NSImage(contentsOf: $0) }
    private static let light = ClipFlowBrandResources.titlebarMarkURL(isDark: false).flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        Group {
            if let mark = (scheme == .dark ? Self.dark : Self.light) ?? Self.dark ?? Self.light {
                Image(nsImage: mark).resizable().scaledToFit()
            }
        }
        .frame(width: 26, height: 22)
        .accessibilityLabel("ClipFlow")
        .accessibilityIdentifier("space-titlebar-app-icon")
    }
}
