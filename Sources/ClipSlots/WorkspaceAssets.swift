import SwiftUI
import AppKit
import QuickLook
import UniformTypeIdentifiers
import ClipSlotsKit

/// Window-scoped navigation. Picking an asset source never sends a workspace navigation request.
@MainActor final class WorkspaceAssets: ObservableObject {
    enum Source: String, CaseIterable { case canvas = "Canvas", cinemap = "Cinemap" }
    enum CanvasTab: String, CaseIterable {
        case library, templates, history
        var title: String {
            switch self {
            case .history: "生成历史"
            case .library: "素材库"
            case .templates: "工作流"
            }
        }
    }

    enum Category: String, CaseIterable, Codable {
        case all, scenes, templates, video, reference, screenshot, model, audio, favorites
        var title: String {
            switch self {
            case .all: return "全部"
            case .scenes: return "场景"
            case .templates: return "白模"
            case .video: return "影片"
            case .reference: return "参考"
            case .screenshot: return "截图"
            case .model: return "3D"
            case .audio: return "音频"
            case .favorites: return "收藏"
            }
        }
        var symbol: String {
            switch self {
            case .all: return "square.grid.2x2"
            case .scenes: return "cube.transparent"
            case .templates, .model: return "cube"
            case .video: return "film"
            case .reference: return "photo.on.rectangle"
            case .screenshot: return "camera"
            case .audio: return "waveform"
            case .favorites: return "star"
            }
        }
    }
    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        let category: Category
        var file: URL?
        var cover: URL?
        var starter: String?

