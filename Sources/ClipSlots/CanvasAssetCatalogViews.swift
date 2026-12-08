import SwiftUI
import AppKit
import QuickLook
import ClipSlotsKit

struct CanvasGenerationAsset: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case image, video, audio
        var title: String {
            switch self { case .image: "图片"; case .video: "视频"; case .audio: "音频" }
        }
        var symbol: String {
            switch self { case .image: "photo"; case .video: "film"; case .audio: "waveform" }
        }
    }
    let id: GenerationRunStore.HistoryOutput
    let title: String
    let prompt: String
    let kind: Kind
    let file: URL
    let attachment: SlotContent.SlotAttachment
    var previewURL: URL { CanvasVideoAsset.shared.url(for: file, fileName: title) }

    nonisolated static func load(root: URL, projectIDs: [String]) -> [Self] {
        let records = GenerationRunStore(root: root)
        let hidden = (try? records.hiddenHistoryOutputs()) ?? []
        let runs = projectIDs.flatMap { records.runs(project: $0) }.sorted { $0.startedAt > $1.startedAt }
        var cached: [String: [SlotContent.SlotAttachment]] = [:]
        return runs.flatMap { run -> [Self] in
            guard let kind = Kind(rawValue: run.requestedRequest.kind), !run.outputAttachmentIDs.isEmpty,
                  let separator = run.nodeID.lastIndex(of: "#"),
                  let slot = Int(run.nodeID[run.nodeID.index(after: separator)...]), slot > 0 else { return [] }
            let groupID = String(run.nodeID[..<separator])
            if cached[run.nodeID] == nil {
                cached[run.nodeID] = SpecialSlotStorage.storage(forGroupId: groupID)
                    .getOrUnknown(slot, in: groupID)?.attachments ?? []
            }
            let attachments = cached[run.nodeID] ?? []
            return run.outputAttachmentIDs.compactMap { id in
                guard let uuid = UUID(uuidString: id),
                      let attachment = attachments.first(where: { $0.id == uuid }),
                      let file = attachment.canvasLocalURL else { return nil }
                let key = GenerationRunStore.HistoryOutput(projectID: run.projectID, runID: run.id, attachmentID: uuid)
                guard !hidden.contains(key) else { return nil }
                return Self(id: key, title: attachment.name,
                            prompt: run.requestedRequest.prompt.isEmpty
                                ? run.requestedRequest.providerInputs?["prompt"]?.stringValue ?? ""
                                : run.requestedRequest.prompt, kind: kind, file: file, attachment: attachment)
            }
        }
    }
}

struct CanvasGenerationAssetsView: View {
    @ObservedObject var assets: WorkspaceAssets
    let root: URL
    let projectIDs: [String]
    let slotRevision: Int
    let actionTitle: String
    let onUse: ([CanvasGenerationAsset]) -> Void
    let onSave: (CanvasGenerationAsset, SpecialSlot) -> Void
    @State private var entries: [CanvasGenerationAsset] = []
    @State private var loading = true
    @State private var selecting = false
    @State private var selection = Set<GenerationRunStore.HistoryOutput>()
    @State private var pendingDeletion = Set<GenerationRunStore.HistoryOutput>()
    @State private var hiddenHere = Set<GenerationRunStore.HistoryOutput>()
    @State private var confirmingDeletion = false
    @State private var deleting = false
    @State private var deletionError: String?
    @State private var preview: URL?

