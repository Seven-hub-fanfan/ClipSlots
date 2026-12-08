import SwiftUI
import ClipSlotsKit

struct WorkspaceSidebarChrome<Content: View>: View {
    @Binding var collapsed: Bool
    @Binding var width: CGFloat
    let resizeIdentifier: String
    let collapseIdentifier: String
    var footerClearance: CGFloat = 0
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceTeamSwitcher(compact: collapsed)
                .padding(.horizontal, 8).padding(.top, 5).padding(.bottom, 5)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            WorkspaceSidebarRow(title: collapsed ? "展开侧栏" : "收起侧栏",
                                icon: collapsed ? "sidebar.left" : "sidebar.leading",
                                dense: collapsed) { collapsed.toggle() }
                .accessibilityIdentifier(collapseIdentifier)
                .padding(WorkspaceSidebarStyle.contentInsets(collapsed: collapsed))
            WorkspaceAccountMenu(compact: collapsed, trailingClearance: collapsed ? 0 : footerClearance)
                .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 8)
        }
        .frame(width: WorkspaceSidebarStyle.width(width, collapsed: collapsed))
        .padding(.top, CinemapDesktopChrome.headerHeight)
        .background(WorkspaceSidebarStyle.background)
        .overlay(alignment: .trailing) {
            if !collapsed {
                WorkspaceSidebarResizeSurface(width: $width, identifier: resizeIdentifier)
                    .frame(width: WorkspaceSidebarStyle.resizeHandleWidth)
                    .localizedHelp("调整侧栏宽度")
            }
        }
    }
}

struct SpaceWorkspaceSidebar<Search: View, Mascot: View>: View {
    @ObservedObject var store: SlotStoreObservable
    @ObservedObject var teams: WorkspaceTeamDirectory
    @Binding var collapsed: Bool
    @Binding var width: CGFloat
    let onCreatePage: () -> Void
    let onRenamePage: (String, String) -> Void
    let onDeletePage: (String, String) -> Void
    let onFocusSearch: () -> Void
    let onHideSearch: () -> Void
    let onConnect: () -> Void
    @Binding var showingTrash: Bool
    @ViewBuilder var search: () -> Search
    @ViewBuilder var mascot: () -> Mascot
    @State private var clippedEdges = ScrollTrackAutoFade.ClippedEdges()
    @State private var searchExpanded = false