        var canAddToCanvas: Bool {
            guard let file else { return false }
            return [.image, .movie, .audio, .plainText].contains { file.assetType?.conforms(to: $0) == true }
        }
    }
    struct Reference: Identifiable, Equatable {
        let id: String
        let title: String
        let text: String?
        let files: [URL]
    }
    private struct LocalFile: Codable {
        let id: String
        let category: Category
        let bookmark: Data
    }
    private struct Index: Codable {
        var files: [LocalFile] = []
        var favorites = Set<String>()
    }
    private let displayPreference = "cinemap.library.presentation"
    let canvasBrowser = CanvasLibraryBrowser()
    @Published private(set) var source: Source = .canvas
    @Published var canvasTab: CanvasTab = .library
    @Published private(set) var templateFocus: TemplateFocus?
    struct TemplateFocus: Equatable {
        let templateID: UUID
        let token = UUID()
    }
    func showSavedTemplate(_ id: UUID) {
        select(.canvas)
        templateQuery = ""
        canvasTab = .templates
        templateFocus = TemplateFocus(templateID: id)
    }
    @Published var historyQuery = ""
    @Published var templateQuery = ""
    @Published var historyFilter: CanvasGenerationAsset.Kind?
    @Published var historyPresentation = CanvasLibraryBrowser.Presentation.grid
    @Published var query = ""
    @Published var category: Category = .all
    @Published var presentation = CanvasLibraryBrowser.Presentation.grid {
        didSet { UserDefaults.standard.set(presentation.rawValue, forKey: displayPreference) }
    }
    @Published private(set) var catalogue: [Item] = []
    @Published private(set) var localFiles: [Item] = []
    @Published private(set) var favorites = Set<String>()
    @Published private(set) var references: [Reference] = []
    @Published private(set) var loading = false
    @Published private(set) var loadError: String?
    private var refreshTask: Task<Void, Never>?
    private var index = Index()
    private var indexURL: URL?
    private var indexReadFailed = false

    var items: [Item] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (localFiles + catalogue).filter { item in
            (category == .all || item.category == category || (category == .favorites && favorites.contains(item.id)))
                && (term.isEmpty || item.title.localizedCaseInsensitiveContains(term))
        }
    }

    init() {
        if let saved = UserDefaults.standard.string(forKey: displayPreference),
           let mode = CanvasLibraryBrowser.Presentation(rawValue: saved) { presentation = mode }
    }

    func open(from workspace: WorkspaceMode, canvas: CanvasStore) {
        select(workspace == .cinemap ? .cinemap : .canvas)
        if workspace != .cinemap { showCanvasTab(.library) }
        canvas.isLibraryExpanded = true
    }

    func openWorkflows(canvas: CanvasStore) {
        select(.canvas)
        showCanvasTab(.templates)
        canvas.isLibraryExpanded = true
    }

    func followWorkspace(_ workspace: WorkspaceMode, canvas: CanvasStore) {
        guard canvas.isLibraryExpanded, workspace.usesCanvasNavigation else { return }
        select(workspace == .cinemap ? .cinemap : .canvas)
    }

    private func showCanvasTab(_ tab: CanvasTab) {
        guard canvasTab != tab else { return }
        canvasBrowser.ownsKeyboard = false
        canvasTab = tab
    }

    func select(_ value: Source) {
        guard value != source else { return }
        canvasBrowser.ownsKeyboard = false
        source = value
    }

    func connect(root: URL) {
        let url = root.appendingPathComponent("cinemap-original/asset-library.json")
        guard indexURL == nil else { return }
        indexURL = url
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            index = try JSONDecoder().decode(Index.self, from: Data(contentsOf: url))
            favorites = index.favorites
            localFiles = resolve(index.files)
        } catch {
            indexReadFailed = true
            loadError = "无法读取 Cinemap 本机素材索引"
        }
    }

    func refresh(load: @escaping () async throws -> [Item]) {
        guard refreshTask == nil else { return }
        if catalogue.isEmpty { loading = true }
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.refreshTask = nil; self.loading = false }
            do {
                let result = try await load()
                if self.catalogue != result { self.catalogue = result }
                self.loadError = self.indexReadFailed ? "无法读取 Cinemap 本机素材索引" : nil
            } catch {
                self.loadError = error.localizedDescription
            }
        }
    }

    @discardableResult
    func register(_ urls: [URL], exported: Bool = false) throws -> Int {
        var next = index
        var known = Set(localFiles.compactMap { $0.file?.standardizedFileURL })
        var added: [Item] = []
        for url in urls.map(\.standardizedFileURL) {
            guard url.isFileURL, !known.contains(url),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let category = Self.category(for: url, exported: exported) else { continue }
            let id = "file:\(UUID().uuidString)"
            let bookmark = try url.bookmarkData(options: .minimalBookmark)
            next.files.insert(.init(id: id, category: category, bookmark: bookmark), at: 0)
            added.insert(.init(id: id, title: url.lastPathComponent, category: category, file: url), at: 0)
            known.insert(url)
        }
        guard !added.isEmpty else { return 0 }
        try save(next)
        localFiles.insert(contentsOf: added, at: 0)
        return added.count
    }

    func toggleFavorite(_ item: Item) throws {
        var next = index
        if !next.favorites.insert(item.id).inserted { next.favorites.remove(item.id) }
        try save(next)
        favorites = next.favorites
    }

    func removeLink(_ item: Item) throws {
        var next = index
        next.files.removeAll { $0.id == item.id }
        next.favorites.remove(item.id)
        try save(next)
        localFiles.removeAll { $0.id == item.id }
        favorites = next.favorites
    }

    func pin(_ additions: [Reference]) {
        guard !additions.isEmpty else { return }
        let ids = Set(additions.map(\.id))
        references = additions + references.filter { !ids.contains($0.id) }
    }

    func unpin(_ reference: Reference) { references.removeAll { $0.id == reference.id } }

    func pinSlots(_ payloads: [CanvasSlotDragPayload], store: SlotStoreObservable) {
        let targets = payloads.map { payload in (payload, store.canvasStorage(groupId: payload.groupId)) }
        Task {
            let additions = await Task.detached(priority: .userInitiated) { () -> [Reference] in
                targets.compactMap { payload, storage in
                    guard let content = storage.getOrUnknown(payload.slot, in: payload.groupId) else { return nil }
                    let attachmentIDs = payload.attachmentIDs
                    let attachments = content.attachments.filter { attachmentIDs?.contains($0.id) ?? true }
                    let files = attachments.compactMap { attachment in
                        attachment.canvasLocalURL.map { CanvasVideoAsset.shared.url(for: $0, fileName: attachment.name) }
                    }
                    let primary = attachmentIDs == nil ? content.primaryFileURL.map { [$0] } ?? [] : []
                    let text = attachmentIDs == nil ? content.plainText : nil
                    var unique = Set<URL>()
                    let allFiles = (primary + files).filter { unique.insert($0).inserted }
                    guard text?.isEmpty == false || !allFiles.isEmpty else { return nil }
                    let id = CanvasSlotLibraryPanel.rowKey(groupId: payload.groupId, slot: payload.slot)
                        + (attachmentIDs?.map(\.uuidString).joined() ?? "")
                    return .init(id: id, title: payload.name, text: text, files: allFiles)
                }
            }.value
            guard !additions.isEmpty else {
                store.transientUI.showToast("未找到可添加的槽位内容")
                return
            }
            pin(additions)
            if source == .canvas { store.transientUI.showToast("已添加到 Cinemap 参考") }
        }
    }

    private func save(_ next: Index) throws {
        guard let indexURL, !indexReadFailed else { throw ModelWorkspaceError.invalid("无法更新 Cinemap 本机素材索引") }
        try FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: indexURL, options: .atomic)
        index = next
    }

    private func resolve(_ records: [LocalFile]) -> [Item] {
        records.compactMap { record in
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: record.bookmark, options: [.withoutUI, .withoutMounting],
                                     relativeTo: nil, bookmarkDataIsStale: &stale),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return .init(id: record.id, title: url.lastPathComponent, category: record.category, file: url)
        }
    }

    private static func category(for url: URL, exported: Bool) -> Category? {
        if ["glb", "gltf", "obj", "usdz", "stl"].contains(url.pathExtension.lowercased()) { return .model }
        guard let type = url.assetType else { return nil }
        if type.conforms(to: .movie) { return .video }
        if type.conforms(to: .image) { return exported ? .screenshot : .reference }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .plainText) && !exported { return .reference }
        return nil
    }
}

