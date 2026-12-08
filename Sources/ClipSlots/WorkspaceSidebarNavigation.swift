import SwiftUI
import ClipSlotsKit

/// Native equivalents of the project sidebar's desktop navigation tokens.
/// Navigation panels retain ownership of their width and insets.
enum WorkspaceSidebarStyle {
    static let defaultWidth: CGFloat = 264
    static let collapsedWidth: CGFloat = 60
    static let widthRange: ClosedRange<CGFloat> = 200...420
    static let resizeHandleWidth: CGFloat = 8
    static let leadingInset: CGFloat = 16
    static let trailingInset: CGFloat = 8
    static let compactInset: CGFloat = 12
    static let rowHeight: CGFloat = 32
    static let compactRowHeight: CGFloat = 36
    static let detailRowHeight: CGFloat = 48
    static let rowGap: CGFloat = 4
    // Shared with the project sidebar's --ia-sidebar-font-size.
    static let rowTitleSize: CGFloat = 14
    static let rowTitleFont: Font = .system(size: rowTitleSize, weight: .regular)
    static let narrowDirectoryTitleFont: Font = .system(size: 13, weight: .regular)
    static let sectionGap: CGFloat = 24
    static let radius: CGFloat = 8
    static var background: Color { CanvasSkin.tone(0xf2f2f2, 0x171717) }
    static var foreground: Color { CanvasSkin.tone(0x171717, 0xf2f2f2) }
    static var secondary: Color { CanvasSkin.tone(0x525252, 0x9c9c9c) }
    static var selected: Color { CanvasSkin.tone(0xe2e2e2, 0x2e2e2e) }
    static var hover: Color { CanvasSkin.tone(0xe8e8e8, 0x252525) }
    static var pressed: Color { CanvasSkin.tone(0xdfdfdf, 0x454545) }

    static func clamped(_ width: CGFloat, maximum: CGFloat = widthRange.upperBound) -> CGFloat {
        min(maximum, max(widthRange.lowerBound, width))
    }

    static func width(_ expanded: CGFloat, collapsed: Bool) -> CGFloat {
        collapsed ? collapsedWidth : clamped(expanded)
    }

    static func contentInsets(collapsed: Bool) -> EdgeInsets {
        EdgeInsets(top: 0, leading: collapsed ? compactInset : leadingInset,
                   bottom: 0, trailing: collapsed ? compactInset : trailingInset)
    }
}

/// Use for persistent section and item navigation. Native drag surfaces can
/// use the label directly and supply their own pointer state.
struct WorkspaceSidebarRow: View {
    let title: String
    let icon: String
    var selected = false
    var dense = false
    var count: Int? = nil
    var detail: String? = nil
    var trailingIcon: String? = nil
    var titleIsLiteral = false
    var helpText: String? = nil
    var titleFont = WorkspaceSidebarStyle.rowTitleFont
    var destructive = false
    let action: () -> Void

    private var displayedTitle: String { titleIsLiteral ? title : AppInterfaceStrings.text(title) }

    var body: some View {
        Button(action: action) {
            WorkspaceSidebarRowLabel(title: title, icon: icon, selected: selected,
                                     dense: dense, count: count, detail: detail,
                                     trailingIcon: trailingIcon, titleIsLiteral: titleIsLiteral,
                                     titleFont: titleFont, destructive: destructive)
        }
        .buttonStyle(WorkspaceSidebarRowButtonStyle())
        .accessibilityLabel(displayedTitle)
        .accessibilityValue(detail ?? count?.formatted() ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(helpText ?? displayedTitle)
    }
}

private struct WorkspaceSidebarInteraction: EnvironmentKey {
    static let defaultValue = WorkspaceSidebarInteraction()
    var hovering = false
    var pressed = false
}

private extension EnvironmentValues {
    var workspaceSidebarInteraction: WorkspaceSidebarInteraction {
        get { self[WorkspaceSidebarInteraction.self] }
        set { self[WorkspaceSidebarInteraction.self] = newValue }
    }
}

private struct WorkspaceSidebarRowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.workspaceSidebarInteraction, .init(
                hovering: enabled && hovering, pressed: enabled && configuration.isPressed))
            .onHover { hovering = $0 }
    }
}

