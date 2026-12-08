import SwiftUI
import AppKit
import QuickLookUI
import ClipSlotsKit

protocol CanvasLibraryKeyboardControl: AnyObject {
    func handleLibraryControlKey(_ event: NSEvent) -> Bool
}
/// Distinguishes the actual hit/measurement view from a hosting view forwarding AX.
protocol CanvasLibraryNativeSurface: AnyObject {
    var librarySurfaceIdentifier: String { get }
}

/// Values from the approved image-fill design; scoped to the library.
enum LibraryAppearance {
    static var surface: Color { CanvasSkin.tone(0xf9f9f9, 0x171717) }
    static var field: Color { CanvasSkin.tone(0xececec, 0x252525) }
    static var segment: Color { CanvasSkin.tone(0xeeeeee, 0x1f1f1f) }
    static var raised: Color { CanvasSkin.tone(0xe2e2e2, 0x2e2e2e) }
    static var border: Color { CanvasSkin.tone(0xdadada, 0x2e2e2e) }
    static var control: Color { CanvasSkin.tone(0xeeeff1, 0x333335) }
    static var ink: Color { CanvasSkin.tone(0x1c1c1e, 0xf2f2f7) }
    static var secondary: Color { CanvasSkin.tone(0x67676a, 0x9d9da2) }
    static var selection: Color { CanvasSkin.tone(0x8b7be8, 0xa78bfa) }
    static var empty: Color { CanvasSkin.tone(0xf9f9fa, 0x1c1c1e) }
    static var hover: Color { CanvasSkin.tone(0x595959, 0xaaaaaa) }
}

struct CanvasSlotDragPayload {
    let pageId: String
    let groupId: String
    let slot: Int
    let name: String
    var slots: [Int] = []
    var attachmentIDs: [UUID]? = nil
    var isGroup: Bool { !slots.isEmpty }
    /// Explicit multi-selection, including selections from different groups.
    var references: [CanvasLibraryReference] = []
}

struct CanvasLibraryReference {
    let pageID: String
    let groupID: String
    let slot: Int
    let name: String
}

struct CanvasNodeArchiveDrag {
    let title: String
    let point: CGPoint
    let slotCount: Int
    let groupName: String
}

/// Fixed image geometry; pointer/hover never reads storage or decodes media.
struct CanvasSlotLibraryPanel: View {
    let store: SlotStoreObservable
    @ObservedObject var canvas: CanvasStore
    let onDragChanged: (CanvasSlotDragPayload?, CGPoint) -> Void
    let onDropSlot: (CanvasSlotDragPayload, CGPoint) -> Void
    let archiveDrag: CanvasNodeArchiveDrag?
    let onReorder: (String, Int, Int) -> Void
    var availableWidth: CGFloat = 1000
    @ObservedObject var archiveSession = CanvasLibraryArchiveSession()
    @ObservedObject var browser = CanvasLibraryBrowser()
    var availableSize = CGSize(width: 1000, height: 800)
    var panelFrame: CGRect?
    var onReference: ([CanvasSlotDragPayload]) -> Void = { _ in }
    var onResize: (CGSize, Bool) -> Void = { _, _ in }
    var coordinateView: () -> NSView? = { nil }
    @ObservedObject var workspaceAssets = WorkspaceAssets()
    var workspace: WorkspaceMode = .canvas
    var refreshCinemap: () -> Void = {}
    var onCinemapItem: (WorkspaceAssets.Item) -> Void = { _ in }
    var onCinemapFile: ((URL) -> Void)?
    var onPinSlots: ([CanvasSlotDragPayload]) -> Void = { _ in }
    var onUseHistory: (([CanvasGenerationAsset]) -> Void)?
    var onUseTemplate: ((WorkflowSkill, CGPoint?) async throws -> Void)?
    var allowsSlotDrag = true
    @State private var draggingID: String?
    @State private var reorderTargetID: String?
    @State private var scopeOpen = false
    @State private var hoveredDirectoryRow: String?
    @State private var pressedDirectoryRow: String?
    @State private var naming: AppNamingRequest?
    @State private var importing = false
    @FocusState private var searchFocused: Bool
    @FocusState private var resizeFocused: Bool
    @Environment(\.insideWorkspaceStage) private var insideWorkspaceStage
    private var desktopInset: CGFloat {
        if workspace == .cinemap { return insideWorkspaceStage ? 0 : CinemapDesktopChrome.headerHeight }
        return WorkspaceStageMetrics.canvasHeaderClearance(insideStage: insideWorkspaceStage,
                                                     projectHomePresented: canvas.projectHomePresented)
    }
    private var widthValue: CGFloat { panelFrame?.width ?? Self.width(expanded: true, preferred: canvas.libraryPreferredWidth, available: availableWidth) }
    private var heightValue: CGFloat { panelFrame?.height ?? availableSize.height }
    private var contentWidth: CGFloat { max(0, widthValue - CanvasLibraryLayout.directoryWidth(for: widthValue)) }
    private var cardWidth: CGFloat { CanvasLibraryLayout.cardWidth(for: widthValue) }
    private var columns: Int { CanvasLibraryLayout.columns(width: widthValue, previewSize: 234,
                                                           maximized: canvas.isLibraryMaximized) }
    private var framed: Bool { insideWorkspaceStage && (workspace == .cinemap || canvas.projectHomePresented) }
    private var showingSlots: Bool { workspaceAssets.source == .canvas && workspaceAssets.canvasTab == .library }
    private static let resizeInset: CGFloat = 10
    static let resizeOutset: CGFloat = 16
    static func resizeFrame(in panel: CGRect, topInset: CGFloat = CinemapDesktopChrome.headerHeight) -> CGRect {
        let resizeTopClearance = topInset + 138
        return CGRect(x: panel.maxX - resizeInset, y: panel.minY + resizeTopClearance,
               width: resizeInset + resizeOutset, height: max(0, panel.height - resizeTopClearance))
    }

    static func width(expanded: Bool, preferred: CGFloat = CanvasLibraryLayout.defaultWidth, available: CGFloat = 1000) -> CGFloat {
        expanded ? CanvasLibraryLayout.width(preferred: preferred, available: available) : 0
    }
    nonisolated static func rowKey(groupId: String, slot: Int) -> String { "\(groupId)#\(slot)" }
    static func slot(fromRowKey key: String) -> Int? { key.split(separator: "#").last.flatMap { Int($0) } }