extension URL {
    fileprivate var assetType: UTType? { UTType(filenameExtension: pathExtension) }
}

struct WorkspaceAssetSourcePicker: View {
    @ObservedObject var assets: WorkspaceAssets
    var body: some View {
        HStack(spacing: 8) {
            ForEach(WorkspaceAssets.Source.allCases, id: \.self) { source in
                let selected = assets.source == source
                Button { assets.select(source) } label: {
                    Text(verbatim: source.rawValue).font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: .infinity).frame(height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceAssetChromeButtonStyle(radius: 999, selected: selected))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("workspace-assets-source-\(source.rawValue.lowercased())")
            }
        }
        .padding(3)
        .background(LibraryAppearance.segment, in: Capsule())
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WorkspaceAssetChromeButtonStyle: ButtonStyle {
    var radius: CGFloat = 7
    var selected = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected || hovering || configuration.isPressed
                             ? LibraryAppearance.ink : LibraryAppearance.secondary)
            .background(configuration.isPressed ? WorkspaceSidebarStyle.pressed
                        : selected ? LibraryAppearance.raised : hovering ? WorkspaceSidebarStyle.hover : .clear,
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovering = enabled && $0 }
    }
}

struct WorkspaceAssetSearchWell<Content: View>: View {
    let focused: Bool
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(LibraryAppearance.secondary)
                .accessibilityHidden(true)
            content()
        }
        .font(.system(size: 14))
        .padding(.leading, 11).padding(.trailing, 5)
        .frame(height: 36)
        .background(LibraryAppearance.field, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: 8).strokeBorder(LibraryAppearance.secondary, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct CinemapAssetCollection: View {
    @ObservedObject var assets: WorkspaceAssets
    let workspace: WorkspaceMode
    let onRefresh: () -> Void
    let onOpen: (WorkspaceAssets.Item) -> Void
    let onUseFile: ((URL) -> Void)?
    let onPinFile: (WorkspaceAssets.Item, URL) -> Void
    @State private var preview: URL?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(WorkspaceAssets.Category.allCases, id: \.self) { category in
                        let selected = assets.category == category
                        Button { assets.category = category } label: {
                            AppLocalizedText(category.title)
                                .font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 9).frame(height: 28)
                                .contentShape(Rectangle())
                        }.buttonStyle(WorkspaceAssetChromeButtonStyle(radius: 999, selected: selected))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("cinemap-asset-category-\(category.rawValue)")
                    }
                }.padding(.horizontal, 16)
            }
            HStack(spacing: 3) {
                Text(assets.items.count.formatted()).font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(LibraryAppearance.secondary)
                Spacer()
                ForEach(CanvasLibraryBrowser.Presentation.allCases, id: \.self) { mode in
                    icon(mode.symbol, label: mode.title, selected: assets.presentation == mode) {
                        assets.presentation = mode
                    }.accessibilityIdentifier("cinemap-asset-mode-\(mode.rawValue)")
                }
                icon("plus", label: "添加本机素材", action: chooseFiles)
                    .accessibilityIdentifier("cinemap-asset-import")
            }.padding(.horizontal, 16)
            if assets.items.isEmpty {
                VStack(spacing: 9) {
                    if assets.loading { ProgressView().controlSize(.small) }
                    else { Image(systemName: assets.category.symbol).font(.system(size: 23, weight: .light)) }
                    Text(assets.loadError ?? (assets.loading ? "正在读取…" : "没有相关素材")).font(.system(size: 12))
                    if assets.loadError != nil { Button("重试", action: onRefresh).buttonStyle(.plain) }
                }
                .foregroundStyle(LibraryAppearance.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 75)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(assets.presentation == .list ? .flexible() : .adaptive(minimum: 145), spacing: 8)],
                              spacing: assets.presentation == .list ? 4 : 8) {
                        ForEach(assets.items) { item in itemCell(item) }
                    }.padding(.horizontal, 16).padding(.bottom, 10)
                        .background(ScrollTrackAutoFade(initiallyHidden: true).frame(width: 0, height: 0))
                }
            }
        }
        .buttonStyle(.plain)
        .onAppear(perform: onRefresh)
        .quickLookPreview($preview)
        .alert("无法完成素材操作", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private func itemCell(_ item: WorkspaceAssets.Item) -> some View {
        let list = assets.presentation == .list
        let add = item.canAddToCanvas && workspace == .canvas ? onUseFile : nil
        return Button {
            if let file = item.file { preview = file }
            else { onOpen(item) }
        } label: {
            let layout = list ? AnyLayout(HStackLayout(spacing: 9)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
            layout {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(LibraryAppearance.empty)
                    if let cover = item.cover, cover.isFileURL {
                        WorkspaceAssetThumbnail(file: cover, fallback: item.category.symbol)
                    } else if let file = item.file, item.category == .reference || item.category == .screenshot || item.category == .video {
                        WorkspaceAssetThumbnail(file: file, fallback: item.category.symbol)
                    } else {
                        Image(systemName: item.category.symbol).font(.system(size: list ? 15 : 24, weight: .light))
                            .foregroundStyle(LibraryAppearance.secondary)
                    }
                }
                .frame(maxWidth: list ? 42 : .infinity).frame(height: list ? 31 : 91)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                HStack(spacing: 4) {
                    Text(verbatim: item.title).font(.system(size: 12)).lineLimit(1)
                    Spacer(minLength: 0)
                    if assets.favorites.contains(item.id) { Image(systemName: "star.fill").font(.system(size: 9)) }
                }.padding(.horizontal, 2)
            }
                .padding(5)
                .padding(.trailing, list && add != nil ? 30 : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(CanvasSlotControlStyle(renderScale: 1, radius: 7))
        .help(item.title)
        .accessibilityIdentifier("cinemap-asset-\(item.id)")
        .overlay(alignment: list ? .trailing : .topTrailing) {
            if let file = item.file, let add {
                icon("plus", label: "添加到当前画布") { add(file) }
                    .background(LibraryAppearance.surface, in: RoundedRectangle(cornerRadius: 6))
                    .padding(6)
                    .accessibilityIdentifier("cinemap-asset-add-\(item.id)")
            }
        }
        .contextMenu {
            if let file = item.file {
                Button("预览") { preview = file }
                if let add { Button("添加到当前画布") { add(file) } }
                if workspace == .cinemap && item.category != .model {
                    Button("添加到 Cinemap 参考") {
                        onPinFile(item, file)
                    }
                }
                Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            } else {
                Button(item.category == .templates ? "用此白模新建场景" : "在 Cinemap 打开") { onOpen(item) }
            }
            Button(assets.favorites.contains(item.id) ? "取消收藏" : "收藏") {
                do { try assets.toggleFavorite(item) } catch { self.error = error.localizedDescription }
            }
            if item.id.hasPrefix("file:") {
                Button("从素材库移除") {
                    do { try assets.removeLink(item) } catch { self.error = error.localizedDescription }
                }
            }
        }
        .accessibilityAction(named: Text("添加到当前画布")) {
            if let file = item.file { add?(file) }
        }
    }

    private func icon(_ symbol: String, label: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                .frame(width: 26, height: 24)
                .background(selected ? LibraryAppearance.control : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }.buttonStyle(CanvasSlotControlStyle(renderScale: 1, radius: 5))
            .localizedHelp(label).localizedAccessibilityLabel(label)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .movie, .audio, .plainText] +
            ["glb", "gltf", "obj", "usdz", "stl"].compactMap { UTType(filenameExtension: $0) }
        let finish: (NSApplication.ModalResponse) -> Void = { answer in
            guard answer == .OK else { return }
            do {
                if try assets.register(panel.urls) > 0 {
                    assets.query = ""; assets.category = .all
                }
            } catch { self.error = error.localizedDescription }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) }
        else { panel.begin(completionHandler: finish) }
    }
}