struct WorkspaceSidebarRowLabel: View {
    let title: String
    let icon: String
    var selected = false
    var hovering = false
    var pressed = false
    var dense = false
    var count: Int? = nil
    var detail: String? = nil
    var trailingIcon: String? = nil
    var titleIsLiteral = false
    var titleFont = WorkspaceSidebarStyle.rowTitleFont
    var leadingAccessoryWidth: CGFloat = 0
    var spacing: CGFloat = 10
    var horizontalInset: CGFloat = 10
    var iconWidth: CGFloat = 18
    var destructive = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.workspaceSidebarInteraction) private var interaction

    private var isPressed: Bool { pressed || interaction.pressed }
    private var isHovered: Bool { hovering || interaction.hovering }

    var body: some View {
        HStack(spacing: spacing) {
            Group {
                if icon == "workspace-trash" {
                    WorkspaceTrashGlyph().frame(width: 18, height: 18)
                } else {
                    Image(systemName: icon).font(.system(size: 16, weight: .regular))
                }
            }
            .frame(width: iconWidth)
            if !dense {
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        if titleIsLiteral { Text(verbatim: title) }
                        else { AppLocalizedText(title) }
                    }
                    .font(titleFont)
                    .lineLimit(1).truncationMode(.tail)
                    if let detail {
                        Text(verbatim: detail).font(.system(size: 10)).lineLimit(1)
                            .foregroundStyle(WorkspaceSidebarStyle.secondary)
                    }
                }
                Spacer(minLength: 0)
                if let count {
                    Text(count.formatted()).font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(WorkspaceSidebarStyle.secondary)
                }
                if let trailingIcon {
                    Image(systemName: trailingIcon).font(.system(size: 10))
                        .foregroundStyle(WorkspaceSidebarStyle.secondary)
                }
            }
        }
        .foregroundStyle(destructive ? Color.red : selected || isHovered || isPressed
                         ? WorkspaceSidebarStyle.foreground : WorkspaceSidebarStyle.secondary)
        .padding(.horizontal, dense ? 0 : horizontalInset)
        .padding(.leading, leadingAccessoryWidth)
        .frame(maxWidth: .infinity, alignment: dense ? .center : .leading)
        .frame(height: dense ? WorkspaceSidebarStyle.compactRowHeight
               : detail == nil ? WorkspaceSidebarStyle.rowHeight : WorkspaceSidebarStyle.detailRowHeight)
        .background(isPressed ? WorkspaceSidebarStyle.pressed : selected ? WorkspaceSidebarStyle.selected
                    : isHovered ? WorkspaceSidebarStyle.hover : .clear,
                    in: RoundedRectangle(cornerRadius: WorkspaceSidebarStyle.radius))
        .opacity(enabled ? 1 : 0.45)
        .contentShape(Rectangle())
    }
}

/// Same 24-unit outline used by the Canvas and Cinemap sidebar trash button.
struct WorkspaceTrashGlyph: View {
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 24
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * scale, y: y * scale) }
            var outline = Path()
            outline.move(to: point(4, 7)); outline.addLine(to: point(20, 7))
            outline.move(to: point(9, 7))
            for coordinate in [point(9, 4), point(15, 4), point(15, 7)] { outline.addLine(to: coordinate) }
            outline.move(to: point(6, 7))
            for coordinate in [point(7, 20), point(17, 20), point(18, 7)] { outline.addLine(to: coordinate) }
            outline.move(to: point(10, 10)); outline.addLine(to: point(10, 17))
            outline.move(to: point(14, 10)); outline.addLine(to: point(14, 17))
            context.stroke(outline, with: .foreground, style: .init(lineWidth: 1.75 * scale))
        }
        .accessibilityHidden(true)
    }
}
