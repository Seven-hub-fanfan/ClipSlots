import SwiftUI
import AppKit
import ClipSlotsKit

/// Only this subtree observes token updates; the slot grid and canvas stay outside.
struct AgentWorkspaceView: View {
    @StateObject var directory: AgentConversationDirectory
    private let canvas: CanvasStore?
    private let store: SlotStoreObservable?
    @State private var search = ""
    @State private var showConfig = false
    @State private var navigationVisible = true
    @FocusState private var searchFocused: Bool

    init(model: AgentChatModel) {
        _directory = StateObject(wrappedValue: AgentConversationDirectory(singleModel: model))
        canvas = nil
        store = nil
    }

    init(sessions: AgentSessionStore, canvas: CanvasStore, store: SlotStoreObservable) {
        _directory = StateObject(wrappedValue: sessions.directory)
        self.canvas = canvas
        self.store = store
    }

    private var model: AgentChatModel { directory.selectedModel }

    private var history: [AgentConversationEntry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return directory.entries.filter { saved in
            guard saved.id != model.selectedConversationID else { return false }
            return query.isEmpty || saved.searchableText.localizedCaseInsensitiveContains(query)
                || directory.sourceLabel(saved.source).localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            rail
            if navigationVisible {
                navigation
            }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Label(directory.sourceLabel(directory.selectedSource),
                          systemImage: directory.selectedSource.projectID == nil ? "bubble.left" : "rectangle.3.group")
                    if let reason = directory.readOnlyReason {
                        AppLocalizedText("只读").foregroundColor(.orange).help(reason)
                    }
                    Spacer()
                    if let canvas, let store, directory.selectedSource.projectID != nil {
                        Button(localized: "返回所属画布") {
                            let entry = AgentConversationEntry(model.snapshot, source: directory.selectedSource,
                                                               current: true, running: model.isRunning)
                            if directory.open(entry, canvas: canvas, store: store) {
                                NotificationCenter.default.post(name: .setWorkspaceMode, object: nil,
                                                                userInfo: ["mode": "canvas"])
                            }
                        }.buttonStyle(.plain).accessibilityIdentifier("agent-return-canvas")
                            .disabled(directory.readOnlyReason != nil && !canvas.projects.contains {
                                $0.id == directory.selectedSource.projectID
                            })
                    }
                }
                .font(.system(size: 11)).foregroundColor(TapSkin.secondaryInk)
                .padding(.horizontal, 20).frame(height: 38)
                if let reason = directory.readOnlyReason {
                    Text(reason).font(.system(size: 11)).foregroundColor(TapSkin.secondaryInk)
                        .padding(.horizontal, 20).padding(.bottom, 8)
                }
                if let error = directory.error {
                    Text(error).font(.system(size: 11)).foregroundColor(.orange)
                        .padding(.horizontal, 20).padding(.bottom, 8)
                }
                AgentSidebarView(model: model, isVisible: .constant(true), workspaceMode: .agent,
                                 isReadOnly: directory.readOnlyReason != nil)
                    .id(ObjectIdentifier(model))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(TapSkin.tone(0xffffff, 0x111111))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TapSkin.tone(0xfafafa, 0x111111))
        .sheet(isPresented: $showConfig) { AgentConfigView(isWorkspace: model.usesWorkspaceBackend) }
        .onAppear {
            if let canvas { directory.bind(canvas: canvas) }
            directory.refresh()
        }
    }

    private var rail: some View {
        VStack(spacing: 18) {
            railButton("sidebar.left", "展开或收起会话栏") { navigationVisible.toggle() }
            railButton("house", "主页", selected: true) { navigationVisible = true }
            Spacer()
            railButton("circle.lefthalf.filled", "切换深浅外观") {
                AppearanceDefaults.currentRawValue = AppearanceDefaults.currentRawValue == ThemeMode.light.rawValue
                    ? ThemeMode.dark.rawValue : ThemeMode.light.rawValue
            }
            railButton("gearshape", "连接与设置") { showConfig = true }
        }
        .padding(.vertical, 18)
        .frame(width: 52)
        .background(WorkspaceSidebarStyle.background)
    }

    private func railButton(_ image: String, _ title: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        WorkspaceSidebarRow(title: title, icon: image, selected: selected, dense: true, action: action)
            .frame(width: 36)
            .accessibilityIdentifier("agent-nav-\(title)")
    }

    private func newConversation() {
        if let canvas, let store {
            directory.newConversation(source: directory.selectedSource == .legacyCanvas
                                      ? .workspace : directory.selectedSource, canvas: canvas, store: store)
        } else {
            model.clearHistory()
        }
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Text("Agent")
                    .font(.system(size: 19, weight: .semibold))
                    .accessibilityIdentifier("agent-workspace-title")
                Spacer(minLength: 0)
                Button { searchFocused = true } label: {
                    Image(systemName: "magnifyingglass").frame(width: 24, height: 30)
                }.buttonStyle(.plain).localizedHelp("搜索对话")
            }
            .frame(height: 52)

            HStack(spacing: 0) {
                WorkspaceSidebarRow(title: "新建对话", icon: "square.and.pencil",
                                    helpText: String.localizedStringWithFormat(AppInterfaceStrings.text("新建 · %@"),
                                                                             directory.sourceLabel(directory.selectedSource)),
                                    action: newConversation)
                .accessibilityIdentifier("agent-new-conversation")
                if let canvas, let store {
                    Menu {
                        Button(localized: "Agent 页") { directory.newConversation(source: .workspace, canvas: canvas, store: store) }
                        Button(localized: "编辑助手") { directory.newConversation(source: .edit, canvas: canvas, store: store) }
                        ForEach(canvas.projects) { project in
                            Button(localized: "画布 · " + project.name) {
                                directory.newConversation(source: .project(project.id), canvas: canvas, store: store)
                            }
                        }
                    } label: { Image(systemName: "chevron.down").frame(width: 28, height: 32) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .localizedHelp("选择新会话的来源")
                }
            }

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundColor(TapSkin.faintInk)
                TextField(localized: "搜索对话", text: $search).textFieldStyle(.plain)
                    .focused($searchFocused)
                    .localizedAccessibilityLabel("搜索对话")
                    .accessibilityIdentifier("agent-history-search")
            }
            .font(.system(size: 12))
            .padding(10)
            .background(TapSkin.tone(0xeceef1, 0x202020), in: RoundedRectangle(cornerRadius: 8))

            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: WorkspaceSidebarStyle.rowGap) {
                    AppLocalizedText("当前对话").font(.system(size: 10, weight: .medium))
                        .foregroundColor(TapSkin.faintInk).padding(.vertical, 7)
                    WorkspaceSidebarRow(title: model.currentConversationTitle,
                                        icon: model.isRunning ? "ellipsis.bubble" : "bubble.left",
                                        selected: true, titleIsLiteral: true) {
                        searchFocused = false
                    }
                    .accessibilityIdentifier("agent-current-conversation")
                    AppLocalizedText("最近会话").font(.system(size: 10, weight: .medium))
                        .foregroundColor(TapSkin.faintInk).padding(.top, 16).padding(.bottom, 7)
                    ForEach(history) { conversation in
                        let title = conversation.title.isEmpty
                            ? AppInterfaceStrings.text("未发送草稿") : conversation.title
                        let status = conversation.isRunning ? AppInterfaceStrings.text("· 生成中")
                            : conversation.isCurrent ? AppInterfaceStrings.text("· 当前") : ""
                        let date = conversation.updatedAt.formatted(date: .abbreviated, time: .omitted)
                        let detail = [date, directory.sourceLabel(conversation.source), status]
                            .filter { !$0.isEmpty }.joined(separator: "  ")
                        WorkspaceSidebarRow(title: title, icon: conversation.isRunning ? "ellipsis.bubble" : "bubble.left",
                                            detail: detail, titleIsLiteral: true, helpText: "\(title)\n\(detail)") {
                            if let canvas, let store {
                                directory.open(conversation, canvas: canvas, store: store)
                            } else {
                                model.openConversation(id: conversation.id)
                                directory.rebuild()
                            }
                        }
                            .accessibilityIdentifier("agent-conversation-\(conversation.id.uuidString)")
                    }
                    if history.isEmpty {
                        AppLocalizedText(content: { language in search.isEmpty ? AppInterfaceStrings.text("新的想法，从一次对话开始。", language: language) : AppInterfaceStrings.text("没有匹配的会话", language: language) })
                            .font(.system(size: 11)).foregroundColor(TapSkin.faintInk)
                            .padding(.horizontal, 10).padding(.vertical, 16)
                    }
                }
            }
            Spacer(minLength: 0)
            Divider().opacity(0.4)
            WorkspaceSidebarRow(title: "连接与设置", icon: "circle.inset.filled") { showConfig = true }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .frame(width: 238)
        .frame(maxHeight: .infinity)
        .background(WorkspaceSidebarStyle.background)
        .foregroundColor(TapSkin.ink)
    }

}
