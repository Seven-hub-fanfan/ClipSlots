import SwiftUI
import WebKit
import ClipSlotsKit

/// The same WebKit document stays mounted when Canvas and Cinemap exchange
/// their main content. Search, collapse and scroll belong to this one sidebar.
struct WorkspaceProjectSidebar: View {
    @ObservedObject var owner: CinemapWorkspaceOwner
    @ObservedObject var canvas: CanvasStore
    @ObservedObject var assets: WorkspaceAssets
    let mode: WorkspaceMode
    let onAction: (String, String, String) -> Void
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var teams = WorkspaceTeamDirectory.shared
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var language = AppInterfaceLanguage.chinese.rawValue

    var body: some View {
        WorkspaceSidebarChrome(collapsed: $owner.sidebarCollapsed, width: $owner.sidebarWidth,
                               resizeIdentifier: "workspace-project-sidebar-resize",
                               collapseIdentifier: "workspace-project-sidebar-collapse") {
            ProjectSidebarWebHost(owner: owner, canvas: canvas, assets: assets, mode: mode,
                                 dark: scheme == .dark, language: language, teamID: teams.activeID, onAction: onAction)
        }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("workspace-project-sidebar")
            #if DEBUG
            .onAppear { WorkspaceProjectSidebarProbeBridge.current = owner }
            #endif
    }
}

struct WorkspaceSidebarResizeSurface: NSViewRepresentable {
    @Binding var width: CGFloat
    var maximumWidth = WorkspaceSidebarStyle.widthRange.upperBound
    let identifier: String
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {
        view.width = $width
        view.maximumWidth = maximumWidth
        view.librarySurfaceIdentifier = identifier
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityLabel(AppInterfaceStrings.text("调整侧栏宽度"))
    }
    final class Host: HorizontalResizeCursorView, CanvasLibraryNativeSurface {
        var librarySurfaceIdentifier = ""
        var width: Binding<CGFloat>?
        var maximumWidth = WorkspaceSidebarStyle.widthRange.upperBound
        private var start: (x: CGFloat, width: CGFloat)?
        override func mouseDown(with event: NSEvent) {
            guard let width else { return }
            start = (event.locationInWindow.x, width.wrappedValue)
            beginResizeCursor()
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            NSCursor.resizeLeftRight.set()
            let value = WorkspaceSidebarStyle.clamped(start.width + event.locationInWindow.x - start.x, maximum: maximumWidth)
            if width?.wrappedValue != value { width?.wrappedValue = value }
        }
        override func mouseUp(with event: NSEvent) {
            mouseDragged(with: event)
            start = nil
            endResizeCursor(with: event)
        }
    }
}

#if DEBUG
enum WorkspaceProjectSidebarProbeBridge {
    static weak var current: CinemapWorkspaceOwner?
}
#endif

private struct ProjectSidebarWebHost: NSViewRepresentable {
    let owner: CinemapWorkspaceOwner
    @ObservedObject var canvas: CanvasStore
    let assets: WorkspaceAssets
    let mode: WorkspaceMode
    let dark: Bool
    let language: String
    let teamID: String
    let onAction: (String, String, String) -> Void

    func makeNSView(context: Context) -> WKWebView {
        owner.configureSidebar(mode: mode, canvas: canvas, assets: assets, teamID: teamID, onAction: onAction)
        return owner.mountSidebar(root: canvas.projectHomeInput().root, dark: dark)
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        owner.configureSidebar(mode: mode, canvas: canvas, assets: assets, teamID: teamID, onAction: onAction)
        owner.setTheme(dark)
    }
}
