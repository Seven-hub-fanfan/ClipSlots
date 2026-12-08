import SwiftUI
import ClipSlotsKit

struct ForgeSegment: View {
    let title: String
    var icon: String? = nil
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 11, weight: .medium)) }
                AppLocalizedText(title).lineLimit(1)
            }
            .font(.system(size: 13, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? ModelCenterStyle.ink : ModelCenterStyle.muted)
            .padding(.horizontal, 11).frame(height: 31)
            .background(selected ? ModelCenterStyle.surface : hovering ? ModelCenterStyle.border.opacity(0.45) : .clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? ModelCenterStyle.border : .clear) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ForgeActionStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let emphasis = ModelCenterStyle.ink
        configuration.label.font(.system(size: 13, weight: .medium))
            .lineLimit(1).padding(.horizontal, 10).frame(minWidth: 32, minHeight: 32)
            .foregroundStyle(prominent ? ModelCenterStyle.surface : emphasis)
            .background(prominent ? emphasis : ModelCenterStyle.inset, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(prominent ? .clear : ModelCenterStyle.border) }
            .opacity(enabled ? (configuration.isPressed ? 0.68 : 1) : 0.42)
            .contentShape(Rectangle())
    }
}
