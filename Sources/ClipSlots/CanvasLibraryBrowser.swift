import AppKit
import Combine
import ClipSlotsKit

/// Library navigation and search never observe canvas pointer or viewport changes.
@MainActor final class CanvasLibraryBrowser: ObservableObject {
    enum Presentation: String, CaseIterable {
        case list, grid

        var title: String { self == .list ? "列表视图" : "网格视图" }
        var symbol: String { self == .list ? "list.bullet" : "square.grid.2x2" }
    }
    static let presentationPreferenceKey = "canvas.library.presentation"

    struct Entry: Identifiable, Equatable {
        let pageID: String
        let pageName: String
        let groupID: String
        let groupName: String
        let summary: SlotStorage.LibrarySummary
        var id: String { CanvasSlotLibraryPanel.rowKey(groupId: groupID, slot: summary.slot) }
        var title: String {
            if let label = summary.label, !label.isEmpty { return label }
            if let line = summary.preview.split(separator: "\n").first, !line.isEmpty { return String(line) }
            return summary.cover?.canvasDisplayName ?? "槽位 \(summary.slot)"
        }
        var payload: CanvasSlotDragPayload {
            .init(pageId: pageID, groupId: groupID, slot: summary.slot, name: title)
        }
    }
    struct Preview: Identifiable {
        let entry: Entry
        let content: SlotContent
        let attachment: SlotContent.SlotAttachment?
        let fileURL: URL?
        let text: String?
        var id: String { entry.id + (attachment?.id.uuidString ?? "") }
    }
    struct DirectoryRow: Identifiable {
        let group: SpecialSlot
        let depth: Int
        let hasChildren: Bool
        var id: String { group.id }
    }
    private final class Ticket: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    }
    @Published private(set) var pages: [SlotPage] = []
    @Published private(set) var groups: [SpecialSlot] = []
    @Published private(set) var groupCounts: [String: Int] = [:]
    @Published private(set) var collapsedGroups = Set<String>()
    @Published private(set) var entries: [Entry] = []
    @Published var pageID = ""
    @Published var groupID: String?
    @Published var query = ""
    @Published var scope = SlotSearchScope.global
    @Published var selection = Set<String>()
    @Published var attachmentEntryID: String?
    @Published var preview: Preview?
    @Published private(set) var presentation = Presentation(
        rawValue: UserDefaults.standard.string(forKey: CanvasLibraryBrowser.presentationPreferenceKey) ?? ""
    ) ?? .grid
    @Published private(set) var loading = false
    @Published var searchFocusTicket = 0
    var ownsKeyboard = false
    var privateGroup = SpecialSlotStorage.unfiledGroupId
    var reference: (([CanvasSlotDragPayload]) -> Void)?
    private var anchorID: String?
    private var focusID: String?
    private weak var store: SlotStoreObservable?
    private var subscriptions = Set<AnyCancellable>()
    private var ticket: Ticket?
    private var previewTask: Task<Void, Never>?
    #if DEBUG
    private(set) var completedReadGroups = Set<String>()
    #endif
    private let queue = DispatchQueue(label: "clipslots.library.browser", qos: .userInitiated)
    var selectedEntries: [Entry] { entries.filter { selection.contains($0.id) } }
    private var pageGroups: [SpecialSlot] { groups.filter { $0.pageId == pageID } }
    var directoryRows: [DirectoryRow] {
        let local = pageGroups
        let byID = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let branches = Dictionary(grouping: local) { group in
            var ancestor = group.parentGroupId
            var seen: Set<String> = [group.id]
            while let id = ancestor {
                guard seen.insert(id).inserted, let parent = byID[id] else { return nil as String? }
                ancestor = parent.parentGroupId
            }
            return group.parentGroupId
        }
        var result: [DirectoryRow] = []
        func append(_ children: [SpecialSlot], depth: Int) {
            for group in children {
                let descendants = branches[group.id] ?? []
                result.append(.init(group: group, depth: depth, hasChildren: !descendants.isEmpty))
                if !collapsedGroups.contains(group.id) { append(descendants, depth: depth + 1) }
            }
        }
        append(branches[nil] ?? [], depth: 0)
        return result
    }
    func toggleGroup(_ id: String) {
        if !collapsedGroups.insert(id).inserted { collapsedGroups.remove(id) }
    }
    func possibleParents(for group: SpecialSlot) -> [SpecialSlot] {
        let byID = Dictionary(pageGroups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return pageGroups.filter { candidate in
            var ancestor: String? = candidate.id
            var seen = Set<String>()
            while let id = ancestor {
                guard id != group.id, seen.insert(id).inserted, let item = byID[id] else { return false }
                ancestor = item.parentGroupId
            }
            return candidate.id != group.parentGroupId
        }
    }
    var title: String {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && scope == .global { return "搜索结果" }
        if groupID == privateGroup { return "未入库" }
        return groups.first { $0.id == groupID }?.name ?? "全部槽位"
    }
    func connect(store: SlotStoreObservable, canvas: CanvasStore) {
        guard self.store == nil else { return }
        self.store = store
        pageID = store.currentPageId
        Publishers.CombineLatest(store.$pages, store.$specialSlots).sink { [weak self] pages, groups in
            guard let self else { return }
            self.pages = pages.sorted { $0.order < $1.order }
            self.groups = groups.filter { !SpecialSlotStorage.isReservedGroupId($0.id) }
                .sorted { $0.order == $1.order ? $0.id < $1.id : $0.order < $1.order }
            if !pages.contains(where: { $0.id == self.pageID }) { self.pageID = self.pages.first?.id ?? "" }
            if let group = self.groupID, group != self.privateGroup, !self.groups.contains(where: { $0.id == group }) {
                self.groupID = nil
            }
            self.refresh()
        }.store(in: &subscriptions)
        Publishers.CombineLatest($query.removeDuplicates(), $scope.removeDuplicates())
            .debounce(for: .milliseconds(90), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        store.$canvasSlotRevision.dropFirst().sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        store.$slotsContentSignature.dropFirst().sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        store.$labels.dropFirst().sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        canvas.$activeProjectId.removeDuplicates().sink { [weak self] project in
            guard let self else { return }
            self.privateGroup = project == CanvasProject.defaultId ? SpecialSlotStorage.unfiledGroupId
                : SpecialSlotStorage.canvasGroupPrefix + project
            self.clear(); self.refresh()
        }.store(in: &subscriptions)
        Timer.publish(every: 2, on: .main, in: .common).autoconnect()
            .sink { [weak self, weak canvas] _ in
                if canvas?.isLibraryExpanded == true { self?.refresh(showLoading: false) }
            }.store(in: &subscriptions)
    }
    func navigate(page: String, group: String?) {
        pageID = page; groupID = group; query = ""; clear(); refresh()
        ownsKeyboard = true
    }
    func createGroup(name: String, page: String, parent: String?) {
        guard let store else { return }
        let storage = store.specialStorage
        mutateTree(parent: parent, select: true) {
            try storage.createSpecialSlot(name: name, pageId: page, parentGroupId: parent)
        }
    }
    func moveGroup(_ group: SpecialSlot, into parent: String?) {
        guard let store else { return }
        let storage = store.specialStorage
        mutateTree(parent: parent, select: false) { try storage.moveSpecialSlot(id: group.id, parentGroupId: parent) }
    }
    private func mutateTree(parent: String?, select: Bool, operation: @escaping () throws -> SpecialSlot) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result(catching: operation)
            DispatchQueue.main.async {
                guard let self, let store = self.store else { return }
                switch result {
                case .success(let group):
                    store.loadSpecialSlots()
                    var ancestor = parent
                    var seen = Set<String>()
                    while let id = ancestor, seen.insert(id).inserted {
                        self.collapsedGroups.remove(id)
                        ancestor = self.groups.first(where: { $0.id == id })?.parentGroupId
                    }
                    if select && self.pageID == group.pageId { self.navigate(page: group.pageId, group: group.id) }
                case .failure(let error):
                    store.transientUI.showToast(error.localizedDescription)
                }
            }
        }
    }
    func clear() {
        selection = []; anchorID = nil; focusID = nil; attachmentEntryID = nil; preview = nil
        previewTask?.cancel()
    }
    func deactivate() { clear(); ownsKeyboard = false }
    func focusSearch() { ownsKeyboard = true; searchFocusTicket += 1 }
    func setPresentation(_ value: Presentation) {
        guard presentation != value else { return }
        if attachmentEntryID != nil { attachmentEntryID = nil }
        presentation = value
        UserDefaults.standard.set(value.rawValue, forKey: Self.presentationPreferenceKey)
    }
    func refresh(showLoading: Bool = true) {
        guard let store else { return }
        ticket?.cancel()
        let current = Ticket(); ticket = current
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let global = !query.isEmpty && scope == .global
        let selectedGroup = groupID, selectedPage = pageID
        let pageNames = Dictionary(uniqueKeysWithValues: pages.map { ($0.id, $0.name) })
        let privateID = privateGroup
        let roots = groups.filter { global || $0.pageId == selectedPage }.map { group in
            SlotGlobalSearchGroup(pageId: group.pageId, pageName: pageNames[group.pageId] ?? "",
                pageOrder: pages.first { $0.id == group.pageId }?.order ?? 0,
                groupId: group.id, groupName: group.name, groupOrder: group.order,
                storageRoot: store.canvasStorage(groupId: group.id), slotCount: max(1, store.config.slots))
        }
        let privateRoot = store.canvasStorage(groupId: privateID)
        let includePrivate = selectedGroup == privateID || global
        if showLoading { loading = true }
        queue.async { [weak self] in
            let contentRoots = roots.filter { global || (selectedGroup == nil || $0.groupId == selectedGroup) }
            var matches: Set<String>?
            if !query.isEmpty {
                let expanded = SlotGlobalSearchWorker.expand(contentRoots, query: query, filter: .all,
                    isCancelled: { current.isCancelled })
                guard expanded.isComplete else { return }
                matches = Set(expanded.results.map { CanvasSlotLibraryPanel.rowKey(groupId: $0.groupId, slot: $0.slot) })
            }
            var result: [Entry] = []
            var counts: [String: Int] = [:]
            for root in roots {
                guard !current.isCancelled else { return }
                let values = root.storageRoot.slotStorage(for: root.groupId).librarySummaries(slotCount: root.slotCount)
                if root.pageId == selectedPage { counts[root.groupId] = values.values.filter { !$0.isEmpty }.count }
                guard global || selectedGroup == nil || root.groupId == selectedGroup else { continue }
                for summary in values.values.sorted(by: { $0.slot < $1.slot }) where !summary.isEmpty {
                    let entry = Entry(pageID: root.pageId, pageName: root.pageName,
                                      groupID: root.groupId, groupName: root.groupName, summary: summary)
                    if matches == nil || matches?.contains(entry.id) == true { result.append(entry) }
                }
            }
            if includePrivate {
                let values = privateRoot.slotStorage(for: privateID).librarySummaries(slotCount: SpecialSlotStorage.unfiledCapacity)
                for summary in values.values.sorted(by: { $0.slot < $1.slot }) where !summary.isEmpty {
                    let entry = Entry(pageID: selectedPage, pageName: pageNames[selectedPage] ?? "",
                                      groupID: privateID, groupName: "未入库", summary: summary)
                    if query.isEmpty || (entry.title + summary.preview + summary.attachments.map(\.name).joined())
                        .localizedCaseInsensitiveContains(query) { result.append(entry) }
                }
            }
            DispatchQueue.main.async {
                guard !current.isCancelled, let self else { return }
                #if DEBUG
                self.completedReadGroups.formUnion(contentRoots.map(\.groupId))
                #endif
                if self.groupCounts != counts { self.groupCounts = counts }
                if self.entries != result {
                    self.entries = result
                    self.selection.formIntersection(Set(result.map(\.id)))
                    if let id = self.attachmentEntryID, !result.contains(where: { $0.id == id }) { self.attachmentEntryID = nil }
                }
                self.loading = false
            }
        }
    }
    func select(_ entry: Entry, modifiers: NSEvent.ModifierFlags = []) {
        ownsKeyboard = true; attachmentEntryID = nil
        focusID = entry.id
        if modifiers.contains(.shift), let anchorID,
           let start = entries.firstIndex(where: { $0.id == anchorID }),
           let end = entries.firstIndex(where: { $0.id == entry.id }) {
            selection.formUnion(entries[min(start, end)...max(start, end)].map(\.id))
        } else if !modifiers.intersection([.command, .control]).isEmpty {
            if !selection.insert(entry.id).inserted { selection.remove(entry.id) }
            anchorID = entry.id
        } else { selection = [entry.id]; anchorID = entry.id }
    }
    func open(_ entry: Entry, attachment: SlotContent.SlotAttachment? = nil) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["CLIPSLOTS_IMAGE_FILL_PROBE"] == "1" {
            NSLog("[ImageFill] browser open %@", entry.id)
        }
        #endif
        guard let store else { return }
        ownsKeyboard = true; attachmentEntryID = nil
        previewTask?.cancel()
        let root = store.canvasStorage(groupId: entry.groupID)
        let aliases = CanvasVideoAsset.shared
        previewTask = Task { @MainActor [weak self] in
            let prepared = await Task.detached(priority: .userInitiated) { () -> (SlotContent, URL?, String?)? in
                guard let content = root.getOrUnknown(entry.summary.slot, in: entry.groupID) else { return nil }
                let media = attachment ?? entry.summary.cover
                let file = media?.canvasLocalURL.map { aliases.url(for: $0, fileName: media?.name ?? "") }
                let text = attachment.flatMap { attachment -> String? in
                    let ext = (attachment.name as NSString).pathExtension.lowercased()
                    guard attachment.type == .text || ["txt", "md", "json", "csv", "swift", "py", "js"].contains(ext),
                          let data = attachment.resolveData() else { return nil }
                    return String(data: data, encoding: .utf8)
                }
                return (content, file, text)
            }.value
            guard !Task.isCancelled, let self, let prepared else { return }
            #if DEBUG
            if ProcessInfo.processInfo.environment["CLIPSLOTS_IMAGE_FILL_PROBE"] == "1" {
                NSLog("[ImageFill] browser preview ready %@", entry.id)
            }
            #endif
            self.preview = .init(entry: entry, content: prepared.0, attachment: attachment, fileURL: prepared.1, text: prepared.2)
        }
    }
    func stepPreview(_ direction: Int) {
        guard let preview, let index = entries.firstIndex(where: { $0.id == preview.entry.id }), !entries.isEmpty else { return }
        open(entries[(index + direction + entries.count) % entries.count])
    }
    func handleKey(_ event: NSEvent, columns: Int) -> Bool {
        guard event.type == .keyDown else { return false }
        if event.keyCode == 3, event.modifierFlags.contains(.command) { focusSearch(); return true }
        guard ownsKeyboard else { return false }
        if event.keyCode == 53 {
            if preview != nil { preview = nil }
            else if attachmentEntryID != nil { attachmentEntryID = nil }
            else { clear(); ownsKeyboard = false }
            return true
        }
        if preview != nil {
            if event.keyCode == 123 { stepPreview(-1) }
            if event.keyCode == 124 { stepPreview(1) }
            return true
        }
        if (NSApp.keyWindow?.firstResponder as? NSTextView)?.isEditable == true { return false }
        if event.keyCode == 49, let selected = selectedEntries.first { open(selected); return true }
        if event.keyCode == 0, event.modifierFlags.contains(.command) { selection = Set(entries.map(\.id)); return true }
        let delta: Int
        switch event.keyCode {
        case 123: delta = -1
        case 124: delta = 1
        case 125: delta = presentation == .list ? 1 : columns
        case 126: delta = presentation == .list ? -1 : -columns
        default: return true // Library focus must not delete or undo canvas nodes.
        }
        guard !entries.isEmpty else { return true }
        let index = entries.firstIndex(where: { $0.id == focusID }) ?? (delta > 0 ? -1 : entries.count)
        select(entries[min(max(index + delta, 0), entries.count - 1)], modifiers: event.modifierFlags)
        return true
    }
}