    var body: some View {
        WorkspaceSidebarChrome(collapsed: $collapsed, width: $width,
                               resizeIdentifier: "space-sidebar-resize", collapseIdentifier: "space-sidebar-collapse",
                               footerClearance: 92) {
            VStack(spacing: WorkspaceSidebarStyle.rowGap) {
                WorkspaceSidebarRow(title: "新建页面", icon: "plus", dense: collapsed, action: onCreatePage)
                    .accessibilityIdentifier("space-sidebar-new-page")
                WorkspaceSidebarRow(title: "搜索", icon: "magnifyingglass", selected: searchExpanded && !collapsed,
                                    dense: collapsed) {
                    if collapsed {
                        collapsed = false
                        searchExpanded = true
                    } else {
                        searchExpanded.toggle()
                    }
                    if searchExpanded {
                        showingTrash = false
                        onFocusSearch()
                    } else {
                        onHideSearch()
                    }
                }
                .accessibilityIdentifier("space-sidebar-search")
                if searchExpanded && !collapsed { search().frame(maxWidth: .infinity) }
                if store.isSlotConnectionEnabled {
                    let edges = store.currentConnectionMap.edges.count
                    WorkspaceSidebarRow(title: "连接", icon: "point.3.connected.trianglepath.dotted",
                                        dense: collapsed, count: edges > 0 ? edges : nil,
                                        helpText: AppInterfaceStrings.text("打开节点连接工具"), action: onConnect)
                        .accessibilityIdentifier("slot-connection-entry")
                        #if DEBUG
                        .background(MainWindowChromeRegression.SurfaceBounds(.connection))
                        #endif
                }
                WorkspaceSidebarRow(title: "回收站", icon: "workspace-trash", selected: showingTrash, dense: collapsed) {
                    if collapsed { collapsed = false; showingTrash = true }
                    else { showingTrash.toggle() }
                    if showingTrash {
                        searchExpanded = false
                        onHideSearch()
                    }
                }
                .accessibilityIdentifier("space-sidebar-trash")
                if showingTrash && !collapsed {
                    SpaceTrashView(storage: store.specialStorage, scopeID: teams.activeID,
                                   pageAssignments: teams.assignments(in: .space),
                                   livePageIDs: store.pages.map(\.id),
                                   onClose: { showingTrash = false },
                                   onRestore: store.refreshAfterSpaceTrashRestore)
                        .id(teams.activeID)
                } else {
                    pageList
                }
            }
            .padding(WorkspaceSidebarStyle.contentInsets(collapsed: collapsed))
            .onChange(of: collapsed) { folded in
                if folded && searchExpanded { searchExpanded = false; onHideSearch() }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !collapsed {
                mascot()
                    .frame(width: HeaderMascotView.canvasSide, height: HeaderMascotView.canvasSide)
                    .padding(.trailing, 8)
                    .padding(.bottom, 6)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("space-workspace-sidebar")
    }

    private var pageList: some View {
        ScrollView {
            VStack(spacing: 0) {
                LazyVStack(spacing: WorkspaceSidebarStyle.rowGap) {
                    ForEach(store.pages.filter { teams.contains($0.id, in: .space) }) { page in
                        WorkspaceSidebarRow(title: page.name, icon: "folder", selected: page.id == store.currentPageId,
                                            dense: collapsed, titleIsLiteral: true) {
                            showingTrash = false
                            if page.id != store.currentPageId { store.switchToPage(id: page.id, fromNavigation: true) }
                        }
                        .accessibilityIdentifier("space-sidebar-page-\(page.id)")
                        .contextMenu {
                            Button { onRenamePage(page.id, page.name) } label: {
                                Label(localized: "重命名", systemImage: "pencil")
                            }
                            Button(role: .destructive) { onDeletePage(page.id, page.name) } label: {
                                Label(localized: "删除页面", systemImage: "trash")
                            }
                            .disabled(page.id == "default_page" || store.pages.count <= 1)
                        }
                    }
                }
            }
            // Attach to the scroll document, as on the slot grid.
            .background(ScrollTrackAutoFade(initiallyHidden: true) { clippedEdges = $0 }.frame(width: 0, height: 0))
        }
        .overlay(alignment: .top) { if clippedEdges.top { pageFade(.top, to: .bottom) } }
        .overlay(alignment: .bottom) { if clippedEdges.bottom { pageFade(.bottom, to: .top) } }
        .accessibilityIdentifier("space-sidebar-page-list")
    }

    private func pageFade(_ start: UnitPoint, to end: UnitPoint) -> some View {
        LinearGradient(colors: [WorkspaceSidebarStyle.background, WorkspaceSidebarStyle.background.opacity(0)],
                       startPoint: start, endPoint: end)
            .frame(height: 11)
            .padding(.trailing, 12)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct WorkspaceIdentityBadge: View {
    var name: String?
    let symbol: String
    var size: CGFloat = 24
    var round = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: round ? size / 2 : size * 0.24)
        Group {
            if let letter = name?.first {
                Text(String(letter).uppercased()).font(.system(size: size * 0.43, weight: .semibold))
            } else {
                Image(systemName: symbol).font(.system(size: size * 0.46, weight: .medium))
            }
        }
        .foregroundStyle(WorkspaceSidebarStyle.foreground)
        .frame(width: size, height: size)
        .background(WorkspaceSidebarStyle.selected, in: shape)
        .accessibilityHidden(true)
    }
}

private struct WorkspaceChromeTrigger<Badge: View>: View {
    let title: String
    let compact: Bool
    let selected: Bool
    var indicator: String? = nil
    var trailingClearance: CGFloat = 0
    let action: () -> Void
    @ViewBuilder var badge: () -> Badge

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                badge()
                if !compact {
                    Text(verbatim: title).font(WorkspaceSidebarStyle.rowTitleFont).lineLimit(1)
                    Spacer(minLength: 2)
                    if let indicator {
                        Image(systemName: indicator).font(.system(size: 10, weight: .medium))
                            .foregroundStyle(WorkspaceSidebarStyle.secondary).accessibilityHidden(true)
                    }
                }
            }
            .padding(.horizontal, compact ? 0 : 8)
            .padding(.trailing, trailingClearance)
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceChromeButtonStyle(selected: selected))
        .accessibilityLabel(title)
        .accessibilityValue(AppInterfaceStrings.text(selected ? "已展开" : "已收起"))
        .help(title)
    }
}