    private var visible: [CanvasGenerationAsset] {
        let term = assets.historyQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter {
            !hiddenHere.contains($0.id) && (assets.historyFilter == nil || $0.kind == assets.historyFilter)
                && (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) || $0.prompt.localizedCaseInsensitiveContains(term))
        }
    }
    private var chosen: [CanvasGenerationAsset] { visible.filter { selection.contains($0.id) } }
    private var allVisibleSelected: Bool { !visible.isEmpty && chosen.count == visible.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 3) {
                filter(nil)
                ForEach(CanvasGenerationAsset.Kind.allCases, id: \.self) { filter($0) }
                Spacer(minLength: 4)
                Button { selecting.toggle(); selection.removeAll() } label: {
                    AppLocalizedText(selecting ? "取消" : "选择").font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8).frame(height: 28)
                }.buttonStyle(WorkspaceAssetChromeButtonStyle(selected: selecting))
                    .disabled((visible.isEmpty && !selecting) || deleting)
                    .accessibilityIdentifier("canvas-history-select")
            }.padding(.horizontal, 16)
            if selecting { selectionActions }
            if loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visible.isEmpty {
                CanvasAssetEmpty(title: entries.allSatisfy { hiddenHere.contains($0.id) } ? "暂无历史记录" : "没有相关素材")
            } else {
                ScrollView {
                    let list = assets.historyPresentation == .list
                    LazyVGrid(columns: [GridItem(list ? .flexible() : .adaptive(minimum: 145), spacing: 10)], spacing: 10) {
                        ForEach(visible) { entry in cell(entry, list: list) }
                    }.padding(.horizontal, 16).padding(.bottom, 12)
                        .background(ScrollTrackAutoFade(initiallyHidden: true).frame(width: 0, height: 0))
                }
            }
        }
        .task(id: projectIDs.sorted().joined(separator: ":") + ":\(slotRevision)") {
            let result = await Task.detached(priority: .utility) { CanvasGenerationAsset.load(root: root, projectIDs: projectIDs) }.value
            guard !Task.isCancelled else { return }
            entries = result
            selection.formIntersection(Set(result.map(\.id)))
            loading = false
        }
        .onChange(of: assets.historyFilter) { _ in selection.removeAll() }
        .onChange(of: assets.historyQuery) { _ in selection.removeAll() }
        .quickLookPreview($preview)
        .alert(localizedFormat("删除 %d 条生成历史？", pendingDeletion.count), isPresented: $confirmingDeletion) {
            Button(localized: "取消", role: .cancel) { pendingDeletion.removeAll() }
            Button(localized: "删除", role: .destructive, action: deleteHistory)
                .accessibilityIdentifier("canvas-history-confirm-delete")
        } message: {
            AppLocalizedText("仅移除历史记录，原文件和画布内容会保留。")
        }
        .alert(localizedFormat("无法删除生成历史"), isPresented: Binding(
            get: { deletionError != nil }, set: { if !$0 { deletionError = nil } })) {
            Button(localized: "好") { deletionError = nil }
        } message: { Text(verbatim: deletionError ?? "") }
    }

    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    private func localizedFormat(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: AppInterfaceStrings.text(key, language: AppInterfaceLanguage(rawValue: languageRaw) ?? .chinese),
               arguments: arguments)
    }

    private var selectionActions: some View {
        HStack(spacing: 4) {
            Button {
                selection = allVisibleSelected ? [] : Set(visible.map(\.id))
            } label: {
                AppLocalizedText(allVisibleSelected ? "取消全选" : "全选")
                    .font(.system(size: 12, weight: .medium)).padding(.horizontal, 8).frame(height: 28)
            }.buttonStyle(WorkspaceAssetChromeButtonStyle())
                .disabled(visible.isEmpty || deleting)
                .accessibilityIdentifier("canvas-history-select-all")
            Text(verbatim: localizedFormat("已选 %d 项", chosen.count))
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(LibraryAppearance.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            historyAction("folder", "打开文件所在位置", id: "canvas-history-reveal-selection") { reveal(chosen) }
            historyAction("arrow.up.right", actionTitle, id: "canvas-history-use-selection") {
                onUse(chosen); selection.removeAll(); selecting = false
            }
            historyAction("trash", "删除", id: "canvas-history-delete-selection") { requestDeletion(chosen) }
        }.padding(.horizontal, 16)
    }

    private func historyAction(_ icon: String, _ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13)).frame(width: 28, height: 28).contentShape(Rectangle())
        }.buttonStyle(WorkspaceAssetChromeButtonStyle())
            .localizedAccessibilityLabel(title).localizedHelp(title)
            .accessibilityIdentifier(id).disabled(chosen.isEmpty || deleting)
    }

    private func reveal(_ selected: [CanvasGenerationAsset]) {
        let files = Array(Set(selected.map(\.file))).filter { FileManager.default.fileExists(atPath: $0.path) }
        if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }

    private func requestDeletion(_ selected: [CanvasGenerationAsset]) {
        guard !deleting, !selected.isEmpty else { return }
        pendingDeletion = Set(selected.map(\.id))
        confirmingDeletion = true
    }

    private func deleteHistory() {
        let keys = pendingDeletion
        pendingDeletion.removeAll()
        deleting = true
        Task {
            defer { deleting = false }
            let result = await Task.detached(priority: .userInitiated) {
                Result { try GenerationRunStore(root: root).hideHistoryOutputs(keys) }
            }.value
            switch result {
            case .success:
                hiddenHere.formUnion(keys)
                entries.removeAll { keys.contains($0.id) }
                selection.subtract(keys)
                if visible.isEmpty { selecting = false }
            case .failure(let error): deletionError = error.localizedDescription
            }
        }
    }

    private func filter(_ kind: CanvasGenerationAsset.Kind?) -> some View {
        Button { assets.historyFilter = kind } label: {
            AppLocalizedText(kind?.title ?? "全部").font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 9).frame(height: 28).contentShape(Rectangle())
        }.buttonStyle(WorkspaceAssetChromeButtonStyle(radius: 999, selected: assets.historyFilter == kind))
            .accessibilityAddTraits(assets.historyFilter == kind ? .isSelected : [])
            .accessibilityIdentifier("canvas-history-filter-\(kind?.rawValue ?? "all")")
    }

    private func cell(_ item: CanvasGenerationAsset, list: Bool) -> some View {
        let layout = list ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
        return Button {
            if selecting {
                if !selection.insert(item.id).inserted { selection.remove(item.id) }
            } else { preview = item.previewURL }
        } label: {
            layout {
                Group {
                    if item.kind == .audio {
                        Image(systemName: item.kind.symbol).foregroundStyle(LibraryAppearance.secondary)
                    } else {
                        CanvasAttachmentPreviewImage(attachment: item.attachment, maxPixel: 320, contentMode: .fit)
                    }
                }.frame(maxWidth: list ? 58 : .infinity).frame(height: list ? 36 : 102)
                    .background(LibraryAppearance.empty, in: RoundedRectangle(cornerRadius: 6))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(alignment: .topTrailing) {
                        if selection.contains(item.id) {
                            Image(systemName: "checkmark.circle.fill").padding(5)
                        }
                    }
                Text(verbatim: item.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(4).contentShape(Rectangle())
        }.buttonStyle(WorkspaceAssetChromeButtonStyle(selected: selection.contains(item.id)))
            .accessibilityIdentifier("canvas-history-item")
            .help(item.prompt)
            .contextMenu {
                Button(localized: "预览") { preview = item.previewURL }
                Button(localized: actionTitle) { onUse([item]) }
                if !assets.canvasBrowser.groups.isEmpty {
                    Menu(localizedContent: { AppInterfaceStrings.text("保存到素材库", language: $0) }) {
                        ForEach(assets.canvasBrowser.pages) { page in
                            let groups = assets.canvasBrowser.groups.filter { $0.pageId == page.id }
                            if !groups.isEmpty {
                                Menu(page.name) {
                                    ForEach(groups) { group in Button(group.name) { onSave(item, group) } }
                                }
                            }
                        }
                    }
                }
                Button(localized: "打开文件所在位置") { reveal([item]) }
                Button(localized: "删除", role: .destructive) { requestDeletion([item]) }
            }
    }
}

struct CanvasAssetTemplatesView: View {
    @ObservedObject var assets: WorkspaceAssets
    let root: URL
    let projectID: String
    let canInsert: Bool
    let coordinateView: () -> NSView?
    let panelFrame: CGRect?
    let insert: ((WorkflowSkill, CGPoint?) async throws -> Void)?
    @State private var entries: [WorkflowSkillStore.Entry] = []
    @State private var selected: WorkflowSkillStore.Entry?
    @State private var previews: [UUID: WorkflowSkill] = [:]
    @State private var error: String?
    @State private var loading = true
    @State private var refresh = 0
    @State private var inserting = false
    @State private var dragging: UUID?

    private var visible: [WorkflowSkillStore.Entry] {
        let term = assets.templateQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter {
            term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || $0.summary.localizedCaseInsensitiveContains(term)
                || $0.tags?.contains(where: { $0.localizedCaseInsensitiveContains(term) }) == true
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            if loading { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if visible.isEmpty {
                CanvasAssetEmpty(title: entries.isEmpty ? "暂无工作流 · 从画布编组保存" : "没有匹配的工作流")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 10)], spacing: 10) {
                        ForEach(visible, content: workflowCard)
                    }.padding(.horizontal, 16).padding(.bottom, 12)
                        .background(ScrollTrackAutoFade(initiallyHidden: true).frame(width: 0, height: 0))
                }
                if let selected, let skill = previews[selected.id] { details(skill) }
                else if selected != nil { ProgressView().controlSize(.small).padding(8) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(projectID):\(refresh)") {
            let list = await Task.detached(priority: .utility) {
                WorkflowSkillStore(root: root).list(projectID: projectID).sorted { $0.savedAt > $1.savedAt }
            }.value
            guard !Task.isCancelled else { return }
            entries = list
            previews = previews.filter { id, skill in list.contains { $0.id == id && $0.version == skill.version } }
            if let focused = assets.templateFocus?.templateID, let match = list.first(where: { $0.id == focused }),
               selected?.id != focused { selected = match }
            else if let current = selected { selected = list.first { $0.id == current.id } }
            loading = false
        }
        .onChange(of: projectID) { _ in selected = nil; entries = []; previews = [:]; loading = true }
        .onChange(of: assets.templateFocus) { focus in
            if let match = entries.first(where: { $0.id == focus?.templateID }) { selected = match }
        }
        .onChange(of: assets.templateQuery) { _ in
            if !visible.contains(where: { $0.id == selected?.id }) { selected = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: .workspaceWorkflowTemplateSaved)) { _ in refresh += 1 }
        .alert(AppInterfaceStrings.text("无法使用工作流"),
               isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(localized: "好") { error = nil }
        } message: { Text(verbatim: error ?? "") }
    }

    private func workflowCard(_ entry: WorkflowSkillStore.Entry) -> some View {
        let active = selected?.id == entry.id
        return VStack(alignment: .leading, spacing: 6) {
            if let skill = previews[entry.id] {
                WorkflowSkillGraphView(nodes: skill.graph.nodes, edges: skill.graph.edges, height: 93, showsEdgeList: false)
                    .accessibilityHidden(true)
            } else {
                CanvasTemplateCover(root: root, entry: entry).frame(height: 93)
            }
            Text(verbatim: entry.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
        }.padding(5)
            .background(active ? LibraryAppearance.field : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(active ? LibraryAppearance.secondary.opacity(0.6) : LibraryAppearance.border)
                    .allowsHitTesting(false)
            }
            .overlay {
                LibraryAssetPointer(identifier: "canvas-template-item", title: entry.name, selected: active,
                    coordinateView: coordinateView, onSelect: { _ in selected = entry },
                    onPreview: { selected = entry }, onDragChanged: { _ in
                        if canInsert, coordinateView() != nil { dragging = entry.id }
                    }, onDragEnded: { point in
                        let activeDrag = dragging == entry.id
                        dragging = nil
                        guard activeDrag, canInsert, panelFrame?.contains(point) == false else { return }
                        add(entry, at: point)
                    })
            }
            .opacity(dragging == entry.id ? 0.55 : 1)
            .task(id: entry.version) {
                guard previews[entry.id]?.version != entry.version else { return }
                do {
                    let skill = try await load(entry)
                    guard !Task.isCancelled else { return }
                    previews[entry.id] = skill
                } catch {
                    if !Task.isCancelled && selected?.id == entry.id { self.error = error.localizedDescription; selected = nil }
                }
            }
    }

    private func load(_ entry: WorkflowSkillStore.Entry) async throws -> WorkflowSkill {
        try await Task.detached(priority: .userInitiated) {
            try WorkflowSkillStore(root: root).load(entry, projectID: projectID)
        }.value
    }

    private func add(_ entry: WorkflowSkillStore.Entry, at point: CGPoint? = nil) {
        guard canInsert, let insert, !inserting else { return }
        inserting = true
        Task {
            defer { inserting = false }
            do {
                let skill: WorkflowSkill
                if let cached = previews[entry.id], cached.version == entry.version { skill = cached }
                else { skill = try await load(entry) }
                try await insert(skill, point)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func details(_ skill: WorkflowSkill) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: skill.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Button { selected = nil } label: { Image(systemName: "xmark").frame(width: 25, height: 25) }
                    .buttonStyle(WorkspaceAssetChromeButtonStyle()).localizedAccessibilityLabel("关闭预览")
            }
            WorkflowSkillGraphView(nodes: skill.graph.nodes, edges: skill.graph.edges, height: 150, showsEdgeList: false)
                .accessibilityIdentifier("canvas-workflow-graph-preview")
            HStack {
                Spacer(minLength: 0)
                Button(localized: inserting ? "正在添加…" : "添加到画布") { if let selected { add(selected) } }
                    .buttonStyle(AppControlButtonStyle(role: .primary))
                    .disabled(!canInsert || insert == nil || inserting)
                    .localizedHelp(canInsert ? "添加到画布" : "请先打开一个画布项目")
                    .accessibilityIdentifier("canvas-template-use")
            }
        }.padding(.horizontal, 16).padding(.vertical, 10)
            .background(alignment: .top) { Rectangle().fill(LibraryAppearance.border).frame(height: 1) }
    }
}

extension Notification.Name {
    static let workspaceWorkflowTemplateSaved = Notification.Name("workspaceWorkflowTemplateSaved")
}

private struct CanvasAssetEmpty: View {
    let title: String
    var body: some View {
        AppLocalizedText(title).font(.system(size: 13))
            .foregroundStyle(LibraryAppearance.secondary).padding(.top, 75)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
