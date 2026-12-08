#if DEBUG || CINEMAP_INSPECTION
import AppKit
import SwiftUI
import ClipSlotsKit

/// Exercises mounted production controls using minimal isolated data.
@MainActor enum UIPolishRegression {
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard env["CLIPSLOTS_UI_POLISH_REGRESSION"] == "1",
              let path = env["CLIPSLOTS_DATA_DIR"],
              (path.hasPrefix("/private/tmp/clipslots-ui-147/fixtures/polish/") ||
               path.hasPrefix("/private/tmp/clipflow-compression-192/native/data")),
              let output = env["CLIPSLOTS_UI_POLISH_REPORT"] else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in await run(root: URL(fileURLWithPath: path), output: URL(fileURLWithPath: output)) }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { _ in exit(1) }
        NSApplication.shared.run()
        exit(1)
    }

    private static func run(root: URL, output: URL) async {
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let oldAppearance = NSApp.appearance
        let sidebarKey = "clipflow.projectSidebar.collapsed"
        let oldSidebar = UserDefaults.standard.object(forKey: sidebarKey)
        let compressionKey = PackCompressionLevel.preferenceKey
        let oldCompression = UserDefaults.standard.object(forKey: compressionKey)
        UserDefaults.standard.removeObject(forKey: compressionKey)
        var checks: [[String: Any]] = []
        func check(_ passed: Bool, _ name: String) {
            checks.append(["name": name, "passed": passed])
            print("\(passed ? "PASS" : "FAIL") \(name)")
        }
        func elements(_ root: AnyObject) -> [AnyObject] {
            var visited = Set<ObjectIdentifier>()
            func visit(_ node: AnyObject, depth: Int) -> [AnyObject] {
                guard depth < 40, visited.insert(ObjectIdentifier(node)).inserted else { return [] }
                let children = node.accessibilityChildren?() ?? []
                return [node] + (children + ((node as? NSView)?.subviews ?? []))
                    .flatMap { visit($0 as AnyObject, depth: depth + 1) }
            }
            return visit(root, depth: 0)
        }
        func find(_ view: AnyObject, _ id: String) -> AnyObject? {
            elements(view).first { $0.accessibilityIdentifier?() == id }
        }
        func settle() async { try? await Task.sleep(nanoseconds: 220_000_000) }
        func key(_ window: NSWindow, _ text: String, _ code: UInt16) {
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) {
                NSApp.sendEvent(event)
            }
        }
        func capture(_ view: NSView, _ name: String) {
            view.layoutSubtreeIfNeeded()
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: output.deletingLastPathComponent().appendingPathComponent(name + ".png"))
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let store = SlotStoreObservable()
        store.createSpecialSlot(name: "交互验证组")
        await settle()
        let groups = store.specialSlots
        check(groups.count >= 2, "Minimal fixture has multiple export groups")
        for dark in [false, true] {
            if dark { UserDefaults.standard.set("invalid-previous-value", forKey: compressionKey) }
            else { UserDefaults.standard.removeObject(forKey: compressionKey) }
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            var exported: PackExportSelection?
            let host = NSHostingView(rootView: PackExportView(store: store, onCancel: {}, onExport: { exported = $0 }))
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            await settle()
            check(find(host, "pack-export")?.isAccessibilityEnabled?() == false,
                  "\(dark ? "Dark" : "Light") export opens empty with disabled submit")
            capture(host, dark ? "export-empty-dark" : "export-empty-light")
            if let first = groups.first {
                check(find(host, "pack-group-\(first.id)")?.accessibilityPerformPress?() == true, "Leaf group responds through native accessibility")
                await settle()
                check(find(host, "pack-export")?.accessibilityPerformPress?() == true, "Leaf selection can submit")
                check(exported?.totalGroupCount == 1 && exported?.pages.flatMap(\.groups).first?.id == first.id,
                      "Exporter receives exactly the chosen leaf, without implicit groups")
                check(exported?.compression == .maximum, "New or invalid preference exports at maximum compression")
                capture(host, dark ? "export-partial-dark" : "export-partial-light")
            }
            check(find(host, "pack-select-all")?.accessibilityPerformPress?() == true, "Select-all action responds")
            await settle()
            check(find(host, "pack-export")?.accessibilityPerformPress?() == true, "Selected export can submit its real selection")
            check(exported?.totalGroupCount == groups.count, "Partial select-all submits every exportable group")
            for level in PackCompressionLevel.allCases {
                let picker = find(host, "pack-compression")
                let segment = picker.flatMap { picker in
                    elements(picker).first {
                        ($0.accessibilityLabel?() == level.title || $0.accessibilityTitle?() == level.title)
                        && $0 !== picker
                    }
                }
                check(segment != nil && segment?.isAccessibilityEnabled?() != false,
                      "\(level.rawValue) compression segment is available")
                _ = segment?.accessibilityPerformPress?()
                await settle()
                exported = nil
                _ = find(host, "pack-export")?.accessibilityPerformPress?()
                check(exported?.compression == level, "\(level.rawValue) compression reaches exporter")
            }
            capture(host, dark ? "export-dark" : "export-light")
            check(find(host, "pack-select-all")?.accessibilityPerformPress?() == true, "Full selection toggles to empty")
            await settle()
            check(find(host, "pack-export")?.isAccessibilityEnabled?() == false, "Clearing selection restores disabled export")
            if let page = store.pages.first {
                check(find(host, "pack-page-\(page.id)")?.accessibilityPerformPress?() == true, "Page checkbox selects its groups")
                await settle()
                _ = find(host, "pack-export")?.accessibilityPerformPress?()
                check(exported?.totalGroupCount == groups.filter { $0.pageId == page.id }.count,
                      "Page cascade submits only its own groups")
            }
            if let picker = find(host, "pack-compression"),
               let fast = elements(picker).first(where: {
                   $0.accessibilityLabel?() == PackCompressionLevel.fast.title ||
                   $0.accessibilityTitle?() == PackCompressionLevel.fast.title
               }) {
                _ = fast.accessibilityPerformPress?()
                await settle()
            }
            let reopened = NSHostingView(rootView: PackExportView(store: store, onCancel: {}, onExport: { exported = $0 }))
            window.contentView = reopened
            await settle()
            check(find(reopened, "pack-export")?.isAccessibilityEnabled?() == false, "Reopened export does not remember previous selection")
            _ = find(reopened, "pack-select-all")?.accessibilityPerformPress?()
            await settle()
            _ = find(reopened, "pack-export")?.accessibilityPerformPress?()
            check(exported?.compression == .fast, "Reopened export remembers chosen compression independently of scope")
        }
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let previousPages = store.pages.map(\.id)
            let naming = NSHostingView(rootView: NamingHarness(store: store))
            window.contentView = naming
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            await settle()
            check(find(naming, "page-navigation-trigger")?.accessibilityPerformPress?() == true,
                  "\(dark ? "Dark" : "Light") page menu opens")
            await settle()
            let create = NSApp.windows.filter(\.isVisible)
                .compactMap { find($0, "page-navigation-create") }.first
            check(create?.accessibilityPerformPress?() == true, "New page responds through the actual popover")
            var sheet: NSWindow?
            for _ in 0..<10 {
                await settle()
                sheet = NSApp.windows.first {
                    $0.isVisible && $0.contentView.map { find($0, "app-naming-input") != nil } == true
                }
                if sheet != nil { break }
            }
            let input = sheet.flatMap { find($0, "app-naming-input") }
            check(input != nil && sheet != nil, "Naming sheet appears after native popover dismissal")
            if sheet == nil {
                print("NAMING windows: \(NSApp.windows.map { ["number": $0.windowNumber, "visible": $0.isVisible, "title": $0.title, "sheet": $0.isSheet] })")
            }
            if let sheet, input != nil {
                print("NAMING actual window=\(sheet.windowNumber) key=\(NSApp.keyWindow?.windowNumber ?? -1) responder=\(String(describing: sheet.firstResponder)) sheet=\(sheet.isSheet)")
                check(sheet.firstResponder is NSTextView, "Naming field receives automatic keyboard focus")
                check(find(sheet, "app-naming-confirm")?.isAccessibilityEnabled?() == false,
                      "Blank page name disables submit")
                if let content = sheet.contentView { capture(content, dark ? "naming-dark" : "naming-light") }
                key(sheet, "\r", 36)
                await settle()
                check(sheet.isVisible && store.pages.map(\.id) == previousPages,
                      "Blank Return neither creates a page nor closes the dialog")
                key(sheet, "\u{1b}", 53)
                await settle()
                check(!sheet.isVisible && store.pages.map(\.id) == previousPages,
                      "Escape cancels naming without writing a page")
            }
        }
        let canvas = CanvasStore(storage: CanvasStorage(rootOverride: root), projectStorage: CanvasProjectStorage(rootOverride: root))
        let owner = CinemapWorkspaceOwner()
        owner.sidebarCollapsed = false
        canvas.isLibraryExpanded = false
        canvas.projectHomePresented = true
        let activeID = canvas.activeProjectId
        let nodes = canvas.nodes
        let host = NSHostingView(rootView: CanvasWorkspaceView(store: store, canvas: canvas, agentVisible: .constant(false)))
        window.contentView = host
        await settle()
        canvas.projectNavigationRequest = .init(action: "assets", projectID: "", name: "")
        await settle()
        check(canvas.isLibraryExpanded && !owner.sidebarCollapsed, "Asset navigation opens library next to the project sidebar")
        check(canvas.projectHomePresented && canvas.activeProjectId == activeID && canvas.nodes == nodes,
              "Opening assets keeps the homepage and active document unchanged")
        check(find(host, "canvas-library-collapse")?.accessibilityPerformPress?() == true,
              "Actual asset close button responds")
        await settle()
        check(!canvas.isLibraryExpanded && !owner.sidebarCollapsed, "Closing assets leaves the project sidebar expanded")
        check(canvas.projectHomePresented, "Closing homepage assets returns to the project homepage")
        check(PluginCatalog.tipflow.appNames == ["Tipflow.app"], "Tipflow detection excludes the previous ScrollApp")
        check(PluginCatalog.tipflow.downloadURL?.hasSuffix("/Tipflow-v0.1-universal.dmg") == true,
              "Tipflow installation targets the verified DMG asset")
        check(TipflowResources.iconURL != nil, "Official Tipflow icon is available offline")
        window.orderOut(nil)
        NSApp.appearance = oldAppearance
        if let oldSidebar { UserDefaults.standard.set(oldSidebar, forKey: sidebarKey) }
        else { UserDefaults.standard.removeObject(forKey: sidebarKey) }
        if let oldCompression { UserDefaults.standard.set(oldCompression, forKey: compressionKey) }
        else { UserDefaults.standard.removeObject(forKey: compressionKey) }
        let failed = checks.filter { $0["passed"] as? Bool != true }.count
        let report: [String: Any] = ["checks": checks, "failed": failed, "count": checks.count, "isolated_root": root.path]
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output)
        exit(failed == 0 ? 0 : 1)
    }

    private struct NamingHarness: View {
        @ObservedObject var store: SlotStoreObservable
        @State private var request: AppNamingRequest?
        var body: some View {
            PageNavigationControl(store: store, onCreate: {
                request = AppNamingRequest(title: "新建页面", placeholder: "输入页面名称",
                    confirmTitle: "新建") { store.createPage(name: $0) }
            }, onRename: { _, _ in }, onDelete: { _, _ in })
                .frame(width: 500, height: 250)
                .sheet(item: $request) { value in
                    AppNamingSheet(request: value, onClose: { request = nil })
                }
        }
    }
}
#endif
