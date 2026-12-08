import SwiftUI
import ClipSlotsKit

/// Local metrics keep the group row light without changing other toolbars.
enum GroupTabMetrics {
    static let hitHeight: CGFloat = 32

    static func visualRect(_ frame: CGRect, appearance: GroupTabAppearance) -> CGRect {
        frame.insetBy(dx: 0, dy: max(0, (frame.height - appearance.height) / 2))
    }
}

/// Shared by the live button and the cached inverse text layer.
struct GroupTabLabel: View {
    let name: String
    let selected: Bool
    let appearance: GroupTabAppearance
    var maximumWidth: CGFloat? = nil
    var body: some View {
        HStack(spacing: appearance == .wild ? 5 : 6) {
            Image(systemName: appearance == .wild && selected ? "folder.fill" : "folder")
                .font(.system(size: 11, weight: appearance == .wild ? .semibold : .regular))
                .frame(width: 14)
            Text(verbatim: name)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.system(size: 12, weight: appearance == .wild ? .semibold : .medium))
        .padding(.horizontal, appearance.padding)
        .frame(maxWidth: maximumWidth, alignment: .leading)
        .frame(height: appearance.height)
    }
}

// MARK: - Group Tab Button

struct GroupTabButton: View {
    let name: String
    let isCurrent: Bool
    let action: () -> Void
    var onDropFiles: (([NSItemProvider]) -> Bool)? = nil

    @State private var isHovering = false
    @StateObject private var dragDwell = GroupDragDwell()
    @Environment(\.groupSelectionMotion) private var selectionMotion
    @Environment(\.groupTabAppearance) private var appearance
    var groupID: String? = nil
    var maximumWidth: CGFloat? = nil

    var body: some View {
        Button(action: action) {
            GroupTabLabel(name: name, selected: isCurrent, appearance: appearance, maximumWidth: maximumWidth)
            .foregroundColor(isCurrent && selectionMotion == nil ? Neu.sliderInk :
                                Neu.ink.opacity(appearance == .wild ? 1 : 0.78))
            .contentShape(RoundedRectangle(cornerRadius: appearance.radius,
                                           style: .continuous))
        }
        .buttonStyle(GroupTabStyle(selected: isCurrent, hovering: isHovering || dragDwell.isTargeted,
                                   sharedFill: selectionMotion != nil, onPress: { down in
            if let groupID { selectionMotion?.press(groupID, down: down) }
        }))
        .onHover { isHovering = $0 }
        .onDrop(of: AttachmentTransfer.dropTypes,
                delegate: GroupDragSwitchDelegate(dwell: dragDwell, isCurrent: isCurrent, action: action,
                                                  receive: onDropFiles))
        .onDisappear { dragDwell.cancel() }
    }
}

struct GroupAddTabButton: View {
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.groupTabAppearance) private var appearance

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: appearance == .wild ? 12 : 11,
                              weight: appearance == .wild ? .semibold : .regular))
                .foregroundColor(Neu.ink.opacity(appearance == .wild ? 1 : 0.70))
                .frame(width: appearance.height, height: appearance.height)
        }
        .buttonStyle(GroupTabStyle(selected: false, hovering: hovering))
        .onHover { hovering = $0 }
        .localizedAccessibilityLabel("新建槽位组")
    }
}

/// Pending selection only invalidates the small tab, never the editor grid.
struct GroupNavigationTab: View {
    @ObservedObject var gate: SlotNavigationGate
    let groupID: String
    let name: String
    let currentGroupID: String
    let action: () -> Void
    var onDropFiles: (([NSItemProvider]) -> Bool)? = nil
    var maximumWidth: CGFloat? = nil
    @Environment(\.groupSelectionMotion) private var motion

    var body: some View {
        let selected = (gate.requestedGroupID ?? currentGroupID) == groupID
        GroupTabButton(name: name, isCurrent: selected, action: {
            motion?.select(groupID)
            action()
        }, onDropFiles: onDropFiles, groupID: groupID, maximumWidth: maximumWidth)
            .accessibilityIdentifier("group-tab-\(groupID)")
            .accessibilityLabel(Text(verbatim: name))
            .localizedAccessibilityValue(selected ? "已选择" : "未选择")
            .help(name)
            .anchorPreference(key: GroupTabBoundsKey.self, value: .bounds) { [groupID: $0] }
    }
}

private struct GroupTabStyle: ButtonStyle {
    let selected: Bool
    let hovering: Bool
    var sharedFill = false
    var onPress: (Bool) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.groupTabAppearance) private var appearance

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: appearance.radius, style: .continuous)
        let fill = selected
            ? (sharedFill ? Color.clear : Neu.sliderFill.opacity(appearance.fillOpacity))
            : Neu.ink.opacity(hovering || configuration.isPressed ? 0.035 : 0.012)
        Group {
            if appearance == .wild {
                configuration.label.neuRaised(radius: appearance.radius,
                    pressed: configuration.isPressed, hovering: hovering,
                    fill: sharedFill ? AnyShapeStyle(Color.clear) : (selected ? Neu.selectedFill : nil),
                    pressAnimation: configuration.isPressed || reduceMotion ? nil : Anim.navigationFeedback)
            } else {
                configuration.label.background(shape.fill(fill))
                .overlay(shape.strokeBorder(
                selected ? (sharedFill ? Color.clear : Neu.sliderInk.opacity(0.09))
                         : Neu.ink.opacity(hovering ? 0.085 : 0.055), lineWidth: 0.55))
            }
        }
            .padding(.vertical, (GroupTabMetrics.hitHeight - appearance.height) / 2)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? appearance.pressScale : 1)
            .animation(reduceMotion ? nil : Anim.navigationFeedback, value: selected)
            .animation(reduceMotion ? nil : Anim.navigationFeedback, value: hovering)
            // Down is immediate. A short ease-out only settles the release.
            .animation(configuration.isPressed || reduceMotion ? nil : Anim.navigationFeedback,
                       value: configuration.isPressed)
            .onChange(of: configuration.isPressed, perform: onPress)
    }
}