    var body: some View {
        Group {
            if canvas.isLibraryExpanded {
                VStack(spacing: 0) {
                    titlebar
                        .padding(.top, desktopInset + (framed ? 16 : 9))
                        .padding(.bottom, 16)
                    WorkspaceAssetSourcePicker(assets: workspaceAssets)
                        .padding(.horizontal, 16).padding(.bottom, 12)
                    if workspaceAssets.source == .canvas { canvasTabs }
                    WorkspaceAssetSearchWell(focused: searchFocused) {
                        if workspaceAssets.source == .canvas {
                            switch workspaceAssets.canvasTab {
                            case .library:
                                searchField(text: $browser.query, id: "library-search-field")
                                searchScope
                            case .history:
                                searchField(text: $workspaceAssets.historyQuery, id: "canvas-history-search", prompt: "搜索历史")
                            case .templates:
                                searchField(text: $workspaceAssets.templateQuery, id: "canvas-template-search", prompt: "搜索工作流")
                            }
                        } else {
                            searchField(text: $workspaceAssets.query, id: "cinemap-asset-search")
                        }
                    }
                    .background(LibraryMeasuredBounds(identifier: "library-search-well"))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    if workspaceAssets.source == .canvas {
                        switch workspaceAssets.canvasTab {
                        case .library:
                            HStack(spacing: 0) {
                                directory
                                VStack(alignment: .leading, spacing: 0) {
                                    contentHeader
                                    assetCollection
                                }.frame(width: contentWidth).frame(maxHeight: .infinity)
                            }
                        case .history:
                            CanvasGenerationAssetsView(assets: workspaceAssets, root: canvas.workspaceDataRoot,
                                projectIDs: canvas.projects.map(\.id), slotRevision: canvas.slotRevision,
                                actionTitle: workspace == .cinemap ? "添加到 Cinemap 参考" : "添加到当前画布",
                                onUse: useHistory, onSave: { item, group in
                                    importFiles([item.file], into: group, originalName: item.title)
                                })
                        case .templates:
                            CanvasAssetTemplatesView(assets: workspaceAssets, root: canvas.workspaceDataRoot,
                                projectID: canvas.activeProjectId,
                                canInsert: workspace == .canvas && !canvas.projectHomePresented && !canvas.connectionPolicy.readOnly,
                                coordinateView: coordinateView, panelFrame: panelFrame, insert: onUseTemplate)
                        }
                    } else {
                        CinemapAssetCollection(assets: workspaceAssets, workspace: workspace,
                            onRefresh: refreshCinemap, onOpen: onCinemapItem, onUseFile: onCinemapFile,
                            onPinFile: { item, file in
                                canvas.isLibraryMaximized = false
                                workspaceAssets.pin([.init(id: item.id, title: item.title, text: nil, files: [file])])
                            })
                    }
                }
                .frame(width: widthValue, height: heightValue)
                .background(LibraryAppearance.surface)
                .clipShape(RoundedRectangle(cornerRadius: framed ? WorkspaceStageMetrics.radius : 0))
                .overlay {
                    if framed {
                        RoundedRectangle(cornerRadius: WorkspaceStageMetrics.radius).strokeBorder(LibraryAppearance.border)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .trailing) {
                    if !framed && !canvas.isLibraryMaximized { Rectangle().fill(LibraryAppearance.border).frame(width: 1).allowsHitTesting(false) }
                }
                .clipped()
                .background(LibraryMeasuredBounds(identifier: "canvas-library-window"))
                // Give the native handle real space on both sides of the divider.
                .padding(.trailing, canvas.isLibraryMaximized ? 0 : Self.resizeOutset)
                .overlay(alignment: .bottomTrailing) {
                    if !canvas.isLibraryMaximized { resizeHandle }
                }
            }
        }
        .foregroundColor(LibraryAppearance.ink)
        .onAppear {
            browser.connect(store: store, canvas: canvas)
            browser.reference = onReference
        }
        .onChange(of: browser.searchFocusTicket) { _ in
            canvas.isLibraryExpanded = true
            workspaceAssets.select(.canvas)
            workspaceAssets.canvasTab = .library
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: searchFocused) { value in if value && showingSlots { browser.ownsKeyboard = true } }
        .onChange(of: browser.pageID) { _ in scopeOpen = false }
        .onChange(of: canvas.isLibraryExpanded) { expanded in if !expanded { browser.deactivate() } }
        .onChange(of: showingSlots) { _ in
            browser.preview = nil; browser.attachmentEntryID = nil
            browser.ownsKeyboard = false; searchFocused = false; scopeOpen = false
        }
        .onChange(of: workspaceAssets.source) { _ in searchFocused = false }
        .onChange(of: workspaceAssets.canvasTab) { _ in searchFocused = false }
        .onPreferenceChange(CanvasLibraryArchiveRegions.self) { archiveSession.updateRegions($0) }
        .onPreferenceChange(CanvasLibraryViewportPreference.self) { archiveSession.viewport = $0 }
        .onChange(of: archiveSession.expandedPageID) { page in
            if let page, archiveDrag != nil { browser.navigate(page: page, group: nil) }
        }
        .sheet(item: $browser.preview) { preview in
            LibraryPreviewSheet(preview: preview, onClose: { browser.preview = nil },
                onPrevious: { browser.stepPreview(-1) }, onNext: { browser.stepPreview(1) },
                onReference: {
                    let payload = preview.entry.payload
                    if workspace == .cinemap { onPinSlots([payload]) } else { onReference([payload]) }
                }, referenceTitle: workspace == .cinemap ? "添加到 Cinemap 参考" : "引用到画布")
        }
        .sheet(item: $naming) { request in
            AppNamingSheet(request: request, onClose: { naming = nil })
        }
    }

    private var canvasTabs: some View {
        HStack(spacing: 18) {
            ForEach(WorkspaceAssets.CanvasTab.allCases, id: \.self) { tab in
                let active = workspaceAssets.canvasTab == tab
                Button { workspaceAssets.canvasTab = tab } label: {
                    AppLocalizedText(tab.title).font(.system(size: 13, weight: .semibold))
                        .frame(height: 34).contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if active { Rectangle().fill(LibraryAppearance.ink).frame(height: 2) }
                        }
                }
                .buttonStyle(.plain)
                .foregroundStyle(active ? LibraryAppearance.ink : LibraryAppearance.secondary)
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("canvas-assets-tab-\(tab.rawValue)")
            }
            Spacer(minLength: 0)
            if workspaceAssets.canvasTab == .library { presentationPicker }
            else if workspaceAssets.canvasTab == .history {
                HStack(spacing: 2) {
                    ForEach(CanvasLibraryBrowser.Presentation.allCases, id: \.self) { mode in
                        Button { workspaceAssets.historyPresentation = mode } label: {
                            Image(systemName: mode.symbol).font(.system(size: 12, weight: .medium))
                                .frame(width: 26, height: 24).contentShape(Rectangle())
                        }
                        .buttonStyle(WorkspaceAssetChromeButtonStyle(selected: workspaceAssets.historyPresentation == mode))
                        .localizedAccessibilityLabel(mode == .list ? "列表" : "网格")
                        .accessibilityIdentifier("canvas-history-view-\(mode.rawValue)")
                    }
                }
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(LibraryAppearance.border).frame(height: 1).allowsHitTesting(false) }
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    private func useHistory(_ entries: [CanvasGenerationAsset]) {
        guard !entries.isEmpty else { return }
        if workspace == .cinemap {
            canvas.isLibraryMaximized = false
            workspaceAssets.pin(entries.map {
                .init(id: "\($0.id.runID.uuidString):\($0.id.attachmentID.uuidString)",
                      title: $0.title, text: nil, files: [$0.previewURL])
            })
            store.transientUI.showToast("已添加到 Cinemap 参考")
        } else {
            onUseHistory?(entries)
        }
    }

    private var titlebar: some View {
        HStack(spacing: 4) {
            AppLocalizedText("资产")
                .font(.system(size: 18, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            chromeButton(canvas.isLibraryMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                         label: canvas.isLibraryMaximized ? "还原资产栏" : "展开资产栏", rotation: 90) {
                canvas.isLibraryMaximized.toggle()
            }
            .accessibilityIdentifier("workspace-assets-maximize")
            .accessibilityAddTraits(canvas.isLibraryMaximized ? .isSelected : [])
            chromeButton("xmark", label: "关闭资产库") { canvas.isLibraryExpanded = false }
                .accessibilityIdentifier("canvas-library-collapse")
        }
        .padding(.horizontal, 16)
        .frame(height: 28)
        #if DEBUG
        .background(MainWindowChromeRegression.LibraryHeaderBounds())
        #endif
    }

    private func chromeButton(_ symbol: String, label: String, rotation: Double = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .regular))
                .rotationEffect(.degrees(rotation))
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceAssetChromeButtonStyle())
        .localizedHelp(label).localizedAccessibilityLabel(label)
    }

    private var directory: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: WorkspaceSidebarStyle.rowGap) {
                    directoryHeading("页面")
                    ForEach(browser.pages) { page in
                        directoryButton(page.name, symbol: "doc.text", id: "library-page-\(page.id)",
                                        selected: browser.pageID == page.id, literal: true) {
                            browser.navigate(page: page.id, group: nil)
                        }
                        .libraryArchiveRegion("page:\(page.id)", page: page.id)
                    }
                    HStack(spacing: 0) {
                        directoryHeading("槽位组")
                        Spacer(minLength: 0)
                        Button { nameGroup(parent: nil) } label: {
                            Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                                .frame(width: 25, height: 25).contentShape(Rectangle())
                        }
                        .buttonStyle(CanvasSlotControlStyle(renderScale: 1, radius: 5))
                        .localizedHelp("新建槽位组").localizedAccessibilityLabel("新建槽位组")
                        .accessibilityIdentifier("library-new-group")
                        .disabled(browser.pageID.isEmpty)
                    }.padding(.top, WorkspaceSidebarStyle.sectionGap - 9)
                    directoryButton("全部槽位", symbol: "square.grid.2x2", id: "library-group-all",
                                    selected: browser.groupID == nil) {
                        browser.navigate(page: browser.pageID, group: nil)
                    }
                    ForEach(browser.directoryRows, content: groupRow)
                    directoryButton("未入库", symbol: "tray", id: "library-unfiled",
                                    selected: browser.groupID == browser.privateGroup) {
                        browser.navigate(page: browser.pageID, group: browser.privateGroup)
                    }.padding(.top, 12)
                }.padding(.horizontal, 8)
            }
        }
        .frame(width: CanvasLibraryLayout.directoryWidth)
        .background(LibraryAppearance.surface)
        .buttonStyle(.plain)
        .accessibilityIdentifier("library-directory")
    }
    private func nameGroup(parent: SpecialSlot?) {
        let page = browser.pageID
        naming = AppNamingRequest(title: parent == nil ? "新建槽位组" : "新建下级槽位组",
                                  placeholder: "输入槽位组名称", confirmTitle: "新建") {
            browser.createGroup(name: $0, page: page, parent: parent?.id)
        }
    }

    private func groupRow(_ row: CanvasLibraryBrowser.DirectoryRow) -> some View {
        let group = row.group
        let id = "slot-group-toggle-\(group.id)"
        let selected = browser.groupID == group.id
        let indent = CGFloat(min(row.depth, 4)) * 12
        let collapsed = browser.collapsedGroups.contains(group.id)
        let payload = CanvasSlotDragPayload(pageId: group.pageId, groupId: group.id, slot: 1, name: group.name,
                                            slots: Array(1...max(1, store.config.slots)))
        return WorkspaceSidebarRowLabel(title: group.name, icon: group.icon, selected: selected,
            hovering: hoveredDirectoryRow == id, pressed: pressedDirectoryRow == id,
            count: browser.groupCounts[group.id], titleIsLiteral: true,
            titleFont: WorkspaceSidebarStyle.narrowDirectoryTitleFont, leadingAccessoryWidth: 13 + indent,
            spacing: 3, horizontalInset: 6, iconWidth: 16)
            .accessibilityHidden(true)
            .overlay(alignment: .leading) {
                Path { path in
                    for level in 0..<min(row.depth, 4) {
                        let x = CGFloat(level) * 12 + 27
                        path.move(to: CGPoint(x: x, y: -WorkspaceSidebarStyle.rowGap))
                        path.addLine(to: CGPoint(x: x, y: WorkspaceSidebarStyle.rowHeight))
                    }
                }.stroke(WorkspaceSidebarStyle.secondary.opacity(0.24), lineWidth: 1)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .libraryArchiveRegion("group:\(group.id)", page: group.pageId, group: group.id)
            .overlay {
                LibraryAssetPointer(identifier: id, title: group.name, selected: selected, coordinateView: coordinateView,
                    onSelect: { _ in browser.navigate(page: group.pageId, group: group.id) },
                    onPreview: {}, onDragChanged: { location in
                        if allowsSlotDrag { onDragChanged(payload, location) }
                    }, onDragEnded: { location in
                        guard allowsSlotDrag else { return }
                        onDragChanged(nil, location)
                        if panelFrame?.contains(location) != true { onDropSlot(payload, location) }
                    }, onHover: { setDirectoryHover(id, hovering: $0) },
                    onNavigationPress: { down in
                        if down { pressedDirectoryRow = id }
                        else if pressedDirectoryRow == id { pressedDirectoryRow = nil }
                    })
            }
            .overlay(alignment: .leading) {
                if row.hasChildren {
                    Button { browser.toggleGroup(group.id) } label: {
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(WorkspaceSidebarStyle.secondary)
                            .frame(width: 22, height: WorkspaceSidebarStyle.rowHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).padding(.leading, indent)
                    .accessibilityLabel(Text(collapsed ? "展开 \(group.name)" : "收起 \(group.name)"))
                    .accessibilityIdentifier("slot-group-disclosure-\(group.id)")
                }
            }
            .contextMenu {
                Button("新建下级槽位组") { nameGroup(parent: group) }
                Menu("移动到") {
                    if group.parentGroupId != nil { Button("本页顶层") { browser.moveGroup(group, into: nil) } }
                    ForEach(browser.possibleParents(for: group)) { parent in
                        Button(parent.name) { browser.moveGroup(group, into: parent.id) }
                    }
                }.disabled(group.parentGroupId == nil && browser.possibleParents(for: group).isEmpty)
                if workspace == .canvas { Button("引用整个槽位组") { onReference([payload]) } }
            }
    }
    private func directoryHeading(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(WorkspaceSidebarStyle.secondary)
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
    }
    private func directoryButton(_ title: String, symbol: String, id: String, selected: Bool,
                                 literal: Bool = false,
                                 action: @escaping () -> Void) -> some View {
        WorkspaceSidebarRow(title: title, icon: symbol, selected: selected,
                            titleIsLiteral: literal, titleFont: WorkspaceSidebarStyle.narrowDirectoryTitleFont,
                            action: action)
            .accessibilityIdentifier(id)
    }
    private func setDirectoryHover(_ id: String, hovering: Bool) {
        if hovering { hoveredDirectoryRow = id }
        else if hoveredDirectoryRow == id { hoveredDirectoryRow = nil }
    }

    private var contentHeader: some View {
        HStack(spacing: 7) {
            Text(browser.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text("\(browser.selection.isEmpty ? browser.entries.count : browser.selection.count)")
                .font(.system(size: 10)).monospacedDigit().foregroundColor(CanvasSkin.secondaryInk)
            Spacer(minLength: 0)
            if archiveDrag != nil {
                Text("松开归入").font(.system(size: 10)).lineLimit(1)
            } else if !browser.selection.isEmpty {
                chromeButton("xmark.circle", label: "清除选择") { browser.clear() }
                    .accessibilityIdentifier("library-selection-clear")
                chromeButton("arrow.up.right", label: workspace == .cinemap ? "添加到 Cinemap 参考" : "引用到画布") {
                    let payloads = browser.selectedEntries.map(\.payload)
                    if workspace == .cinemap { onPinSlots(payloads) } else { onReference(payloads) }
                }
                .accessibilityIdentifier("library-reference-center")
            } else if contentWidth >= 320 && !browser.query.isEmpty && browser.scope == .global {
                Text("所有页面").font(.system(size: 10)).foregroundColor(CanvasSkin.secondaryInk).lineLimit(1)
            }
            if archiveDrag == nil && browser.selection.isEmpty {
                let folders = browser.groups.filter { $0.pageId == browser.pageID }
                if !folders.isEmpty {
                    Menu {
                        ForEach(folders) { group in
                            Button(group.name) { chooseLibraryFiles(in: group) }
                        }
                    } label: {
                        Image(systemName: "plus").frame(width: 25, height: 26).contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .disabled(importing)
                    .localizedHelp("上传到素材库").localizedAccessibilityLabel("上传到素材库")
                    .accessibilityIdentifier("canvas-library-upload")
                }
            }
        }
        .frame(height: 32)
        .padding(.horizontal, 12)
        .padding(.bottom, 5)
    }

    private func chooseLibraryFiles(in group: SpecialSlot) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        let complete: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK { importFiles(panel.urls, into: group) }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: complete) }
        else { panel.begin(completionHandler: complete) }
    }

    private func importFiles(_ files: [URL], into group: SpecialSlot, originalName: String? = nil) {
        guard !files.isEmpty, !importing else { return }
        importing = true
        Task {
            defer { importing = false }
            let storage = store.canvasStorage(groupId: group.id)
            let capacity = store.canvasSlotCapacity(groupId: group.id)
            let slots = (1...max(1, capacity)).filter { slot in
                slot <= capacity && storage.getOrUnknown(slot, in: group.id)?.isEmpty == true
                    && storage.getLabel(slot, in: group.id)?.isEmpty != false
                    && !store.canvasSlotHasUnsavedContent(groupId: group.id, slot: slot)
            }
            guard files.count <= slots.count else {
                store.transientUI.showToast("此素材目录空槽不足")
                return
            }
            do {
                for (file, slot) in zip(files, slots) {
                    let snapshot = try store.captureSlotEditor(slot: slot, groupID: group.id)
                    guard snapshot.content.isEmpty else { throw AgentCanvasError.conflict }
                    _ = try await store.importSelectedFile(file, snapshot: snapshot, originalName: originalName)
                }
                workspaceAssets.canvasTab = .library
                browser.query = ""
                browser.navigate(page: group.pageId, group: group.id)
            } catch { store.transientUI.showToast(error.localizedDescription) }
        }
    }

    private var presentationPicker: some View {
        HStack(spacing: 2) {
            ForEach(CanvasLibraryBrowser.Presentation.allCases, id: \.self) { mode in
                let selected = browser.presentation == mode
                Button { browser.setPresentation(mode) } label: {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(selected ? LibraryAppearance.ink : LibraryAppearance.secondary)
                        .frame(width: 26, height: 24)
                        .background(selected ? LibraryAppearance.control : .clear,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(CanvasSlotControlStyle(renderScale: 1, radius: 5))
                .localizedAccessibilityLabel(mode.title)
                .localizedHelp(mode.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("library-mode-\(mode.rawValue)")
            }
        }
        .padding(2)
        .background(LibraryAppearance.empty, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .fixedSize()
    }
    @ViewBuilder private func searchField(text: Binding<String>, id: String, prompt: String = "搜索") -> some View {
        TextField(localized: prompt, text: text)
            .textFieldStyle(.plain).focused($searchFocused)
            .accessibilityIdentifier(id)
        if !text.wrappedValue.isEmpty {
            chromeButton("xmark.circle.fill", label: "清空搜索") {
                text.wrappedValue = ""; searchFocused = true
            }.accessibilityIdentifier("library-search-clear")
        }
    }

    private var searchScope: some View {
        Button { scopeOpen.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: browser.scope.systemImage).font(.system(size: 11, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .semibold))
                }
                .foregroundStyle(WorkspaceSidebarStyle.secondary)
                .padding(.horizontal, 5).frame(minWidth: 32, minHeight: 28)
                .contentShape(Rectangle())
            }.buttonStyle(WorkspaceAssetChromeButtonStyle())
                .accessibilityLabel(Text(browser.scope.title))
                .help(browser.scope.title)
                .accessibilityIdentifier("library-search-scope")
                .popover(isPresented: $scopeOpen, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach([SlotSearchScope.global, .currentGroup]) { scope in
                            Button {
                                browser.scope = scope; scopeOpen = false; searchFocused = true
                            } label: {
                                HStack { Text(scope.title); Spacer(); if browser.scope == scope { Image(systemName: "checkmark") } }
                                    .padding(9).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("library-scope-\(scope.rawValue)")
                        }
                    }.padding(6).frame(width: 150)
                }
    }
    private var assetCollection: some View {
        let list = browser.presentation == .list
        return ScrollViewReader { scroll in
            ScrollView(.vertical, showsIndicators: false) {
                if browser.entries.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: browser.loading ? "ellipsis" : "magnifyingglass").font(.system(size: 24, weight: .light))
                        Text(browser.loading ? "正在读取…" : "没有找到相关槽位").font(.system(size: 12))
                        if !browser.query.isEmpty {
                            Button("清空搜索") { browser.query = "" }.buttonStyle(.plain)
                        }
                    }.foregroundColor(CanvasSkin.secondaryInk).frame(maxWidth: .infinity).padding(.top, 100)
                } else {
                    LazyVGrid(columns: list ? [GridItem(.flexible(minimum: 0))]
                        : Array(repeating: GridItem(.fixed(cardWidth), spacing: 12, alignment: .top), count: columns),
                        alignment: .leading, spacing: list ? 4 : 12) {
                        ForEach(browser.entries) { entry in
                            card(entry).id(entry.id)
                        }
                    }.padding(.horizontal, 12).padding(.bottom, 12)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            .onChange(of: browser.selection) { selection in
                if let id = browser.entries.first(where: { selection.contains($0.id) })?.id { scroll.scrollTo(id) }
            }
            .onChange(of: browser.presentation) { _ in
                if let id = browser.selectedEntries.first?.id { scroll.scrollTo(id) }
            }
            .background(GeometryReader { geometry in
                Color.clear.preference(key: CanvasLibraryViewportPreference.self,
                    value: geometry.frame(in: .named(CanvasWorkspaceView.spaceName)))
            })
            .background(LibraryDragAutoscroll(session: archiveSession))
            #if DEBUG
            .background(LibraryMeasuredBounds(identifier: "library-scroll-extent"))
            #endif
        }
    }
    private func card(_ entry: CanvasLibraryBrowser.Entry) -> some View {
        LibraryAssetCard(entry: entry, selected: browser.selection.contains(entry.id),
            dragging: draggingID == entry.id, reorderTarget: reorderTargetID == entry.id, attachmentOpen: Binding(
                get: { browser.attachmentEntryID == entry.id },
                set: { browser.attachmentEntryID = $0 ? entry.id : nil }),
            onSelect: { flags in searchFocused = false; browser.select(entry, modifiers: flags) },
            onPreview: { searchFocused = false; browser.select(entry); browser.open(entry) },
            onReference: {
                if workspace == .cinemap { onPinSlots([entry.payload]) } else { onReference([entry.payload]) }
            },
            onAttachment: { browser.open(entry, attachment: $0) },
            onAttachmentReference: { attachment in
                var payload = entry.payload; payload.attachmentIDs = [attachment.id]
                if workspace == .cinemap { onPinSlots([payload]) } else { onReference([payload]) }
            },
            coordinateView: coordinateView,
            onDragChanged: { location in
                    guard allowsSlotDrag else { return }
                    if draggingID == nil {
                        searchFocused = false
                        if !browser.selection.contains(entry.id) { browser.select(entry) }
                    }
                    draggingID = entry.id
                    reorderTargetID = browser.selectedEntries.count <= 1 && entry.groupID != browser.privateGroup
                        ? archiveSession.nativeTarget(at: location, group: entry.groupID, excluding: entry.id)?.key : nil
                    var payload = entry.payload
                    if browser.selectedEntries.count > 1 {
                        payload.references = browser.selectedEntries.map {
                            .init(pageID: $0.pageID, groupID: $0.groupID, slot: $0.summary.slot, name: $0.title)
                        }
                    }
                    onDragChanged(payload, location)
                }, onDragEnded: { location in
                    guard allowsSlotDrag else { return }
                    var payload = entry.payload
                    if browser.selectedEntries.count > 1 {
                        payload.references = browser.selectedEntries.map {
                            .init(pageID: $0.pageID, groupID: $0.groupID, slot: $0.summary.slot, name: $0.title)
                        }
                    }
                    let reorderTarget = reorderTargetID.flatMap(Self.slot(fromRowKey:))
                    draggingID = nil; reorderTargetID = nil; onDragChanged(nil, location)
                    if let reorderTarget, panelFrame?.contains(location) == true {
                        onReorder(entry.groupID, entry.summary.slot, reorderTarget)
                        return
                    }
                    if panelFrame?.contains(location) != true { onDropSlot(payload, location) }
                }, archiveSession: archiveSession, presentation: browser.presentation, width: cardWidth,
                referenceTitle: workspace == .cinemap ? "添加到 Cinemap 参考" : "引用到画布")
        .libraryArchiveRegion(entry.id, page: entry.pageID,
            group: entry.groupID == browser.privateGroup ? nil : entry.groupID,
            slot: entry.groupID == browser.privateGroup ? nil : entry.summary.slot)
        .contextMenu {
            Button("添加到 Cinemap 参考") {
                let chosen = browser.selectedEntries
                onPinSlots(chosen.contains(where: { $0.id == entry.id }) ? chosen.map(\.payload) : [entry.payload])
            }
        }
    }
    private var resizeHandle: some View {
        let area = Self.resizeFrame(in: CGRect(x: 0, y: 0, width: widthValue, height: heightValue),
                                    topInset: desktopInset)
        return Color.clear.frame(width: area.width, height: area.height).contentShape(Rectangle())
            .focusable().focused($resizeFocused)
            .overlay {
                LibraryPanelDragSurface(identifier: "canvas-library-resize", coordinateView: coordinateView,
                    dividerX: Self.resizeInset, minimumDistance: 1, keyboardResize: true, onDrag: onResize)
            }
            .onMoveCommand { direction in
                let delta: CGSize
                switch direction {
                case .left: delta = .init(width: -16, height: 0)
                case .right: delta = .init(width: 16, height: 0)
                default: return
                }
                onResize(delta, true)
            }.accessibilityLabel("调整资产库宽度")
    }
}

private struct LibraryAssetCard: View {
    let entry: CanvasLibraryBrowser.Entry
    let selected: Bool
    let dragging: Bool
    let reorderTarget: Bool
    @Binding var attachmentOpen: Bool
    let onSelect: (NSEvent.ModifierFlags) -> Void
    let onPreview: () -> Void
    let onReference: () -> Void
    let onAttachment: (SlotContent.SlotAttachment) -> Void
    let onAttachmentReference: (SlotContent.SlotAttachment) -> Void
    let coordinateView: () -> NSView?
    let onDragChanged: (CGPoint) -> Void
    let onDragEnded: (CGPoint) -> Void
    let archiveSession: CanvasLibraryArchiveSession
    var presentation: CanvasLibraryBrowser.Presentation = .grid
    var width: CGFloat = CanvasLibraryLayout.cardWidth
    var referenceTitle = "引用到画布"
    private var isList: Bool { presentation == .list }
    private var previewHeight: CGFloat { width * CanvasLibraryLayout.previewHeight / CanvasLibraryLayout.cardWidth }
    @State private var hovered = false
    private var showsDetails: Bool { !dragging && (hovered || attachmentOpen) }
    private var showsTextBody: Bool { entry.summary.cover == nil }
    private var controlFill: Color { isList || showsTextBody ? LibraryAppearance.control : .black.opacity(0.46) }
    private var location: String {
        [entry.pageName, entry.groupName].filter { !$0.isEmpty }.joined(separator: " / ")
    }
    var body: some View {
        Group {
            if isList { rowBackground } else { gridBackground }
        }
        .accessibilityHidden(true)
        .overlay {
            LibraryAssetPointer(identifier: "library-asset-\(entry.id)",
                title: location.isEmpty ? entry.title : "\(entry.title)，\(location)",
                selected: selected, coordinateView: coordinateView, onSelect: onSelect,
                onPreview: onPreview, onDragChanged: onDragChanged, onDragEnded: onDragEnded,
                onHover: { hovered = $0 },
                onAccessibilityAttachments: entry.summary.attachments.isEmpty ? nil : { attachmentOpen = true },
                archiveSession: archiveSession, regionKey: entry.id,
                regionTarget: .init(pageID: entry.pageID, groupID: entry.groupID, slot: entry.summary.slot))
        }
        .overlay(alignment: .topLeading) {
            if !isList && showsDetails {
                Text(verbatim: location)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(showsTextBody ? LibraryAppearance.secondary : .white.opacity(0.92))
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.leading, 10).padding(.trailing, selected ? 35 : 10).padding(.top, 9)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("library-location-\(entry.id)")
            }
        }
        .overlay(alignment: isList ? .trailing : .bottom) {
            if isList {
                if showsDetails || selected {
                    HStack(spacing: 5) {
                        if showsDetails { actions }
                        if selected {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(LibraryAppearance.selection).frame(width: 16)
                                .accessibilityHidden(true).allowsHitTesting(false)
                        }
                    }
                    .foregroundStyle(LibraryAppearance.ink).padding(.trailing, 8)
                }
            } else if showsDetails {
                HStack(spacing: 5) {
                    Text(verbatim: entry.title).font(.system(size: 11, weight: .semibold))
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("library-title-\(entry.id)")
                    actions
                }
                .foregroundStyle(showsTextBody ? LibraryAppearance.ink : .white)
                .padding(.leading, 10).padding(.trailing, 8).padding(.bottom, 7)
            }
        }
        .opacity(dragging ? 0.45 : 1)
        .onChange(of: presentation) { _ in hovered = false }
    }

    private var rowBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let trailingInset: CGFloat = 8 + (selected ? 21 : 0)
            + (showsDetails ? (entry.summary.attachments.isEmpty ? 31 : 73) : 0)
        return HStack(spacing: 10) {
            ZStack {
                LibraryAppearance.empty
                if let cover = entry.summary.cover, cover.canvasIsImageLike || cover.canvasIsVideoLike {
                    CanvasAttachmentPreviewImage(attachment: cover, maxPixel: 96)
                } else {
                    Image(systemName: entry.summary.cover?.canvasFallbackSymbol ?? "doc.text")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(LibraryAppearance.secondary)
                }
            }
            .frame(width: 40, height: 32)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            Text(verbatim: entry.title).font(.system(size: 12, weight: .medium))
                .lineLimit(1).foregroundStyle(LibraryAppearance.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 7).padding(.trailing, trailingInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 44)
        .background(selected ? WorkspaceSidebarStyle.selected : hovered ? WorkspaceSidebarStyle.hover : .clear, in: shape)
        .overlay(shape.strokeBorder(LibraryAppearance.selection, lineWidth: reorderTarget ? 2 : 0)
            .allowsHitTesting(false))
    }

    private var gridBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return ZStack(alignment: .topTrailing) {
            entry.summary.cover?.canvasIsVideoLike == true
                ? Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255) : LibraryAppearance.empty
            if let cover = entry.summary.cover {
                LibraryAssetCover(attachment: cover, revision: entry.summary.revision)
                    .frame(width: width, height: previewHeight)
            } else {
                Text(verbatim: entry.summary.preview).font(.system(size: 12))
                    .foregroundStyle(LibraryAppearance.ink).lineSpacing(3).lineLimit(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 10).padding(.top, 30).padding(.bottom, 36)
            }
            if showsDetails && !showsTextBody {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 40)
                    Spacer(minLength: 0)
                    LinearGradient(colors: [.clear, .black.opacity(0.87)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 48)
                }.allowsHitTesting(false)
            }
            if selected {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundColor(.white)
                    .frame(width: 20, height: 20).background(LibraryAppearance.selection, in: Circle()).padding(8)
            }
        }
        .frame(width: width, height: previewHeight)
        .clipShape(shape)
        .overlay(shape.strokeBorder(
            selected || reorderTarget ? LibraryAppearance.selection : LibraryAppearance.hover,
            lineWidth: selected || reorderTarget ? 2 : hovered ? 1.5 : 0)
            .allowsHitTesting(false))
    }

    @ViewBuilder private var actions: some View {
        if !entry.summary.attachments.isEmpty { attachmentButton }
        Button(action: onReference) {
            Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                .frame(width: 26, height: 26).background(controlFill, in: Capsule())
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(Text(referenceTitle))
            .accessibilityIdentifier("library-reference-\(entry.id)")
    }

    private var attachmentButton: some View {
        Button { attachmentOpen.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: "paperclip").font(.system(size: 11, weight: .semibold))
                Text(entry.summary.attachments.count, format: .number).font(.system(size: 10, weight: .semibold))
            }.padding(.horizontal, 7).frame(height: 26)
                .background(controlFill, in: Capsule())
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("附件 \(entry.summary.attachments.count)")
            .accessibilityIdentifier("library-attachments-\(entry.id)")
            .popover(isPresented: $attachmentOpen, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: entry.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(entry.summary.attachments) { attachment in
                                HStack(spacing: 8) {
                                    Button { onAttachment(attachment) } label: {
                                        HStack(spacing: 8) {
                                            CanvasAttachmentPreviewImage(attachment: attachment, maxPixel: 72, contentMode: .fit)
                                                .frame(width: 32, height: 32)
                                            Text(attachment.canvasDisplayName).font(.system(size: 11)).lineLimit(2)
                                            Spacer()
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityIdentifier("library-attachment-open-\(attachment.id)")
                                    Button { onAttachmentReference(attachment) } label: {
                                        Image(systemName: "arrow.up.right").frame(width: 30, height: 32)
                                    }.buttonStyle(.plain).help("引用附件到画布")
                                        .accessibilityIdentifier("library-attachment-reference-\(attachment.id)")
                                }
                            }
                        }
                    }.frame(maxHeight: 260)
                }.padding(14).frame(width: 300)
                    .foregroundStyle(LibraryAppearance.ink)
                    .accessibilityIdentifier("library-attachment-popover")
            }
    }
}