struct WorkspaceAssetThumbnail: View {
    let file: URL
    let fallback: String
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: fallback).font(.system(size: 15)).foregroundStyle(LibraryAppearance.secondary) }
        }.task(id: file) {
            image = nil
            let result: NSImage? = await withCheckedContinuation { continuation in
                ThumbnailProvider.shared.thumbnail(for: file, cacheKey: "workspace-asset:\(file.path)",
                    size: CGSize(width: 240, height: 146)) { image, _ in continuation.resume(returning: image) }
            }
            if !Task.isCancelled { image = result }
        }
    }
}

struct CinemapWorkspaceWithAssets: View {
    @ObservedObject var canvas: CanvasStore
    let assets: WorkspaceAssets
    let store: SlotStoreObservable
    @ObservedObject var owner: CinemapWorkspaceOwner
    let root: URL
    let onRefresh: () -> Void
    let onOpen: (WorkspaceAssets.Item) -> Void
    @State private var resizeStart: CGFloat?
    @State private var liveWidth: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let available = max(0, proxy.size.width - min(288, proxy.size.width * 0.44))
            let width = CanvasLibraryLayout.width(preferred: liveWidth ?? canvas.libraryPreferredWidth,
                available: canvas.isLibraryMaximized ? proxy.size.width : available, maximized: canvas.isLibraryMaximized)
            HStack(spacing: 0) {
                if canvas.isLibraryExpanded {
                    CanvasSlotLibraryPanel(store: store, canvas: canvas, onDragChanged: { _, _ in },
                        onDropSlot: { _, _ in }, archiveDrag: nil, onReorder: { _, _, _ in },
                        browser: assets.canvasBrowser, availableSize: proxy.size,
                        panelFrame: CGRect(x: 0, y: 0, width: width, height: proxy.size.height),
                        onResize: { delta, ended in
                            let start = resizeStart ?? width
                            if ended {
                                canvas.libraryPreferredWidth = CanvasLibraryLayout.width(preferred: start + delta.width, available: available)
                                resizeStart = nil; liveWidth = nil
                            } else {
                                resizeStart = start; liveWidth = start + delta.width
                            }
                        }, workspaceAssets: assets, workspace: .cinemap,
                        refreshCinemap: onRefresh, onCinemapItem: onOpen, onPinSlots: {
                            canvas.isLibraryMaximized = false
                            assets.pinSlots($0, store: store)
                        }, allowsSlotDrag: false)
                    .frame(width: width, alignment: .leading)
                    .zIndex(1)
                }
                CinemapWorkspaceView(owner: owner, root: root)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(!owner.allProjectsPresented)
                    .accessibilityHidden(owner.allProjectsPresented)
                    .overlay(alignment: .topTrailing) {
                        if !owner.allProjectsPresented {
                            CinemapAssetReferences(assets: assets).padding(.top, 52).padding(.trailing, 12)
                        }
                    }
                    .overlay {
                        if owner.allProjectsPresented { CinemapProjectDirectory(owner: owner, root: root) }
                    }
            }
        }
    }
}