private struct WorkspaceChromeButtonStyle: ButtonStyle {
    let selected: Bool
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(WorkspaceSidebarStyle.foreground)
            .background(configuration.isPressed ? WorkspaceSidebarStyle.pressed :
                selected ? WorkspaceSidebarStyle.selected : hover ? WorkspaceSidebarStyle.hover : .clear,
                in: RoundedRectangle(cornerRadius: WorkspaceSidebarStyle.radius))
            .onHover { hover = $0 }
    }
}

private struct WorkspaceMenuSurface<Content: View>: View {
    let width: CGFloat
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 3, content: content)
            .padding(7).frame(width: width)
            .background(AppTheme.elevatedBackground(scheme))
    }
}

private struct WorkspaceTeamSwitcher: View {
    let compact: Bool
    @ObservedObject private var directory = WorkspaceTeamDirectory.shared
    @State private var presented = false
    @State private var creating = false
    @State private var issue: String?

    var body: some View {
        WorkspaceChromeTrigger(title: directory.title, compact: compact, selected: presented,
                               indicator: "chevron.up.chevron.down", action: { presented.toggle() }) {
            WorkspaceIdentityBadge(name: directory.activeTeam?.name, symbol: "square.stack.3d.up")
        }
        .accessibilityIdentifier("workspace-team-switcher")
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            WorkspaceMenuSurface(width: 266) {
                WorkspaceTeamOptions(directory: directory, select: { id in
                    do { try directory.select(id); presented = false }
                    catch { issue = error.localizedDescription }
                })
                Divider().padding(.horizontal, 8).padding(.vertical, 3)
                WorkspaceSidebarRow(title: "创建团队", icon: "plus", action: {
                    presented = false
                    creating = true
                })
                .accessibilityIdentifier("workspace-team-create")
                if let issue { Text(issue).font(.system(size: 11)).foregroundStyle(.red).padding(8) }
            }
        }
        .sheet(isPresented: $creating) { WorkspaceTeamCreation(directory: directory) }
    }
}

private struct WorkspaceTeamOptions: View {
    @ObservedObject var directory: WorkspaceTeamDirectory
    let select: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 3) {
                team(id: WorkspaceTeamDirectory.personalID, name: AppInterfaceStrings.text("个人空间"), personal: true)
                ForEach(directory.teams) { team(id: $0.id, name: $0.name, personal: false) }
            }
        }
        .frame(height: min(244, CGFloat(48 + directory.teams.count * 51)))
    }

    private func team(id: String, name: String, personal: Bool) -> some View {
        WorkspaceSidebarRow(title: name, icon: personal ? "person.crop.square" : "person.2",
                            selected: directory.activeID == id,
                            detail: AppInterfaceStrings.text(personal ? "仅自己可见" : "仅此设备"),
                            trailingIcon: directory.activeID == id ? "checkmark" : nil,
                            titleIsLiteral: true) { select(id) }
            .accessibilityIdentifier("workspace-team-\(id)")
    }
}

private struct WorkspaceTeamCreation: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var directory: WorkspaceTeamDirectory
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AppLocalizedText("创建团队").font(.system(size: 20, weight: .semibold))
            TextField(AppInterfaceStrings.text("团队名称"), text: $name)
                .textFieldStyle(.roundedBorder).accessibilityIdentifier("workspace-team-name")
            AppLocalizedText("团队项目保存在此设备。").foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(localized: "取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(localized: "创建") {
                    do { _ = try directory.create(name); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("workspace-team-create-confirm")
            }
        }
        .padding(24).frame(width: 360)
    }
}

struct WorkspaceTeamsSettings: View {
    @ObservedObject private var directory = WorkspaceTeamDirectory.shared
    @State private var creating = false
    @State private var error: String?
    var body: some View {
        SettingsGroup(title: "切换空间") {
            VStack(alignment: .leading, spacing: 10) {
                WorkspaceTeamOptions(directory: directory) {
                    do { try directory.select($0); error = nil }
                    catch { self.error = error.localizedDescription }
                }
                WorkspaceSidebarRow(title: "创建团队", icon: "plus") { creating = true }
                if let error { Text(error).foregroundStyle(.red) }
            }.padding(10)
        }
        .sheet(isPresented: $creating) { WorkspaceTeamCreation(directory: directory) }
    }
}