/// A mouse-down commits selection immediately; drag preserves an existing selection.
struct LibraryAssetPointer: NSViewRepresentable {
    let identifier: String
    let title: String
    let selected: Bool
    let coordinateView: () -> NSView?
    let onSelect: (NSEvent.ModifierFlags) -> Void
    let onPreview: () -> Void
    let onDragChanged: (CGPoint) -> Void
    let onDragEnded: (CGPoint) -> Void
    var onHover: ((Bool) -> Void)? = nil
    var onNavigationPress: ((Bool) -> Void)? = nil
    var onAccessibilityAttachments: (() -> Void)? = nil
    var archiveSession: CanvasLibraryArchiveSession? = nil
    var regionKey: String? = nil
    var regionTarget: CanvasLibraryArchiveSession.Target? = nil
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {
        view.librarySurfaceIdentifier = identifier
        view.selected = selected
        view.coordinateView = coordinateView
        view.onSelect = onSelect; view.onPreview = onPreview
        view.onDragChanged = onDragChanged; view.onDragEnded = onDragEnded
        view.onNavigationPress = onNavigationPress
        if (view.onHover == nil) != (onHover == nil) {
            view.onHover = onHover
            view.updateTrackingAreas()
        } else {
            view.onHover = onHover
        }
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityLabel(title)
        view.setAccessibilityValue(selected ? 1 : 0)
        view.setAccessibilitySelected(selected)
        view.setAccessibilityCustomActions(onAccessibilityAttachments.map { open in
            [NSAccessibilityCustomAction(name: AppInterfaceStrings.text("查看附件")) { open(); return true }]
        })
        view.toolTip = onNavigationPress == nil ? nil : title
        if let previousKey = view.regionKey,
           previousKey != regionKey || view.archiveSession !== archiveSession {
            view.archiveSession?.unregisterNative(previousKey, view: view)
        }
        view.archiveSession = archiveSession; view.regionKey = regionKey
        if let archiveSession, let regionKey, let regionTarget {
            archiveSession.registerNative(regionKey, view: view, target: regionTarget, coordinateView: coordinateView)
        }
    }
    static func dismantleNSView(_ view: Host, coordinator: ()) {
        if let key = view.regionKey { view.archiveSession?.unregisterNative(key, view: view) }
    }
    final class Host: NSView, CanvasLibraryNativeSurface, CanvasLibraryKeyboardControl {
        var librarySurfaceIdentifier = ""
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        var selected = false
        var coordinateView: () -> NSView? = { nil }
        var onSelect: (NSEvent.ModifierFlags) -> Void = { _ in }
        var onPreview: () -> Void = {}
        var onDragChanged: (CGPoint) -> Void = { _ in }
        var onDragEnded: (CGPoint) -> Void = { _ in }
        var onHover: ((Bool) -> Void)?
        var onNavigationPress: ((Bool) -> Void)?
        override var acceptsFirstResponder: Bool { onNavigationPress != nil }
        private var hoverArea: NSTrackingArea?
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverArea { removeTrackingArea(hoverArea); self.hoverArea = nil }
            guard onHover != nil else { return }
            let area = NSTrackingArea(rect: .zero,
                options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)
            addTrackingArea(area)
            hoverArea = area
        }
        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { onHover?(false) }
        weak var archiveSession: CanvasLibraryArchiveSession?
        var regionKey: String?
        private var start: CGPoint?
        private var dragged = false
        private var previewed = false
        private var collapseOnRelease = false
        private func point(_ event: NSEvent) -> CGPoint {
            (coordinateView() ?? self).convert(event.locationInWindow, from: nil)
        }
        override func mouseDown(with event: NSEvent) {
            #if DEBUG
            if event.clickCount > 1 && ProcessInfo.processInfo.environment["CLIPSLOTS_IMAGE_FILL_PROBE"] == "1" {
                NSLog("[ImageFill] pointer double down %@ count=%d", librarySurfaceIdentifier, event.clickCount)
            }
            #endif
            window?.makeFirstResponder(onNavigationPress == nil ? nil : self)
            start = point(event); dragged = false
            if let onNavigationPress {
                previewed = false
                onNavigationPress(true)
                return
            }
            previewed = event.clickCount > 1
            let modifiers = event.modifierFlags.intersection([.command, .control, .shift])
            collapseOnRelease = selected && modifiers.isEmpty
            if !collapseOnRelease { onSelect(modifiers) }
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start, !previewed else { return }
            let location = point(event)
            if !dragged && hypot(location.x - start.x, location.y - start.y) < 4 { return }
            if !dragged { onNavigationPress?(false) }
            dragged = true; onDragChanged(location)
        }
        override func mouseUp(with event: NSEvent) {
            #if DEBUG
            if event.clickCount > 1 && ProcessInfo.processInfo.environment["CLIPSLOTS_IMAGE_FILL_PROBE"] == "1" {
                NSLog("[ImageFill] pointer double up %@ start=%d preview=%d", librarySurfaceIdentifier, start != nil, previewed)
            }
            #endif
            guard start != nil else { return }
            start = nil
            if let onNavigationPress {
                onNavigationPress(false)
                if dragged { onDragEnded(point(event)) }
                else if bounds.contains(convert(event.locationInWindow, from: nil)) { onSelect([]) }
            } else if dragged { onDragEnded(point(event)) }
            else if previewed { onPreview() }
            else if collapseOnRelease && !previewed { onSelect([]) }
            dragged = false
        }
        func handleLibraryControlKey(_ event: NSEvent) -> Bool {
            guard onNavigationPress != nil,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  [36, 49, 76].contains(event.keyCode) else { return false }
            if !event.isARepeat { onSelect([]) }
            return true
        }
        override func keyDown(with event: NSEvent) {
            if !handleLibraryControlKey(event) { super.keyDown(with: event) }
        }
        override func accessibilityPerformPress() -> Bool { onSelect([]); return true }
    }
}

