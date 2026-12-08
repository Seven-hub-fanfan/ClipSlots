import SwiftUI

struct SpaceActionPopover: View {
    struct Item: Identifiable {
        let title: String
        let icon: String
        let id: String
        var destructive = false
        let action: () -> Void
    }
    let title: String
    let icon: String
    let identifier: String
    var iconOnly = false
    let items: [Item]
    @State private var presented = false

    var body: some View {
        Button { presented.toggle() } label: {
            if iconOnly {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold))
            } else {
                HStack(spacing: 6) {
                    CompactActionLabel(title: title, icon: icon)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(CompactActionStyle(iconOnly: iconOnly))
        .localizedAccessibilityLabel(title)
        .localizedHelp(title)
        .accessibilityIdentifier(identifier)
        .fixedSize()
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(items) { item in
                    if item.destructive { Divider().padding(.horizontal, 6) }
                    SpaceActionRow(item: item) {
                        presented = false
                        DispatchQueue.main.async(execute: item.action)
                    }
                }
            }
            .padding(6).frame(width: 192)
            .background(TapSkin.chromeFill)
        }
    }
}

private struct SpaceActionRow: View {
    let item: SpaceActionPopover.Item
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(role: item.destructive ? .destructive : nil, action: action) {
            HStack(spacing: 8) {
                Image(systemName: item.icon)
                    .font(.system(size: 12, weight: .medium)).frame(width: 16)
                AppLocalizedText(item.title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(item.destructive ? Neu.dangerInk : Neu.ink)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .background(Color.primary.opacity(hovering ? 0.07 : 0),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityIdentifier(item.id)
    }
}