struct WorkspaceAccountMenu: View {
    let compact: Bool
    var trailingClearance: CGFloat = 0
    @ObservedObject private var account = ClipFlowAccountStore.shared
    @AppStorage(AppearanceDefaults.key) private var appearance = AppearanceDefaults.theme.rawValue
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var language = AppInterfaceLanguage.chinese.rawValue
    @State private var presented = false
    @State private var section: Section = .account
    private enum Section { case account, language, appearance, help }

    private var name: String {
        account.identity?.email.split(separator: "@", maxSplits: 1).first.map(String.init)
            ?? AppInterfaceStrings.text("本地账户")
    }

    var body: some View {
        WorkspaceChromeTrigger(title: name, compact: compact, selected: presented,
                               trailingClearance: trailingClearance, action: {
            section = .account
            presented.toggle()
        }) {
            WorkspaceIdentityBadge(name: account.identity.map { _ in name }, symbol: "person", round: true)
        }
        .accessibilityIdentifier("clipflow-account-open")
        .popover(isPresented: $presented, arrowEdge: .top) {
            WorkspaceMenuSurface(width: 236) { menu }
                .task { await account.restoreIfNeeded() }
        }
    }

    @ViewBuilder private var menu: some View {
        switch section {
        case .account:
            HStack(spacing: 10) {
                WorkspaceIdentityBadge(name: account.identity.map { _ in name }, symbol: "person", size: 32, round: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    if let identity = account.identity {
                        Text(verbatim: identity.email).font(.system(size: 11)).lineLimit(1)
                            .foregroundStyle(WorkspaceSidebarStyle.secondary)
                    }
                }
            }.padding(8).accessibilityElement(children: .combine)
            Divider().padding(.horizontal, 8).padding(.vertical, 3)
            WorkspaceSidebarRow(title: language == AppInterfaceLanguage.english.rawValue ? "English" : "简体中文",
                                icon: "globe", trailingIcon: "chevron.right", titleIsLiteral: true) { section = .language }
            WorkspaceSidebarRow(title: "外观", icon: "sun.max", trailingIcon: "chevron.right") { section = .appearance }
                .accessibilityIdentifier("workspace-account-appearance")
            WorkspaceSidebarRow(title: "账户管理", icon: "gearshape") { open(.profile) }
                .accessibilityIdentifier("workspace-account-management")
            WorkspaceSidebarRow(title: "帮助", icon: "questionmark.circle", trailingIcon: "chevron.right") { section = .help }
            if account.identity != nil {
                Divider().padding(.horizontal, 8).padding(.vertical, 3)
                WorkspaceSettingsSignOutRow { presented = false }
            } else if account.isConfigured {
                WorkspaceSidebarRow(title: "登录或注册", icon: "arrow.right.square") { open(.profile) }
            }
        case .language:
            back("语言")
            ForEach(AppInterfaceLanguage.allCases) { item in
                let selected = language == item.rawValue
                WorkspaceSidebarRow(title: item == .english ? "English" : "简体中文", icon: "globe", selected: selected,
                                    trailingIcon: selected ? "checkmark" : nil, titleIsLiteral: true) { language = item.rawValue }
            }
        case .appearance:
            back("外观")
            ForEach(ThemeMode.allCases) { mode in
                let selected = appearance == mode.rawValue
                WorkspaceSidebarRow(title: mode.title, icon: mode.icon, selected: selected,
                                    trailingIcon: selected ? "checkmark" : nil) { appearance = mode.rawValue }
                    .accessibilityIdentifier("workspace-appearance-\(mode.rawValue)")
            }
        case .help:
            back("帮助")
            WorkspaceSidebarRow(title: "快捷键", icon: "keyboard") { open(.shortcut) }
            WorkspaceSidebarRow(title: "系统权限", icon: "lock.shield") { open(.permission) }
        }
    }

    private func back(_ title: String) -> some View {
        WorkspaceSidebarRow(title: title, icon: "chevron.left") { section = .account }
            .accessibilityHint(AppInterfaceStrings.text("返回"))
    }

    private func open(_ category: SettingsCategory) {
        presented = false
        category.open()
    }
}

struct WorkspaceSettingsSignOutRow: View {
    var after: () -> Void = {}
    @ObservedObject private var account = ClipFlowAccountStore.shared
    var body: some View {
        if account.identity != nil {
            WorkspaceSidebarRow(title: "退出登录", icon: "rectangle.portrait.and.arrow.right", destructive: true) {
                after()
                Task { await account.signOut() }
            }
            .disabled(account.operation != nil)
        }
    }
}