private struct LibraryPanelDragSurface: NSViewRepresentable {
    let identifier: String
    let coordinateView: () -> NSView?
    let dividerX: CGFloat
    let minimumDistance: CGFloat
    var keyboardResize = false
    let onDrag: (CGSize, Bool) -> Void
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {
        view.librarySurfaceIdentifier = identifier
        view.dividerX = dividerX
        view.coordinateView = coordinateView; view.minimumDistance = minimumDistance
        view.keyboardResize = keyboardResize; view.onDrag = onDrag
        view.setAccessibilityElement(true); view.setAccessibilityRole(.button)
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityLabel("调整资产库宽度")
    }
    final class Host: HorizontalResizeCursorView, CanvasLibraryKeyboardControl, CanvasLibraryNativeSurface {
        var librarySurfaceIdentifier = ""
        var dividerX: CGFloat = 0
        override var acceptsFirstResponder: Bool { keyboardResize }
        var coordinateView: () -> NSView? = { nil }
        var minimumDistance: CGFloat = 1
        var keyboardResize = false
        var onDrag: (CGSize, Bool) -> Void = { _, _ in }
        private var start: CGPoint?
        private var dragged = false
        private var hovering = false
        private func point(_ event: NSEvent) -> CGPoint {
            (coordinateView() ?? window?.contentView ?? self).convert(event.locationInWindow, from: nil)
        }
        override func draw(_ dirtyRect: NSRect) {
            guard hovering || resizeCursorIsDragging else { return }
            let line = CGRect(x: dividerX - 1, y: 0, width: 2, height: bounds.height)
            NSColor.labelColor.withAlphaComponent(resizeCursorIsDragging ? 0.38 : 0.24).setFill()
            line.intersection(dirtyRect).fill()
        }
        override func mouseEntered(with event: NSEvent) {
            super.mouseEntered(with: event)
            hovering = true
            needsDisplay = true
        }
        override func mouseExited(with event: NSEvent) {
            super.mouseExited(with: event)
            hovering = false
            needsDisplay = true
        }
        override func mouseDown(with event: NSEvent) {
            beginResizeCursor()
            needsDisplay = true
            start = point(event); dragged = false
            window?.makeFirstResponder(keyboardResize ? self : nil)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            NSCursor.resizeLeftRight.set()
            let location = point(event), delta = CGSize(width: location.x - start.x, height: location.y - start.y)
            if !dragged && abs(delta.width) < minimumDistance { return }
            dragged = true; onDrag(delta, false)
        }
        override func mouseUp(with event: NSEvent) {
            defer {
                endResizeCursor(with: event)
                hovering = bounds.contains(convert(event.locationInWindow, from: nil))
                needsDisplay = true
            }
            guard let start else { return }
            let location = point(event)
            self.start = nil
            if dragged { onDrag(.init(width: location.x - start.x, height: location.y - start.y), true) }
            dragged = false
        }
        func handleLibraryControlKey(_ event: NSEvent) -> Bool {
            guard keyboardResize, event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
            switch event.keyCode {
            case 123: onDrag(.init(width: -16, height: 0), true)
            case 124: onDrag(.init(width: 16, height: 0), true)
            default: return false
            }
            return true
        }
        override func keyDown(with event: NSEvent) {
            if !handleLibraryControlKey(event) { super.keyDown(with: event) }
        }
        override func accessibilityPerformPress() -> Bool {
            keyboardResize && (window?.makeFirstResponder(self) ?? false)
        }
    }
}

