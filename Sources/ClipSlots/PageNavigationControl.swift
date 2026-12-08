import SwiftUI
import ClipSlotsKit

/// The popover owns its interaction state so expanding a page does not
/// invalidate the editor grid. Content and selection still come from the store.
struct PageNavigationControl: View {
    @ObservedObject var store: SlotStoreObservable
    @ObservedObject private var gate: SlotNavigationGate
    let scope: String
    var onCreate: () -> Void
    var onRename: (String, String) -> Void
    var onDelete: (String, String) -> Void

    @State private var isPresented = false
    @State private var expandedPageId: String?
    @State private var isMultiSelecting = false
    @State private var selectedPageIds: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(store: SlotStoreObservable, scope: String = WorkspaceTeamDirectory.personalID, onCreate: @escaping () -> Void,
         onRename: @escaping (String, String) -> Void,
         onDelete: @escaping (String, String) -> Void) {
        self.store = store
        self.gate = store.transientUI.navigationGate
        self.scope = scope
        self.onCreate = onCreate
        self.onRename = onRename
        self.onDelete = onDelete
    }

    private var visiblePageID: String { gate.requestedPageID ?? store.currentPageId }
    private var pages: [SlotPage] {
        let assignments = WorkspaceTeamDirectory.shared.assignments(in: .space)
        return store.pages.filter { (assignments[$0.id] ?? WorkspaceTeamDirectory.personalID) == scope }
    }