private struct CinemapProjectDirectory: View {
    @ObservedObject var owner: CinemapWorkspaceOwner
    @ObservedObject private var teams = WorkspaceTeamDirectory.shared
    let root: URL
    @State private var projects: [WorkspaceProjectTile] = []
    @State private var loadedScope: String?
    @State private var failure: String?
    @State private var loading = true
    @State private var newProject: AppNamingRequest?

    var body: some View {
        WorkspaceProjectDirectoryView(projects: loadedScope == teams.activeID ? projects : [],
                                      mode: .cinemap, workspaceName: teams.activeTeam?.name,
                                      loading: loading, failure: failure,
                                      onOpen: owner.openLibraryScene, onCreate: promptCreate)
            .task(id: "\(teams.activeID):\(owner.projectDirectoryRevision)") {
                let scope = teams.activeID
                loading = true
                failure = nil
                do {
                    let loaded = try await owner.directoryProjects(root: root, workspaceID: scope)
                    guard !Task.isCancelled, scope == teams.activeID else { return }
                    projects = loaded
                    loadedScope = scope
                } catch {
                    guard !Task.isCancelled, scope == teams.activeID else { return }
                    failure = "项目列表读取失败，请重试。"
                }
                loading = false
            }
            .sheet(item: $newProject) { request in
                AppNamingSheet(request: request, onClose: { newProject = nil })
            }
    }