/// Explicit native bounds avoid identifiers being inherited by unrelated buttons.
private struct LibraryMeasuredBounds: NSViewRepresentable {
    let identifier: String
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {
        view.librarySurfaceIdentifier = identifier
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.group)
        view.setAccessibilityIdentifier(identifier)
    }
    final class Host: NSView, CanvasLibraryNativeSurface {
        var librarySurfaceIdentifier = ""
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private struct LibraryPreviewSheet: View {
    let preview: CanvasLibraryBrowser.Preview
    let onClose: () -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onReference: () -> Void
    var referenceTitle = "引用到画布"
    var media: SlotContent.SlotAttachment? {
        preview.attachment ?? preview.entry.summary.cover
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(preview.attachment?.canvasDisplayName ?? preview.entry.title).font(.system(size: 14, weight: .semibold))
                    Text("\(preview.entry.pageName) · \(preview.entry.groupName)").font(.system(size: 11)).foregroundColor(.secondary)
                }
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark").frame(width: 32, height: 32) }
                    .buttonStyle(.plain).keyboardShortcut(.escape, modifiers: [])
            }.padding(16)
            if let media, media.canvasIsImageLike || media.canvasIsVideoLike {
                CanvasFullscreenPreview(target: .init(nodeId: preview.entry.id, attachment: media,
                    pathLabel: preview.entry.title, canArchive: false), onClose: onClose, onArchive: {})
            } else if let text = preview.text {
                ScrollView {
                    Text(text).font(.system(size: 14)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading).padding(24)
                }
            } else if let file = preview.fileURL {
                CanvasFileQuickLook(url: file)
            } else {
                ScrollView {
                    Text(preview.text
                        ?? preview.content.plainText ?? preview.entry.summary.preview)
                        .font(.system(size: 14)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading).padding(24)
                }
            }
            HStack {
                Button(action: onPrevious) { Image(systemName: "chevron.left") }.keyboardShortcut(.leftArrow, modifiers: [])
                Button(action: onNext) { Image(systemName: "chevron.right") }.keyboardShortcut(.rightArrow, modifiers: [])
                Text("← → 切换 · Esc 关闭").font(.system(size: 11)).foregroundColor(.secondary)
                Spacer()
                Button(referenceTitle, action: onReference)
            }.padding(16)
        }.frame(width: 820, height: 580).accessibilityIdentifier("library-full-preview")
    }
}