    var body: some View {
        Button { isPresented.toggle() } label: {
            HStack(spacing: 7) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Neu.subtleInk)
                Text(pages.first(where: { $0.id == visiblePageID })?.name ?? "默认页面")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .frame(maxWidth: 136)
                Text("\(store.specialSlots.filter { $0.pageId == visiblePageID }.count)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(Neu.subtleInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .neuWell(radius: 7)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(Neu.subtleInk)
            }
            .foregroundColor(Neu.ink)
            .padding(.horizontal, 9)
            .frame(height: NeumorphicMetrics.actionHeight)
            .neuRaised(radius: NeumorphicMetrics.actionRadius)
        }
        .buttonStyle(PageNavigationButtonStyle())
        .fixedSize()
        .accessibilityIdentifier("page-navigation-trigger")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) { popover }
        .onChange(of: scope) { _ in isPresented = false; selectedPageIds.removeAll(); expandedPageId = nil }
    }

    private var popover: some View {
        // Build the page/group lookup once per update rather than filtering
        // the complete group index separately for every visible page row.
        let groupsByPage = Dictionary(grouping: store.specialSlots, by: \.pageId)
        // Disclosure changes the rows inside a stable scroll viewport. Resizing
        // the native popover on every animation tick also relays out its host.
        let largestGroupCount = groupsByPage.values.map(\.count).max() ?? 0
        let listHeight = min(300, max(72, CGFloat(pages.count * 39 + largestGroupCount * 33)))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.88))
                        .frame(width: 30, height: 30)
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(AppTheme.invertedOnAccentText)
                }
                Text("页面导航").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    dismissThen(onCreate)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .help("新建页面")
                .accessibilityIdentifier("page-navigation-create")
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 4)

            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(pages) { page in
                        let isCurrent = page.id == visiblePageID
                        let isExpanded = expandedPageId == page.id || (expandedPageId == nil && isCurrent)
                        let isSelected = selectedPageIds.contains(page.id)
                        let groups = groupsByPage[page.id] ?? []
                        Button {
                            if isMultiSelecting {
                                if isSelected { selectedPageIds.remove(page.id) }
                                else { selectedPageIds.insert(page.id) }
                            } else {
                                withAnimation(reduceMotion ? nil : Anim.navigationReveal) {
                                    expandedPageId = isExpanded ? "" : page.id
                                }
                                if !isExpanded { store.switchToPage(id: page.id, fromNavigation: true) }
                            }
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: isCurrent ? "folder.fill" : "folder")
                                    .font(.system(size: 12, weight: .medium))
                                    .frame(width: 18)
                                Text(page.name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(groups.count)")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                                if isMultiSelecting {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(isSelected ? AppTheme.minimalControlInk : .secondary)
                                } else {
                                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundColor(.secondary)
                                }
                            }
                            .foregroundColor(.primary)
                            .padding(.horizontal, 10)
                            .frame(height: 36)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isCurrent ? Color.primary.opacity(0.075) : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PageNavigationButtonStyle())
                        .accessibilityIdentifier("page-navigation-\(page.id)")

                        if isExpanded && !isMultiSelecting {
                            LazyVStack(spacing: 2) {
                                ForEach(groups) { group in
                                    let isCurrentGroup = group.id == (gate.requestedGroupID ?? store.currentSpecialSlotId)
                                    Button {
                                        isPresented = false
                                        store.switchSpecialSlot(id: group.id, fromNavigation: true)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Rectangle()
                                                .fill(isCurrentGroup ? AppTheme.minimalControlInk : Color.primary.opacity(0.10))
                                                .frame(width: 1, height: 24)
                                            Text(group.name)
                                                .font(.system(size: 11, weight: .medium))
                                                .lineLimit(1)
                                            Spacer()
                                            if isCurrentGroup {
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 8, weight: .bold))
                                            }
                                        }
                                        .foregroundColor(isCurrentGroup ? .primary : .secondary)
                                        .padding(.leading, 23)
                                        .padding(.trailing, 11)
                                        .frame(height: 31)
                                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isCurrentGroup ? Color.primary.opacity(0.07) : Color.clear))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(PageNavigationButtonStyle())
                                    .accessibilityIdentifier("page-navigation-group-\(group.id)")
                                }
                            }
                            .transition(.opacity)
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            .frame(height: listHeight)
            Divider()
            HStack(spacing: 10) {
                if isMultiSelecting {
                    Button(role: .destructive) {
                        for id in selectedPageIds { store.deletePage(id: id) }
                        finishSelection()
                    } label: { Label("删除 \(selectedPageIds.count)", systemImage: "trash") }
                    .disabled(selectedPageIds.isEmpty || selectedPageIds.count >= pages.count)
                    Button("取消", action: finishSelection)
                } else {
                    if pages.count > 1, let page = store.currentPage, pages.contains(where: { $0.id == page.id }) {
                        Button {
                            dismissThen { onRename(page.id, page.name) }
                        } label: { Label("重命名", systemImage: "pencil") }
                        Button(role: .destructive) {
                            isPresented = false
                            onDelete(page.id, page.name)
                        } label: { Label("删除", systemImage: "trash") }
                    }
                    Button {
                        selectedPageIds.removeAll()
                        withAnimation(reduceMotion ? nil : Anim.navigationReveal) { isMultiSelecting = true }
                    } label: { Label("多选", systemImage: "checkmark.circle") }
                }
                Spacer()
                Button {
                    isPresented = false
                    finishSelection()
                } label: { Text("完成").fontWeight(.semibold) }
            }
            .font(.system(size: 10.5))
            .buttonStyle(.borderless)
            .padding(.horizontal, 11)
            .padding(.bottom, 9)
        }
        .frame(width: 252)
        .tint(AppTheme.minimalControlInk)
        .accentColor(AppTheme.minimalControlInk)
    }

    private func dismissThen(_ action: @escaping () -> Void) {
        isPresented = false
        // Let the native popover finish closing before presenting the parent's
        // sheet; doing both in one SwiftUI update drops the sheet presentation.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: action)
    }

    private func finishSelection() {
        selectedPageIds.removeAll()
        withAnimation(reduceMotion ? nil : Anim.navigationReveal) { isMultiSelecting = false }
    }
}

private struct PageNavigationButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(configuration.isPressed || reduceMotion ? nil : Anim.navigationFeedback,
                       value: configuration.isPressed)
    }
}