    private func promptCreate() {
        newProject = AppNamingRequest(title: "新建世界", placeholder: "输入项目名称",
                                      confirmTitle: "新建", icon: "cube") { name in
            Task {
                do { try await owner.createLibraryScene(starter: "blank", name: name, root: root) }
                catch { failure = error.localizedDescription }
            }
        }
    }
}

/// One-click references stay alongside the active Cinemap scene.
struct CinemapAssetReferences: View {
    @ObservedObject var assets: WorkspaceAssets
    @State private var expanded = true
    @State private var preview: URL?
    var body: some View {
        if !assets.references.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Button { expanded.toggle() } label: {
                    HStack {
                        Image(systemName: "pin")
                        Text("参考")
                        Text(assets.references.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 9))
                    }.frame(maxWidth: .infinity, minHeight: 22).contentShape(Rectangle())
                }
                .accessibilityIdentifier("cinemap-reference-toggle")
                if expanded {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(assets.references) { reference in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(verbatim: reference.title).fontWeight(.semibold).lineLimit(1)
                                        Spacer()
                                        Button { assets.unpin(reference) } label: {
                                            Image(systemName: "xmark").frame(width: 22, height: 22).contentShape(Rectangle())
                                        }.localizedAccessibilityLabel("移除参考")
                                    }
                                    if let text = reference.text {
                                        Text(verbatim: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    ForEach(reference.files, id: \.self) { file in
                                        Button { preview = file } label: {
                                            if file.assetType?.conforms(to: .image) == true {
                                                WorkspaceAssetThumbnail(file: file, fallback: "photo")
                                                    .frame(maxWidth: .infinity, maxHeight: 104)
                                            } else {
                                                Label(file.lastPathComponent, systemImage: "doc").lineLimit(1)
                                            }
                                        }.help(file.lastPathComponent)
                                    }
                                }
                                .padding(8).background(LibraryAppearance.empty, in: RoundedRectangle(cornerRadius: 6))
                                .accessibilityIdentifier("cinemap-reference-\(reference.id)")
                            }
                        }
                    }.frame(maxHeight: 320)
                }
            }
            .font(.system(size: 12)).foregroundStyle(LibraryAppearance.ink)
            .buttonStyle(.plain)
            .padding(9).frame(width: 216)
            .background(LibraryAppearance.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(LibraryAppearance.control).allowsHitTesting(false) }
            .quickLookPreview($preview)
            .onChange(of: assets.references.first?.id) { _ in expanded = true }
        }
    }
}