struct CanvasFileQuickLook: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
    }
    func updateNSView(_ view: QLPreviewView, context: Context) { view.previewItem = url as NSURL }
}

private struct LibraryAssetCover: View {
    let attachment: SlotContent.SlotAttachment
    let revision: String
    @State private var documentImage: NSImage?
    var body: some View {
        Group {
            if attachment.canvasIsImageLike || attachment.canvasIsVideoLike {
                CanvasAttachmentPreviewImage(attachment: attachment, maxPixel: 512,
                    contentMode: attachment.canvasIsVideoLike ? .fit : .fill)
            } else if let documentImage {
                Image(nsImage: documentImage).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: attachment.canvasFallbackSymbol).font(.system(size: 32, weight: .light))
                    .foregroundColor(CanvasSkin.secondaryInk)
            }
        }
        .task(id: revision + attachment.canvasSourceIdentity) {
            guard !attachment.canvasIsImageLike, !attachment.canvasIsVideoLike else { return }
            documentImage = nil
            let aliases = CanvasVideoAsset.shared
            let url = await Task.detached(priority: .utility) {
                attachment.canvasLocalURL.map { aliases.url(for: $0, fileName: attachment.name) }
            }.value
            guard !Task.isCancelled, let url else { return }
            let key = "library-document:\(revision):\(attachment.canvasSourceIdentity)"
            let image = await withCheckedContinuation { continuation in
                ThumbnailProvider.shared.thumbnail(for: url, cacheKey: key, size: CGSize(width: 234, height: 176)) {
                    image, _ in continuation.resume(returning: image)
                }
            }
            guard !Task.isCancelled else { return }
            documentImage = image
        }
    }
}
