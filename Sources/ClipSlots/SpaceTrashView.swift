import AppKit
import ClipSlotsKit
import SwiftUI

struct SpaceTrashView: View {
    let storage: SpecialSlotStorage
    let scopeID: String
    let pageAssignments: [String: String]
    let livePageIDs: [String]
    let onClose: () -> Void
    let onRestore: () -> Void
    @State private var entries: [SpaceTrashEntry] = []
    @State private var selected = Set<String>()
    @State private var legacy: URL?
    @State private var loading = true
    @State private var busy = false
    @State private var pendingPurge: PurgeRequest?
    @State private var problem: String?

    private struct PurgeRequest: Identifiable {
        let id = UUID()
        let entries: [SpaceTrashEntry]
    }

    private var unavailable: Bool { loading || busy }
    private var allSelected: Bool { !entries.isEmpty && entries.count == selected.count }
    private var selection: [SpaceTrashEntry] { entries.filter { selected.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                AppLocalizedText("回收站").font(.system(size: 13, weight: .medium))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(WorkspaceSidebarStyle.secondary)
                .localizedAccessibilityLabel("关闭")
                .accessibilityIdentifier("space-trash-close")
            }
            .padding(.horizontal, 7)
            toolbar
            if let problem {
                Text(verbatim: problem).font(.system(size: 13)).foregroundStyle(.red)
                    .accessibilityIdentifier("space-trash-error")
            }
            if loading {
                ProgressView().controlSize(.small).padding(8)
            } else if entries.isEmpty {
                AppLocalizedText("回收站为空")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceSidebarStyle.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .accessibilityIdentifier("space-trash-empty")
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        LazyVStack(spacing: WorkspaceSidebarStyle.rowGap) {
                            ForEach(entries) { entry in
                                SpaceTrashRow(entry: entry, selected: selected.contains(entry.id), disabled: unavailable,
                                    toggle: { toggle(entry.id) }, restore: { perform([entry], purge: false) },
                                    purge: { requestPurge([entry]) })
                            }
                        }
                    }
                    .background(ScrollTrackAutoFade(initiallyHidden: true).frame(width: 0, height: 0))
                }
            }
            if let legacy {
                Button {
                    NSWorkspace.shared.open(legacy)
                } label: {
                    Label(localized: "在访达中查看旧归档", systemImage: "folder")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(WorkspaceSidebarStyle.secondary)
                .accessibilityIdentifier("space-trash-legacy")
            }
        }
        .padding(.top, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("space-trash-content")
        .task(id: livePageIDs) { await refresh() }
        .sheet(item: $pendingPurge) { request in
            purgeConfirmation(for: request)
        }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { selectAll; Spacer(minLength: 2); actions }
            VStack(alignment: .leading, spacing: 0) { selectAll; actions }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 7)
    }

    private var selectAll: some View {
        HStack(spacing: 5) {
            Button {
                selected = allSelected ? [] : Set(entries.map(\.id))
            } label: {
                HStack(spacing: 6) {
                    TrashCheckbox(mark: allSelected ? .checked : selected.isEmpty ? .empty : .mixed)
                    AppLocalizedText("全选")
                }
                .fixedSize()
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(unavailable || entries.isEmpty)
            .opacity(unavailable || entries.isEmpty ? 0.4 : 1)
            .accessibilityValue(AppInterfaceStrings.text(allSelected ? "已全选" : selected.isEmpty ? "未选中" : "部分选中"))
            .accessibilityIdentifier("space-trash-select-all")
            if !selected.isEmpty {
                Text(selected.count.formatted())
                    .foregroundStyle(WorkspaceSidebarStyle.secondary)
                    .accessibilityLabel(AppInterfaceStrings.format("已选 %d 项", arguments: [selected.count]))
                    .accessibilityIdentifier("space-trash-selection-count")
                    .fixedSize()
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 3) {
            Button(localized: "恢复") { perform(selection, purge: false) }
                .buttonStyle(TrashActionStyle())
                .disabled(unavailable || selected.isEmpty)
                .accessibilityIdentifier("space-trash-restore")
            Button(localized: "彻底删除") { requestPurge(selection) }
                .buttonStyle(TrashActionStyle(destructive: true))
                .disabled(unavailable || selected.isEmpty)
                .accessibilityIdentifier("space-trash-purge")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func purgeConfirmation(for request: PurgeRequest) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            AppLocalizedText("彻底删除所选条目？").font(.system(size: 16, weight: .medium))
            Text(verbatim: request.entries.count == 1 ? request.entries[0].title :
                 AppInterfaceStrings.format("已选 %d 项", arguments: [request.entries.count]))
                .font(.system(size: 13))
                .lineLimit(2)
            AppLocalizedText("彻底删除后无法恢复。")
                .font(.system(size: 13)).foregroundStyle(WorkspaceSidebarStyle.secondary)
            HStack(spacing: 8) {
                Spacer()
                Button(localized: "取消") { pendingPurge = nil }
                    .buttonStyle(TrashActionStyle(filled: true))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("space-trash-purge-cancel")
                Button(localized: "彻底删除") {
                    pendingPurge = nil
                    perform(request.entries, purge: true)
                }
                .buttonStyle(TrashActionStyle(destructive: true, filled: true))
                .accessibilityIdentifier("space-trash-purge-confirm")
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 320)
        .background(AppTheme.elevatedBackground)
    }

    @MainActor private func refresh() async {
        let storage = storage
        let result = await Task.detached(priority: .utility) {
            (storage.spaceTrashEntries(), storage.legacySpaceTrashLocation())
        }.value
        guard !Task.isCancelled else { return }
        entries = result.0.filter { (pageAssignments[$0.pageID] ?? WorkspaceTeamDirectory.personalID) == scopeID }
        selected.formIntersection(entries.map(\.id))
        legacy = scopeID == WorkspaceTeamDirectory.personalID ? result.1 : nil
        loading = false
    }

    private func toggle(_ id: String) {
        if !selected.insert(id).inserted { selected.remove(id) }
    }

    private func requestPurge(_ targets: [SpaceTrashEntry]) {
        guard !unavailable, !targets.isEmpty else { return }
        pendingPurge = .init(entries: targets)
    }

    private func perform(_ targets: [SpaceTrashEntry], purge: Bool) {
        guard !unavailable, !targets.isEmpty else { return }
        busy = true
        problem = nil
        let allowed = Set(targets.map(\.pageID))
        let storage = storage
        Task {
            defer { busy = false }
            let result = await Task.detached(priority: .userInitiated) {
                // A batch that contains a page and its separately deleted groups
                // restores the page before those groups so one click brings back both.
                let ordered = purge ? targets : targets.filter { $0.page != nil } + targets.filter { $0.page == nil }
                var failures: [String] = []
                var successes = 0
                for entry in ordered {
                    do {
                        if purge { try storage.purgeSpaceTrashEntry(id: entry.id, allowedPageIDs: allowed) }
                        else { try storage.restoreSpaceTrashEntry(id: entry.id, allowedPageIDs: allowed) }
                        successes += 1
                    } catch let error as SpaceTrashError {
                        failures.append(error.localizedDescription)
                    } catch {
                        NSLog("[ClipSlots] Space Trash: \(ApplicationDiagnostics.error(error))")
                        failures.append("回收站操作未完成，请重试。")
                    }
                }
                return (successes, failures)
            }.value
            if !purge && result.0 > 0 { onRestore() }
            await refresh()
            problem = result.1.first.map { AppInterfaceStrings.text($0) }
        }
    }
}

private struct SpaceTrashRow: View {
    let entry: SpaceTrashEntry
    let selected: Bool
    let disabled: Bool
    let toggle: () -> Void
    let restore: () -> Void
    let purge: () -> Void
    @State private var hovered = false
    @FocusState private var hasFocus: Bool

    private static let relativeDates = [AppInterfaceLanguage.chinese, .english].map { language in
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.locale = Locale(identifier: language == .english ? "en" : "zh_CN")
        return formatter
    }

    var body: some View {
        HStack(spacing: 3) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    TrashCheckbox(mark: selected ? .checked : .empty)
                    Text(verbatim: entry.title)
                        .font(WorkspaceSidebarStyle.rowTitleFont)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    AppLocalizedText { language in
                        let now = Date()
                        if now.timeIntervalSince(entry.removedAt) < 60 {
                            return language == .english ? "Just now" : "刚刚"
                        }
                        return Self.relativeDates[language == .english ? 1 : 0]
                            .localizedString(for: entry.removedAt, relativeTo: now)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceSidebarStyle.secondary)
                    .fixedSize()
                }
                .padding(.leading, 7)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .focused($hasFocus)
            .buttonStyle(.plain)
            .accessibilityLabel(entry.title)
            .accessibilityValue(AppInterfaceStrings.text(selected ? "已选中" : "未选中"))
            .accessibilityIdentifier("space-trash-row-\(entry.id)")
            .help(entry.page == nil ? "\(entry.originPage.name) · \(entry.title)" : entry.title)
            .contextMenu { actions }
            Menu { actions } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium))
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(hovered || hasFocus ? 1 : 0)
            .localizedAccessibilityLabel("更多")
        }
        .padding(.trailing, 4)
        .foregroundStyle(WorkspaceSidebarStyle.foreground)
        .background(hovered ? WorkspaceSidebarStyle.hover : .clear,
                    in: RoundedRectangle(cornerRadius: WorkspaceSidebarStyle.radius))
        .onHover { hovered = $0 }
        .disabled(disabled)
    }

    @ViewBuilder private var actions: some View {
        Button(localized: "恢复", action: restore)
        Button(role: .destructive, action: purge) { AppLocalizedText("彻底删除") }
    }
}

private struct TrashCheckbox: View {
    enum Mark { case empty, mixed, checked }
    let mark: Mark
    var body: some View {
        let box = RoundedRectangle(cornerRadius: 3)
        box
            .fill(mark == .empty ? .clear : WorkspaceSidebarStyle.foreground)
            .overlay { box.strokeBorder(WorkspaceSidebarStyle.secondary.opacity(mark == .empty ? 0.65 : 0), lineWidth: 1) }
            .overlay {
                if mark != .empty {
                    Image(systemName: mark == .checked ? "checkmark" : "minus")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(WorkspaceSidebarStyle.background)
                }
            }
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
    }
}

private struct TrashActionStyle: ButtonStyle {
    var destructive = false
    var filled = false
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12))
            .foregroundStyle(destructive ? CanvasSkin.tone(0xa4292b, 0xf27b7c) : WorkspaceSidebarStyle.foreground)
            .padding(.horizontal, filled ? 12 : 6)
            .frame(minHeight: 28)
            .background(configuration.isPressed ? WorkspaceSidebarStyle.pressed :
                            (filled || (hover && enabled)) ? WorkspaceSidebarStyle.hover : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.4)
            .onHover { hover = $0 }
    }
}
