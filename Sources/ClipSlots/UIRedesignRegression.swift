#if DEBUG
import SwiftUI
import AppKit
import ClipSlotsKit
import WebKit

@MainActor
enum UIRedesignRegression {
    private static var started = false
    static func schedule(store: SlotStoreObservable, canvas: CanvasStore,
                         request: @escaping (WorkspaceMode) -> Void, ready: @escaping () -> Bool,
                         setAgent: @escaping (Bool) -> Void, agent: @escaping () -> Bool,
                         selection: @escaping () -> String?, results: @escaping () -> [SlotGlobalSearchResult]) {
        let env = ProcessInfo.processInfo.environment
        if let path = env["CLIPSLOTS_SELECTION_MEDIA_REGRESSION"], !SelectionMediaRegression.started {
            guard path.hasPrefix("/private/tmp/clipslots-agent-background-"),
                  env["CLIPSLOTS_DATA_DIR"] == path + "/data",
                  env["CLIPSLOTS_CONFIG_PATH"] == path + "/config.toml",
                  Bundle.main.bundleIdentifier == "com.clipslots.app.agent-onboarding-regression",
                  Bundle.main.object(forInfoDictionaryKey: "ClipSlotsIsolatedCandidate") as? Bool == true else { exit(2) }
            SelectionMediaRegression.started = true
            Task {
                try? await Task.sleep(for: .seconds(1))
                request(.canvas)
                for _ in 0..<200 {
                    if ready(), let view = SelectionMediaRegression.current {
                        await view.runSelectionMediaProbe(directory: URL(fileURLWithPath: path))
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(25))
                }
                exit(3)
            }
            return
        }
        guard !started, let path = env["CLIPSLOTS_UI_REDESIGN_REGRESSION"] else { return }
        let isolatedToolbar = (env["CLIPSLOTS_SPACE_TOOLBAR_ONLY"] == "1" || env["CLIPSLOTS_SLOT_HOVER_ONLY"] == "1")
            && path.hasPrefix("/private/tmp/clipflow-toolbar-")
        guard path.hasPrefix("/private/tmp/clipslots-agent-background-") || isolatedToolbar,
              env["CLIPSLOTS_DATA_DIR"] == path + "/data",
              env["CLIPSLOTS_CONFIG_PATH"] == path + "/config.toml",
              Bundle.main.bundleIdentifier == "com.clipslots.app.agent-onboarding-regression",
              Bundle.main.object(forInfoDictionaryKey: "ClipSlotsIsolatedCandidate") as? Bool == true else { exit(2) }
        started = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            await run(root: URL(fileURLWithPath: path), store: store, canvas: canvas, request: request,
                      ready: ready, setAgent: setAgent, agent: agent, selection: selection, results: results)
        }
    }

    private static func run(root: URL, store: SlotStoreObservable, canvas: CanvasStore,
                            request: (WorkspaceMode) -> Void, ready: () -> Bool,
                            setAgent: (Bool) -> Void, agent: () -> Bool,
                            selection: () -> String?, results: () -> [SlotGlobalSearchResult]) async {
        var passes = 0, failures: [String] = [], diagnostics: [[String: Any]] = []
        func check(_ condition: Bool, _ label: String) {
            if condition { passes += 1 } else { failures.append(label) }
            print("\(condition ? "PASS" : "FAIL") \(label)"); fflush(stdout)
        }
        func settle(_ seconds: Double = 0.22) async { try? await Task.sleep(for: .seconds(seconds)) }
        func wait(_ condition: () -> Bool) async {
            for _ in 0..<200 { if condition() { return }; await settle(0.025) }
        }
        NativeAccessibilityProbe.enable()
        guard let window = NSApp.windows.first(where: { $0.canBecomeMain }),
              let view = window.contentView else { exit(3) }
        func nodes(_ parent: NSView? = nil) -> [AnyObject] { NativeAccessibilityProbe.elements(parent ?? view) }
        func element(_ id: String, in parent: NSView? = nil) -> AnyObject? {
            nodes(parent).first { $0.accessibilityIdentifier?() == id }
        }
        @discardableResult func press(_ id: String, in parent: NSView? = nil) -> Bool {
            element(id, in: parent)?.accessibilityPerformPress?() ?? false
        }
        func capture(_ name: String, _ parent: NSView? = nil) {
            let host = parent ?? view
            host.layoutSubtreeIfNeeded()
            guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                check(false, "\(name) snapshot"); return
            }
            host.cacheDisplay(in: host.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent(name + ".png"))
        }
        func frame(_ id: String) -> CGRect { element(id)?.accessibilityFrame?() ?? .zero }
        func click(_ id: String) async {
            let rect = frame(id)
            guard !rect.isEmpty else { return }
            window.makeKeyAndOrderFront(nil)
            let point = window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
            for type: NSEvent.EventType in [.mouseMoved, .leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) { NSApp.postEvent(event, atStart: false) }
                await settle(0.1)
            }
        }
        func theme(_ dark: Bool) {
            UserDefaults.standard.set((dark ? ThemeMode.dark : .light).rawValue, forKey: AppearanceDefaults.key)
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        }
        AppSkinCenter.apply(.minimal)
        setAgent(false)
        window.setContentSize(CGSize(width: 1180, height: 740))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let group = store.currentSpecialSlotId
        for (index, text) in ["镜头 · 雨后小巷", "镜头 · 城市日落", "镜头 · 海边清晨"].enumerated() {
            check(store.specialStorage.set(index + 1, content: SlotContent(text: text + "\n保持自然光影与真实材质。"), in: group),
                  "isolated search fixture \(index)")
        }
        store.reloadAll()
        await settle(0.5)
        if ProcessInfo.processInfo.environment["CLIPSLOTS_SPACE_TOOLBAR_ONLY"] == "1" {
            await checkSpaceToolbar(window: window, view: view, store: store, canvas: canvas,
                                    request: request, ready: ready, results: results, root: root)
            return
        }
        if ProcessInfo.processInfo.environment["CLIPSLOTS_SLOT_HOVER_ONLY"] == "1" {
            let result = await SlotHoverRegression.run(window: window, view: view, store: store, agent: agent)
            try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                .write(to: root.appendingPathComponent("slot-hover-report.json"))
            exit((result["failures"] as? [String])?.isEmpty == true ? 0 : 1)
        }
        for dark in [false, true] {
            theme(dark); await settle()
            let label = dark ? "深色" : "浅色"
            capture("编辑界面-\(label)")
            try? nodes().map { "\($0.accessibilityIdentifier?() ?? "-") | \($0.accessibilityRole?()?.rawValue ?? "-") | \($0.accessibilityLabel?() ?? "-")" }
                .joined(separator: "\n").write(to: root.appendingPathComponent("editor-ax.txt"), atomically: true, encoding: .utf8)
            let ids = ["editor-automation", "editor-files"]
            let rects = ids.map(frame)
            check(rects.allSatisfy { abs($0.height - 32) < 1 }, "\(label) actions all 32pt")
            check(rects.allSatisfy { abs($0.midY - rects[0].midY) < 1 }, "\(label) actions share baseline")
            check(zip(rects, rects.dropFirst()).allSatisfy { $0.maxX <= $1.minX }, "\(label) actions never overlap")
            check(abs(frame("workspace-agent-orb").width - 44) < 1, "\(label) editor orb 44pt")
            check(press("workspace-agent-orb"), "\(label) editor orb responds")
            await settle()
            check(agent(), "\(label) orb opens sidebar")
            check(press("workspace-agent-orb"), "\(label) editor orb closes")
            await settle()
            check(!agent(), "\(label) sidebar closes")
            await click("workspace-agent-orb"); await settle()
            check(agent(), "\(label) pointer opens editor Agent")
            await click("workspace-agent-orb"); await settle()
            check(!agent(), "\(label) pointer closes editor Agent")
            store.setSettingsOverlay(true); await settle()
            for category in SettingsCategory.allCases {
                check(press("settings-category-\(category.rawValue)"), "\(label) settings \(category.rawValue) navigable")
                await settle(0.1)
                if [.appearance, .slot, .shortcut, .permission].contains(category) {
                    capture("设置-\(category.rawValue)-\(label)")
                }
            }
            _ = press("settings-category-slot"); await settle()
            let savedSlots = store.config.slots
            check(press("settings-slot-count-7"), "\(label) slot selector interactive")
            check(press("settings-cancel"), "\(label) settings cancel")
            await settle()
            check(store.config.slots == savedSlots && !store.transientUI.isSettingsOverlayPresented,
                  "\(label) cancel keeps slot config")
        }
        theme(false); await settle()
        _ = press("space-sidebar-search")
        await settle()
        func fields(_ parent: NSView) -> [NSTextField] {
            (parent as? NSTextField).map { [$0] } ?? parent.subviews.flatMap(fields)
        }
        if let input = fields(view).first(where: { $0.accessibilityIdentifier() == "slot-search-field" }),
           let delegate = input.delegate as? SearchInputField.Coordinator {
            // Put the pointer over the input before results mount. The previous
            // settings-button location can otherwise hover-select a result.
            await click("slot-search-field")
            window.makeFirstResponder(input)
            input.stringValue = "镜头"
            delegate.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: input))
            await wait { results().count == 3 }
            check(results().count == 3, "global search finds all isolated slots")
            await settle()
            capture("搜索界面-浅色")
            diagnostics.append(["phase": "before-search-keys", "selected": selection() ?? "",
                "resultIDs": results().map(\.id),
                "mouseX": window.mouseLocationOutsideOfEventStream.x,
                "mouseY": window.mouseLocationOutsideOfEventStream.y])
            let editor = input.currentEditor() as? NSTextView ?? NSTextView()
            check(delegate.control(input, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))),
                  "search down handled with text focus")
            await settle()
            check(selection() == results().first?.id, "down selects first result")
            _ = delegate.control(input, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:)))
            await settle()
            check(results().count > 1 && selection() == results()[1].id, "down advances selection")
            _ = delegate.control(input, textView: editor, doCommandBy: #selector(NSResponder.moveUp(_:)))
            await settle()
            check(selection() == results().first?.id, "up restores first result")
            theme(true); await settle(); capture("搜索界面-深色")
            let target = results().first
            _ = delegate.control(input, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
            await settle()
            check(target?.groupId == store.currentSpecialSlotId &&
                  target?.slot == store.flashHighlightSlot?.slot, "return reveals and highlights exact slot")
            input.stringValue = "清除测试"
            delegate.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: input))
            _ = delegate.control(input, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
            await settle()
            check(input.stringValue.isEmpty, "escape clears search")
        } else { check(false, "native search field mounted") }
        window.makeFirstResponder(nil)
        canvas.projectHomePresented = true
        request(.canvas); await wait(ready); await settle()
        check(frame("workspace-agent-orb").width == 44 && canvas.projectHomePresented,
              "first Canvas visit shows the orb on the project home")
        capture("Canvas-首页-Agent入口")
        check(press("workspace-agent-orb"), "first Canvas orb responds without external connection")
        await settle()
        check(agent() && element("agent-panel-resize") != nil && element("canvas-connect-agent") == nil,
              "Canvas home opens the built-in sidebar without the external connector")
        await click("workspace-agent-orb"); await settle()
        check(!agent(), "Canvas home pointer can close the built-in sidebar")
        canvas.projectHomePresented = false
        await settle()
        for dark in [false, true] {
            theme(dark); await settle()
            for width: CGFloat in [1180, 800] {
                setAgent(width == 800)
                window.setContentSize(CGSize(width: width, height: 740)); await settle()
                let label = "\(dark ? "深色" : "浅色")-\(Int(width))"
                check(element("canvas-agent-toggle") == nil, "\(label) old canvas Agent entry removed")
                check(element("canvas-save-status") == nil && element("canvas-help") == nil,
                      "\(label) removed canvas entries absent")
                let orb = frame("workspace-agent-orb")
                let tools = ["canvas-tool-select", "canvas-tool-hand", "canvas-tool-pickSlot", "canvas-tool-history"].map(frame)
                check(orb.width == 44 && tools.allSatisfy { $0.height == 32 && !$0.intersects(orb) },
                      "\(label) canvas tools avoid fixed orb")
                let map = frame("canvas-minimap")
                check(map.isEmpty || tools.allSatisfy { !$0.intersects(map) }, "\(label) minimap never covers toolbar")
                let previousAgent = agent()
                _ = press("workspace-agent-orb"); await settle()
                check(agent() != previousAgent, "\(label) accessible canvas Agent toggles")
                setAgent(previousAgent); await settle()
                await click("workspace-agent-orb"); await settle()
                check(agent() != previousAgent, "\(label) pointer toggles canvas Agent")
                setAgent(previousAgent); await settle()
                check(press("canvas-tool-hand"), "\(label) hand responds"); await settle(0.08)
                check(canvas.activeTool == .hand, "\(label) hand mode selected")
                check(press("canvas-tool-select"), "\(label) select responds"); await settle(0.08)
                check(canvas.activeTool == .select, "\(label) select mode restored")
                check(press("canvas-tool-history"), "\(label) history opens"); await settle(0.08)
                _ = press("canvas-tool-history")
                window.makeKeyAndOrderFront(nil)
                await settle()
                capture("画布-\(label)")
                diagnostics.append(["stage": label, "orb": NSStringFromRect(orb), "tools": tools.map(NSStringFromRect),
                                    "actualWindowWidth": view.bounds.width, "sidebarOpen": agent()])
            }
        }
        setAgent(false)
        // The permission panel uses a backend with no system calls.
        let permissions = PermissionCenterModel(backend: PermissionBackend(preflight: { _ in false },
            requestScreenCapture: {}, openSettings: { _ in true }, reset: { _ in }))
        var authorized: [AppPermission] = []
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: PermissionCenter.cardSize),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: PermissionCenterCard(model: permissions, onClose: {},
                                                                onAuthorize: { authorized.append($0) }))
        panel.contentView = host
        panel.orderFront(nil)
        for dark in [false, true] {
            theme(dark); await settle()
            check(element("permission-repair-accessibility", in: host) == nil, "permission inline repair removed")
            check(press("permission-authorize-accessibility", in: host), "permission authorize responds")
            check(press("permission-authorize-screenCapture", in: host), "screen authorization responds")
            check(element("permission-refresh", in: host) != nil, "permission refresh remains reachable")
            capture("权限面板-\(dark ? "深色" : "浅色")", host)
        }
        check(authorized.count == 4, "permission buttons keep original callbacks")
        panel.orderOut(nil)
        let compactWindow = NSPanel(contentRect: CGRect(x: 80, y: 100, width: 720, height: 580),
                                    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        compactWindow.isReleasedWhenClosed = false
        var savedConfig: AppConfig?
        let settingsHost = NSHostingView(rootView: SettingsView(config: store.config, onSave: { savedConfig = $0 },
                                                                onClose: {}))
        compactWindow.contentView = settingsHost
        compactWindow.makeKeyAndOrderFront(nil)
        await settle()
        _ = press("settings-category-slot", in: settingsHost); await settle()
        check(press("settings-slot-count-6", in: settingsHost), "compact settings selects slot count")
        check(press("settings-save", in: settingsHost), "compact settings save responds")
        check(savedConfig?.slots == 6, "settings save returns changed configuration")
        capture("设置-窄窗口", settingsHost)
        let searchState = SearchFixture()
        let searchHost = NSHostingView(rootView: SearchFixtureView(state: searchState))
        compactWindow.contentView = searchHost
        compactWindow.setContentSize(CGSize(width: 510, height: 360))
        await settle()
        searchState.selected = searchState.results[270].id
        await settle(0.4)
        check(element("global-search-result-\(searchState.results[270].id)", in: searchHost) != nil,
              "keyboard selection mounts and scrolls beyond first result page")
        capture("搜索-窄窗口-分页", searchHost)
        compactWindow.orderOut(nil)
        let report: [String: Any] = ["passed": failures.isEmpty, "passes": passes, "failures": failures,
                                     "diagnostics": diagnostics, "fixture_only": true]
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: root.appendingPathComponent("ui-regression.json"))
        exit(failures.isEmpty ? 0 : 1)
    }

    private static func checkSpaceToolbar(window: NSWindow, view: NSView, store: SlotStoreObservable, canvas: CanvasStore,
                                          request: (WorkspaceMode) -> Void, ready: () -> Bool,
                                          results: () -> [SlotGlobalSearchResult], root: URL) async {
        var checks: [Bool] = []
        func check(_ condition: Bool, _ message: String) {
            checks.append(condition)
            print("\(condition ? "PASS" : "FAIL") \(message)")
            fflush(stdout)
        }
        func settle() async { try? await Task.sleep(for: .milliseconds(230)) }
        func find(_ id: String, in candidate: NSView? = nil) -> AnyObject? {
            let views = candidate.map { [$0] } ?? NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
            for view in views {
                if let node = NativeAccessibilityProbe.elements(view).first(where: { $0.accessibilityIdentifier?() == id }) { return node }
            }
            return nil
        }
        func press(_ id: String) async -> Bool {
            let result = find(id)?.accessibilityPerformPress?() ?? false
            await settle()
            return result
        }
        func waitFor(attempts: Int = 60, _ condition: () -> Bool) async -> Bool {
            for _ in 0..<attempts {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(40))
            }
            return condition()
        }
        func contextMenu(_ id: String, containing title: String) async -> NSMenu? {
            guard let frame = find(id, in: view)?.accessibilityFrame?() else { return nil }
            let probe = GroupMenuProbe()
            let tracking = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                                  object: nil, queue: nil) { note in
                MainActor.assumeIsolated {
                    guard let menu = note.object as? NSMenu, menu.items.contains(where: { $0.title == title }) else { return }
                    probe.opened = menu
                    RunLoop.main.perform(inModes: [.eventTracking, .default]) { menu.cancelTrackingWithoutAnimation() }
                }
            }
            let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            for type: NSEvent.EventType in [.rightMouseDown, .rightMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            _ = await waitFor { probe.opened != nil }
            NotificationCenter.default.removeObserver(tracking)
            return probe.opened
        }
        func escape(_ target: NSWindow?) async {
            if let target,
               let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                   context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                NSApp.postEvent(event, atStart: true)
            }
            await settle()
        }
        func capture(_ name: String, _ host: NSView) {
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent("\(name).png"))
        }
        func theme(_ mode: ThemeMode) {
            UserDefaults.standard.set(mode.rawValue, forKey: AppearanceDefaults.key)
            NSApp.appearance = mode.nsAppearance
        }
        func dumpVisibleAccessibility(_ name: String) {
            let lines = NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(NativeAccessibilityProbe.elements)
                .compactMap { node -> String? in
                    guard let id = node.accessibilityIdentifier?(), !id.isEmpty else { return nil }
                    return "\(id) | \(node.accessibilityLabel?() ?? "-")"
                }
            try? lines.joined(separator: "\n").write(to: root.appendingPathComponent(name + ".txt"),
                                                      atomically: true, encoding: .utf8)
        }

        let mode = AutoModeState.shared
        mode.autoStoreEnabled = false; mode.autoPasteEnabled = false; mode.autoAdvanceEnabled = false
        theme(.light)
        window.setContentSize(CGSize(width: WindowLayoutMetrics.minWindowContentWidth, height: 640))
        window.makeKeyAndOrderFront(nil)
        await settle()
        let toolbar = ["editor-automation", "space-sidebar-search", "clipflow-account-open", "slot-connection-entry",
                       "editor-files", "slot-group-dot-usage"]
        let frames = toolbar.compactMap { id -> CGRect? in find(id, in: view)?.accessibilityFrame?() }
        check(frames.count == toolbar.count && frames.allSatisfy { !$0.isEmpty && window.frame.contains($0) },
              "Narrow Space toolbar keeps search, automation, settings, connection, file and slot count visible")
        if let automation = find("editor-automation", in: view),
           let autoFrame = automation.accessibilityFrame?(),
           let files = find("editor-files", in: view)?.accessibilityFrame?() {
            check(automation.accessibilityLabel?() == "自动" && abs(autoFrame.height - files.height) < 1
                  && abs(autoFrame.midY - files.midY) < 1
                  && (8...12).contains(files.minX - autoFrame.maxX),
                  "Automation and File remain aligned after Connection moves out of the stage")
        } else {
            check(false, "Auto and Connect both have native control frames")
        }
        check(find("editor-group-actions", in: view) == nil, "Slot count no longer has an overflow button")
        check(find("editor-auto-store", in: view) == nil && find("editor-auto-advance", in: view) == nil,
              "Automation switches are tucked away while the toolbar is closed")
        capture("space-toolbar-light", view)
        let team = find("workspace-team-switcher", in: view)?.accessibilityFrame?() ?? .zero
        let newPage = find("space-sidebar-new-page", in: view)?.accessibilityFrame?() ?? .zero
        let stage = find("space-workspace-stage", in: view)?.accessibilityFrame?() ?? .zero
        let contentFrame = window.convertToScreen(view.convert(view.bounds, to: nil))
        func frame(_ id: String) -> CGRect { find(id, in: view)?.accessibilityFrame?() ?? .zero }
        func aligned(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
            !lhs.isEmpty && !rhs.isEmpty && abs(lhs.minX - rhs.minX) < 1 && abs(lhs.minY - rhs.minY) < 1
                && abs(lhs.width - rhs.width) < 1 && abs(lhs.height - rhs.height) < 1
        }
        let navigation = frame("canvas-workspace-navigation")
        let collapse = frame("space-sidebar-collapse")
        let account = frame("clipflow-account-open")
        let spacePage = frame("space-sidebar-page-\(store.currentPageId)")
        let brand = frame("space-titlebar-app-icon")
        let mascot = frame("header-ip-mascot")
        let trashEntry = frame("space-sidebar-trash")
        let searchRow = frame("space-sidebar-search")
        let connectionRow = frame("slot-connection-entry")
        check(abs(contentFrame.maxY - navigation.maxY - CinemapDesktopChrome.navigationTopInset) < 1
              && !brand.isEmpty && brand.height < CinemapDesktopChrome.headerHeight
              && abs(brand.midY - navigation.midY) < 1
              && abs(navigation.midY - stage.maxY - CinemapDesktopChrome.headerHeight / 2) < 1,
              "Space brand and workspace tabs are centered in the same fixed-height top bar")
        check(abs(mascot.width - mascot.height) < 1 && abs(mascot.width - HeaderMascotView.canvasSide) < 1
              && mascot.midX > account.midX && mascot.maxX < stage.minX
              && mascot.midY > account.minY && mascot.midY < collapse.maxY,
              "The interactive mascot is square and positioned at the bottom right of the sidebar")
        check(!spacePage.isEmpty && abs(contentFrame.minX + WorkspaceSidebarStyle.leadingInset - spacePage.minX) < 1
              && abs(spacePage.height - WorkspaceSidebarStyle.rowHeight) < 1 && abs(spacePage.minX - searchRow.minX) < 1
              && abs(trashEntry.minY - spacePage.maxY - WorkspaceSidebarStyle.rowGap) < 1,
              "Space search, actions and page rows share the same alignment and spacing")
        check(!trashEntry.isEmpty && [newPage, searchRow, connectionRow, trashEntry].allSatisfy {
            !$0.isEmpty && abs($0.minX - spacePage.minX) < 1 && $0.maxX <= stage.minX
        } && newPage.midY > searchRow.midY && searchRow.midY > connectionRow.midY && connectionRow.midY > trashEntry.midY,
              "Fixed Space actions show New, Search, Connection and Trash in that order above the pages")
        check(find("slot-search-field", in: view) == nil && team.minY >= newPage.maxY - 1,
              "The Space search field is initially closed like Canvas Search")
        check(!stage.isEmpty && abs(contentFrame.maxY - stage.maxY - CinemapDesktopChrome.headerHeight) < 1
              && abs(contentFrame.maxX - stage.maxX - WorkspaceStageMetrics.gutter) < 1
              && abs(stage.minY - contentFrame.minY - WorkspaceStageMetrics.gutter) < 1,
              "Space uses the same window insets as the framed Canvas and Cinemap stage")
        func searchField(in host: NSView) -> NSTextField? {
            if let field = host as? NSTextField, field.accessibilityIdentifier() == "slot-search-field" { return field }
            return host.subviews.lazy.compactMap { searchField(in: $0) }.first
        }
        let collapsed = await press("space-sidebar-collapse")
        let searchHidden = find("slot-search-field", in: view) == nil
        let expandedFromSearch = await press("space-sidebar-search")
        let input = searchField(in: view)
        check(collapsed && searchHidden && expandedFromSearch && input?.currentEditor() != nil,
              "Search in the collapsed sidebar expands it and focuses its only field")
        let searchWell = frame("slot-search-well")
        check(find("slot-search-filter", in: view) != nil && !searchWell.isEmpty && searchWell.maxY <= searchRow.minY
              && input?.font?.pointSize == WorkspaceSidebarStyle.rowTitleSize,
              "Expanding Search reveals the same size search field and original filters just below its row")
        if let input, let delegate = input.delegate as? SearchInputField.Coordinator {
            input.stringValue = "城市日落"
            delegate.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: input))
            for _ in 0..<50 {
                if results().count == 1 { break }
                try? await Task.sleep(for: .milliseconds(45))
            }
            check(results().count == 1 && results().first?.slot == 2, "Text in the sidebar finds the matching slot globally")
            let scopeOpened = await press("slot-search-scope")
            let groupSelected = await press("slot-search-scope-currentGroup")
            check(scopeOpened && groupSelected && find("slot-search-group-summary", in: view) != nil,
                  "The compact scope control shows current-group results in the main stage")
            _ = await press("slot-search-scope")
            let globalSelected = await press("slot-search-scope-global")
            for _ in 0..<50 {
                if results().count == 1 { break }
                try? await Task.sleep(for: .milliseconds(45))
            }
            check(globalSelected && results().count == 1 && find("slot-search-group-summary", in: view) == nil,
                  "Returning to global scope preserves the existing search text")
            input.stringValue = ""
            delegate.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: input))
            window.makeFirstResponder(nil)
            await settle()
        } else {
            check(false, "The sidebar provides one native search input")
        }
        _ = await press("space-sidebar-search")
        check(await press("editor-automation"), "Automation opens through its native toolbar button")
        dumpVisibleAccessibility("space-automation-accessibility")
        check(find("editor-auto-store") != nil && find("editor-auto-paste") != nil && find("editor-auto-advance") != nil,
              "One panel exposes all three switches")
        check(find("editor-store-reset") == nil && find("editor-paste-back") == nil,
              "Inactive modes hide their cursor actions")
        // AppKit's native switch can handle AXPress while returning false.
        // Verify the resulting model and linkage rather than the return flag.
        _ = await press("editor-auto-store")
        check(mode.autoStoreEnabled && mode.autoAdvanceEnabled,
              "Switching on auto save preserves auto-advance linkage")
        _ = await press("editor-auto-paste")
        check(mode.autoPasteEnabled,
              "Switching on auto paste activates its independent mode")
        _ = await press("editor-auto-advance")
        check(!mode.autoAdvanceEnabled && mode.autoStoreEnabled && mode.autoPasteEnabled,
              "Group scope can change without changing the two modes")
        check(await press("editor-store-reset") && find("editor-store-back") != nil,
              "Save cursor reset and back remain available")
        check(await press("editor-paste-reset") && find("editor-paste-back") != nil,
              "Paste cursor reset and back remain available")
        if let popup = NSApp.windows.first(where: { $0.isVisible && $0 !== window && $0.contentView.map { find("editor-auto-store", in: $0) != nil } == true }),
           let host = popup.contentView {
            capture("space-automation-light", host)
            theme(.dark)
            await settle()
            check(find("editor-auto-store", in: host) != nil, "Changing appearance keeps the same panel and state")
            capture("space-automation-dark", host)
            await escape(popup)
        } else {
            check(false, "Native automation panel is available for appearance capture")
            await escape(NSApp.keyWindow)
        }
        check(find("editor-auto-store") == nil, "Escape dismisses the automation panel")
        store.transientUI.toastMessage = nil
        await settle()
        capture("space-toolbar-dark", view)
        check(await press("editor-files") && find("editor-action-打包") != nil && find("editor-action-导入") != nil,
              "File menu preserves export and import entries")
        await escape(NSApp.keyWindow)
        store.suppressWatcher(8)
        if let trashedPage = try? store.specialStorage.createPage(name: "恢复验收页").page,
           let doomed = try? store.specialStorage.createPage(name: "批量删除验收页").page,
           let other = try? store.specialStorage.createPage(name: "另一条删除验收页").page {
            let pageRow = "space-sidebar-page-\(trashedPage.id)"
            store.reloadAll()
            await settle()
            let menu = await contextMenu(pageRow, containing: "删除页面")
            let move = menu?.items.firstIndex(where: { $0.title == "删除页面" })
            check(move != nil && menu?.items.contains(where: { $0.title == "重命名" }) == true,
                  "Right-clicking a Space page offers rename and move to Trash")
            if let move { menu?.performActionForItem(at: move) }
            let sheet = window.attachedSheet
            check(sheet != nil && store.specialStorage.spaceTrashEntries().isEmpty,
                  "Page deletion waits for confirmation")
            if let sheet, let button = sheet.contentView.flatMap({ host in
                NativeAccessibilityProbe.elements(host).compactMap { $0 as? NSButton }
                    .first(where: { $0.title == "删除" })
            }) {
                button.performClick(nil)
                let archived = await waitFor { store.specialStorage.spaceTrashEntries().contains { $0.pageID == trashedPage.id } }
                check(archived, "The sidebar menu moves only the chosen page to Trash")
            }
            try? store.specialStorage.deletePage(id: doomed.id)
            try? store.specialStorage.deletePage(id: other.id)
            store.reloadAll()
            await settle()
            let opened = await press("space-sidebar-trash")
            let archive = store.specialStorage.spaceTrashEntries().first { $0.pageID == trashedPage.id }
            let row = archive.map { "space-trash-row-\($0.id)" } ?? ""
            let available = await waitFor { find(row, in: view) != nil }
            let trash = frame("space-trash-content")
            check(opened && available && !trash.isEmpty && trash.maxX <= stage.minX + 1
                  && find("space-sidebar-page-list", in: view) == nil
                  && find("editor-files", in: view) != nil,
                  "Trash replaces only the sidebar page list and leaves the current Space stage open")
            check(await press(row), "A single Trash row can be selected independently")
            store.transientUI.toastMessage = nil
            await settle()
            capture("space-trash-mixed", view)
            _ = await press("space-trash-restore")
            let restored = await waitFor { store.pages.contains { $0.id == trashedPage.id } && find(row, in: view) == nil }
            check(restored && store.specialStorage.spaceTrashEntries().count == 2,
                  "Restore returns only the individually selected page")
            let allAction = await press("space-trash-select-all")
            let clearAction = await press("space-trash-select-all")
            _ = await press("space-trash-purge")
            check(allAction && clearAction && window.attachedSheet == nil && store.specialStorage.spaceTrashEntries().count == 2,
                  "Pressing Select All again clears selection and disables purge")
            _ = await press("space-trash-select-all")
            store.transientUI.toastMessage = nil
            await settle()
            capture("space-trash-dark", view)
            theme(.light)
            await settle()
            capture("space-trash-light", view)
            theme(.dark)
            await settle()
            _ = await press("space-trash-purge")
            let cancel = await waitFor { find("space-trash-purge-cancel") != nil }
            check(cancel && store.specialStorage.spaceTrashEntries().count == 2,
                  "Permanent deletion requires explicit confirmation")
            _ = await press("space-trash-purge-cancel")
            check(store.specialStorage.spaceTrashEntries().count == 2, "Cancel preserves both selected archives")
            _ = await press("space-trash-purge")
            _ = await press("space-trash-purge-confirm")
            let purged = await waitFor { find("space-trash-empty", in: view) != nil }
            check(purged && store.specialStorage.spaceTrashEntries().isEmpty
                  && store.specialStorage.loadIndex().pages.contains { $0.id == trashedPage.id },
                  "Select All and confirmed purge remove both remaining archives and keep the restored page")
            _ = await press("space-trash-close")
            check(find("space-workspace-stage", in: view) != nil && find(pageRow, in: view) != nil,
                  "Closing Trash restores the page list including the restored page")
        } else {
            check(false, "The Space Trash fixture can be created")
        }
        store.suppressWatcher(8)
        for i in 1...22 { _ = try? store.specialStorage.createPage(name: "滚动测试 \(i)") }
        store.reloadAll()
        func pageScroller(_ host: NSView) -> ScrollTrackAutoFade.Anchor? {
            if let anchor = host as? ScrollTrackAutoFade.Anchor, anchor.onClippingChange != nil { return anchor }
            return host.subviews.lazy.compactMap(pageScroller).first
        }
        let initialHidden = await waitFor {
            guard let anchor = pageScroller(view), let scroll = anchor.enclosingScrollView,
                  let track = scroll.verticalScroller else { return false }
            return track.alphaValue < 0.05 && anchor.clippedEdges == .init(top: false, bottom: true)
        }
        if let anchor = pageScroller(view), let scroll = anchor.enclosingScrollView,
           let track = scroll.verticalScroller {
            check(scroll.scrollerStyle == .overlay && track.scrollerStyle == .overlay
                  && track is ScrollTrackAutoFade.ThumbOnlyScroller && initialHidden,
                  "Overflowing Space pages use an initially hidden overlay and only fade the clipped lower edge")
            let clip = scroll.contentView
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + 110))
            scroll.reflectScrolledClipView(clip)
            await settle()
            check(track.alphaValue > 0.25 && anchor.clippedEdges == .init(top: true, bottom: true),
                  "Scrolling Space pages shows the overlay thumb and softens both clipped edges")
            capture("space-sidebar-scroll", view)
            let hidden = await waitFor { track.alphaValue < 0.05 }
            check(hidden, "The Space sidebar scroll thumb fades to hidden after the list stops")
            check(aligned(trashEntry, frame("space-sidebar-trash")), "The fixed Trash entry does not move with an overflowing list")
            capture("space-sidebar-idle", view)
            clip.scroll(to: .zero)
            scroll.reflectScrolledClipView(clip)
        } else {
            check(false, "The overflowing page list has a native overlay scroller")
        }
        let groupMenu = GroupMenuProbe()
        let tracking = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                              object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu,
                      menu.items.contains(where: { $0.title == "清空当前组…" }) else { return }
                groupMenu.opened = menu
                RunLoop.main.perform(inModes: [.eventTracking, .default]) { menu.cancelTrackingWithoutAnimation() }
            }
        }
        if let group = find("group-tab-\(store.currentSpecialSlotId)", in: view)?.accessibilityFrame?() {
            let point = window.convertPoint(fromScreen: NSPoint(x: group.midX, y: group.midY))
            for type: NSEvent.EventType in [.rightMouseDown, .rightMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }
        await settle()
        NotificationCenter.default.removeObserver(tracking)
        let menu = groupMenu.opened
        let clearIndex = menu?.items.firstIndex { $0.title == "清空当前组…" }
        check(clearIndex != nil && menu?.items.contains(where: { $0.title == "重命名" }) == true,
              "Right-click on the active group exposes Clear and Rename")
        if let clearIndex { menu?.performActionForItem(at: clearIndex) }
        await settle()
        if let sheet = window.attachedSheet {
            let before = store.slots.values.filter { !$0.isEmpty }.count
            check(before > 0, "Group clear still waits for confirmation")
            if let button = sheet.contentView.flatMap({ NativeAccessibilityProbe.elements($0).compactMap { $0 as? NSButton }
                .first(where: { $0.title == "取消" }) }) {
                button.performClick(nil)
            } else {
                await escape(sheet)
            }
            await settle()
            check(window.attachedSheet == nil && store.slots.values.filter { !$0.isEmpty }.count == before,
                  "Cancelling group clear preserves the existing slots")
        } else {
            check(false, "Group context menu Clear opens the original confirmation sheet")
        }
        theme(.light)
        await settle()
        let accountOpened = await press("clipflow-account-open")
        check(accountOpened && find("workspace-account-appearance") != nil,
              "Sidebar account menu contains the shared appearance control")
        let appearanceOpened = await press("workspace-account-appearance")
        let darkSelected = await press("workspace-appearance-dark")
        check(appearanceOpened && darkSelected,
              "Account appearance menu switches to dark")
        check(UserDefaults.standard.string(forKey: AppearanceDefaults.key) == ThemeMode.dark.rawValue,
              "Account appearance selection updates the actual app theme")
        await escape(NSApp.keyWindow ?? window)
        if find("workspace-account-appearance") == nil {
            _ = await press("clipflow-account-open")
            if find("workspace-account-appearance") == nil { _ = await press("clipflow-account-open") }
        }
        if let popup = NSApp.windows.first(where: { $0.isVisible && $0 !== window &&
            $0.contentView.map { find("workspace-account-management", in: $0) != nil } == true })?.contentView {
            capture("space-account-dark", popup)
        }
        let opened = await press("workspace-account-management")
        try? await Task.sleep(for: .milliseconds(500))
        capture("settings-account-dark", view)
        dumpVisibleAccessibility("space-settings-accessibility")
        check(opened && find("settings-check-for-updates") != nil && find("settings-open-plugins") != nil,
              "Update and plugins remain reachable from settings")
        check(await press("settings-category-shortcut") && find("settings-slot-key-mapping") != nil,
              "Settings retains the custom slot mapping entry")
        ModelConfigurationBridge.openCenter()
        await settle()
        check(find("model-hub-batch") != nil && find("forge-add-api") != nil,
              "Manage model actions open the configuration inside global settings")
        store.setSettingsOverlay(false)
        await settle()
        await checkGroupStrip(window: window, host: view, store: store, check: check,
                              find: { find($0, in: view) }, press: press, capture: { capture($0, view) })
        let directory = WorkspaceTeamDirectory.shared
        let originalPages = Set(store.pages.map(\.id))
        if let team = try? directory.create("团队验收") {
            for _ in 0..<50 {
                if !originalPages.contains(store.currentPageId) && directory.contains(store.currentPageId, in: .space) { break }
                try? await Task.sleep(for: .milliseconds(30))
            }
            check(!originalPages.contains(store.currentPageId) && directory.contains(store.currentPageId, in: .space),
                  "Creating a team activates a local Space page without moving personal pages")
            let project = canvas.createProject(name: "团队画布验收")
            check(canvas.projects(in: team.id).map(\.id) == [project.id] &&
                  !canvas.projects(in: WorkspaceTeamDirectory.personalID).contains(where: { $0.id == project.id }),
                  "Canvas places a new project in the current team only")
            let opened = await press("workspace-team-switcher")
            if let popup = NSApp.windows.first(where: { $0.isVisible && $0 !== window &&
                $0.contentView.map { find("workspace-team-create", in: $0) != nil } == true })?.contentView {
                capture("space-team-dark", popup)
            }
            let personal = await press("workspace-team-\(WorkspaceTeamDirectory.personalID)")
            check(opened && personal && directory.activeID == WorkspaceTeamDirectory.personalID &&
                  WorkspaceTeamDirectory(root: ClipSlotsPaths.dataRoot).teams.contains(team),
                  "The top switcher returns to personal space and persists team membership")
        } else {
            check(false, "Team creation succeeds in the isolated data directory")
        }
        func captureSidebar(_ mode: WorkspaceMode, web: WKWebView? = nil) async {
            let crop = NSRect(x: view.bounds.minX, y: view.bounds.minY,
                              width: min(view.bounds.width, WorkspaceSidebarStyle.defaultWidth + 8),
                              height: view.bounds.height)
            view.layoutSubtreeIfNeeded()
            guard let native = view.bitmapImageRepForCachingDisplay(in: crop) else { return }
            view.cacheDisplay(in: crop, to: native)
            let scale = window.backingScaleFactor
            let size = CGSize(width: crop.width * scale, height: crop.height * scale)
            let snapshot: NSImage?
            if let web { snapshot = try? await web.takeSnapshot(configuration: nil) } else { snapshot = nil }
            let webRect = web?.convert(web?.bounds ?? .zero, to: view).offsetBy(dx: -crop.minX, dy: -crop.minY)
            let image = NSImage(size: size, flipped: false) { _ in
                native.draw(in: NSRect(origin: .zero, size: size))
                if let snapshot, let rect = webRect {
                    snapshot.draw(in: NSRect(x: rect.minX * scale, y: rect.minY * scale,
                                             width: rect.width * scale, height: rect.height * scale))
                }
                return true
            }
            guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return }
            try? bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent("侧栏-\(mode.title).png"))
        }
        await captureSidebar(.edit)
        for mode in [WorkspaceMode.canvas, .cinemap] {
            request(mode)
            for _ in 0..<160 {
                if ready(), find("workspace-project-sidebar", in: view) != nil { break }
                try? await Task.sleep(for: .milliseconds(40))
            }
            await settle()
            check(find("workspace-team-switcher", in: view) != nil && find("clipflow-account-open", in: view) != nil,
                  "\(mode.title) exposes the same team and account controls")
            check(aligned(team, frame("workspace-team-switcher")) && aligned(account, frame("clipflow-account-open"))
                  && aligned(collapse, frame("workspace-project-sidebar-collapse"))
                  && aligned(navigation, frame("canvas-workspace-navigation")),
                  "\(mode.title) aligns the header, team selector, collapse row and account with Space")
            if let owner = WorkspaceProjectSidebarProbeBridge.current, let web = owner.regressionSidebarWebView,
               let metrics = try? await web.evaluateJavaScript("""
                  (() => {
                    const [first, second] = document.querySelectorAll('#actions .ia-nav');
                    if (!first || !second) return null;
                    const a = first.getBoundingClientRect(), b = second.getBoundingClientRect(), css = getComputedStyle(first);
                    const project = document.querySelector('#projects .ia-tree-title');
                    const title = project?.querySelector('.ia-external-project-name');
                    const titleStyle = title ? getComputedStyle(title) : null;
                    return {x:a.x,y:a.y,height:a.height,gap:b.top-a.bottom,font:parseFloat(css.fontSize),weight:css.fontWeight,
                            projectFont:titleStyle ? parseFloat(titleStyle.fontSize) : null,
                            projectHeight:project?.getBoundingClientRect().height ?? null};
                  })()
                  """) as? [String: Any] {
                let rect = window.convertToScreen(web.convert(web.bounds, to: nil))
                let left = rect.minX + (metrics["x"] as? CGFloat ?? -100)
                let top = rect.maxY - (metrics["y"] as? CGFloat ?? -100)
                check(abs(left - newPage.minX) < 1 && abs(top - newPage.maxY) < 1
                      && (metrics["height"] as? CGFloat) == WorkspaceSidebarStyle.rowHeight
                      && (metrics["gap"] as? CGFloat) == WorkspaceSidebarStyle.rowGap
                      && (metrics["font"] as? CGFloat) == WorkspaceSidebarStyle.rowTitleSize
                      && metrics["weight"] as? String == "400",
                      "\(mode.title) WebKit rows match the native sidebar's real font, row height, spacing, and starting edge")
                await captureSidebar(mode, web: web)
                if mode == .canvas {
                    check((metrics["projectFont"] as? CGFloat) == WorkspaceSidebarStyle.rowTitleSize
                          && (metrics["projectHeight"] as? CGFloat) == WorkspaceSidebarStyle.rowHeight,
                          "Canvas project names retain the same size and row height as Space pages")
                    let fold = await press("workspace-project-sidebar-collapse")
                    check(fold && owner.sidebarCollapsed
                          && abs(frame("workspace-project-sidebar").width - WorkspaceSidebarStyle.collapsedWidth) < 1,
                          "Shared native footer still collapses the project sidebar to its original width")
                    let unfold = await press("workspace-project-sidebar-collapse")
                    check(unfold && !owner.sidebarCollapsed && aligned(collapse, frame("workspace-project-sidebar-collapse")),
                          "Separate workspace state restores the original width and footer position")
                }
            } else {
                check(false, "\(mode.title) sidebar provides real WebKit layout metrics")
            }
        }
        if let owner = WorkspaceProjectSidebarProbeBridge.current,
           let web = owner.regressionSidebarWebView {
            func clickSidebar(_ selector: String) async {
                _ = try? await web.callAsyncJavaScript(
                    "document.querySelector(selector)?.click()", arguments: ["selector": selector], contentWorld: .page)
                await settle()
            }
            func isAllCurrent() async -> Bool {
                for _ in 0..<45 {
                    if (try? await web.evaluateJavaScript(
                        "document.querySelector('#all-projects').getAttribute('aria-current') === 'page'")) as? Bool == true { return true }
                    try? await Task.sleep(for: .milliseconds(40))
                }
                return false
            }
            let worlds = (try? await web.callAsyncJavaScript("""
                const worlds = [];
                for (const name of ['侧栏验收场景','分镜工作室','外景项目']) {
                  const response = await fetch('/api/scenes', {method:'POST',
                    headers:{'Content-Type':'application/json'}, body:JSON.stringify({action:'create',starter:'blank',name})});
                  if (!response.ok) throw new Error('Scene fixture could not be created');
                  worlds.push((await response.json()).data.id);
                }
                return worlds;
                """, arguments: [:], contentWorld: .page)) as? [String] ?? []
            await clickSidebar("#all-projects")
            let cinemapGrid = await waitFor { find("workspace-project-directory-cinemap", in: view) != nil }
            let cinemapCurrent = await isAllCurrent()
            check(cinemapGrid && cinemapCurrent, "Cinemap All opens a separate directory and marks the grid icon current")
            let worldTile = "workspace-project-tile-\(worlds.first ?? "")"
            let worldVisible = await waitFor { find(worldTile, in: view) != nil }
            check(worlds.count == 3 && worldVisible, "Cinemap directory lists actual projects from the local scene API")
            capture("全部项目-Cinemap", view)
            let openedWorld = await press(worldTile)
            let sceneOpened = await waitFor(attempts: 110) {
                let nav = owner.regressionHostEvidence["projectNavigation"] as? [String: Any]
                return !owner.allProjectsPresented && nav?["id"] as? String == worlds.first
            }
            check(openedWorld && sceneOpened, "A Cinemap directory card opens its actual world")
            await clickSidebar("[data-testid=sidebar-nav-home]")
            check(find("workspace-project-directory-cinemap", in: view) == nil,
                  "Cinemap New returns to its original home independently of All Projects")

            request(.canvas)
            let canvasReady = await waitFor(attempts: 160) {
                ready() && find("canvas-project-home", in: view) != nil && !owner.sidebarCollapsed
            }
            if canvasReady {
                for name in ["日落分镜", "镜头工作室", "航拍参考"] { _ = canvas.createProject(name: name) }
                await clickSidebar("#all-projects")
                let canvasGrid = await waitFor { find("workspace-project-directory-canvas", in: view) != nil }
                let canvasCurrent = await isAllCurrent()
                let id = canvas.projects(in: WorkspaceTeamDirectory.personalID).first?.id ?? ""
                let tile = "workspace-project-tile-\(id)"
                let tileVisible = await waitFor { find(tile, in: view) != nil }
                check(canvasGrid && canvasCurrent && tileVisible,
                      "Canvas All opens the scoped grid with an actual project tile")
                capture("全部项目-Canvas", view)
                theme(.light)
                await settle()
                capture("全部项目-Canvas-浅色", view)
                theme(.dark)
                await settle()
                let clicked = await press(tile)
                let projectOpened = await waitFor { !canvas.projectHomePresented && canvas.activeProjectId == id }
                check(clicked && projectOpened, "Opening a project tile uses the existing Canvas editor route")
                await clickSidebar("[data-testid=sidebar-nav-home]")
                await clickSidebar("[data-kind=templates]")
                let templates = await waitFor { find("canvas-assets-tab-templates", in: view) != nil }
                let workflowsExpanded = (try? await web.evaluateJavaScript(
                    "document.querySelector('[data-kind=templates]').getAttribute('aria-expanded') === 'true'")) as? Bool == true
                check(templates && workflowsExpanded && canvas.isLibraryExpanded && find("library-directory", in: view) == nil,
                      "Workflow shortcut opens the Workflow section directly")
                _ = await press("canvas-library-collapse")
                await clickSidebar("[data-kind=assets]")
                let library = await waitFor { find("library-directory", in: view) != nil }
                check(library && canvas.isLibraryExpanded, "Asset Library opens Material Library after Workflows was the last tab")

                request(.cinemap)
                let cinematic = await waitFor(attempts: 160) { ready() && find("cinemap-asset-category-all", in: view) != nil }
                check(cinematic && canvas.isLibraryExpanded, "An open asset panel follows the switch from Canvas to Cinemap")
                request(.canvas)
                let back = await waitFor(attempts: 160) { ready() && find("library-directory", in: view) != nil }
                check(back && canvas.isLibraryExpanded, "An open asset panel follows the switch back to Canvas")
                canvas.isLibraryExpanded = false
            } else {
                check(false, "Canvas home is ready for project-directory and asset tests")
            }
        } else {
            check(false, "The shared sidebar supports real navigation testing")
        }
        try? JSONSerialization.data(withJSONObject: ["passed": checks.filter { $0 }.count,
                                                      "failed": checks.filter { !$0 }.count])
            .write(to: root.appendingPathComponent("space-toolbar-report.json"))
        exit(checks.contains(false) ? 1 : 0)
    }

    private static func checkGroupStrip(window: NSWindow, host: NSView, store: SlotStoreObservable,
                                        check: (Bool, String) -> Void, find: (String) -> AnyObject?,
                                        press: (String) async -> Bool, capture: (String) -> Void) async {
        func wait(_ condition: () -> Bool) async {
            for _ in 0..<55 {
                if condition() { return }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        func anchor(_ view: NSView) -> GroupStripScrollProbe.Anchor? {
            if let here = view as? GroupStripScrollProbe.Anchor { return here }
            return view.subviews.lazy.compactMap { anchor($0) }.first
        }
        func frame(_ id: String) -> CGRect { find(id)?.accessibilityFrame?() ?? .zero }
        let first = store.currentSpecialSlotId
        let page = store.currentPageId
        let fullName = "单图｜原版高分辨率｜保留材质与自然光影的测试分组"
        var fixtures: [SpecialSlot] = []
        // These writes are generated in-process and reloaded explicitly, just as
        // the app does after a bulk create. Do not race their delayed watcher event.
        store.suppressWatcher(4)
        for index in 1...8 {
            if let item = try? store.specialStorage.createSpecialSlot(
                name: index == 1 ? fullName : "测试 \(index)｜电影分镜素材与角色参考合集 \(index)", pageId: page) {
                fixtures.append(item)
            }
        }
        store.reloadAll()
        let stripID = "space-group-strip"
        let addID = "space-group-add"
        await wait { anchor(host)?.hiddenEdges.trailing == true && !frame(stripID).isEmpty }
        guard let probe = anchor(host), let native = probe.enclosingScrollView,
              let second = fixtures.first, let last = fixtures.last, fixtures.count == 8 else {
            check(false, "Overflow fixture mounts eight long groups and a native scroll viewport")
            return
        }
        let strip = frame(stripID)
        let add = frame(addID)
        let total = frame("slot-group-dot-usage")
        check(!probe.hiddenEdges.leading && probe.hiddenEdges.trailing, "Only the hidden trailing side fades on the first group")
        check(!strip.isEmpty && !add.isEmpty && strip.maxX <= add.minX && add.maxX < total.minX,
              "Add stays pinned after the scrolling tabs and clear of the counter")
        check(find("group-tab-\(second.id)")?.accessibilityLabel?() == fullName
              && frame("group-tab-\(second.id)").width > frame("group-tab-\(first)").width * 2
              && frame("group-tab-\(second.id)").width < strip.width,
              "Long tabs use their available width while exposing the whole name")
        check(frame("header-ip-mascot").width >= 68, "The sidebar mascot stays mounted while the slot row overflows")
        capture("Space-槽位组-深色")
        let pt = window.convertPoint(fromScreen: NSPoint(x: strip.midX, y: strip.midY))
        let initialOffset = native.contentView.bounds.minX
        let initialSlots = store.slotsContentSignature
        let activeHotkey = store.activeHotkeySpecialSlotId
        func selectionUnchanged() -> Bool {
            store.currentSpecialSlotId == first && store.activeHotkeySpecialSlotId == activeHotkey
                && store.transientUI.navigationGate.requestedGroupID == nil && store.slotsContentSignature == initialSlots
        }
        func wheel(_ delta: Int32, horizontal: Bool = false, precise: Bool = false, at point: NSPoint) -> Bool {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                                   wheelCount: 2, wheel1: horizontal ? 0 : delta,
                                   wheel2: horizontal ? delta : 0, wheel3: 0) else { return false }
            let target = window.convertPoint(toScreen: point)
            cg.location = CGPoint(x: target.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - target.y)
            if precise { cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1) }
            guard let event = NSEvent(cgEvent: cg) else { return false }
            let handled = probe.route(event, at: point)
            if !handled && horizontal { native.scrollWheel(with: event) }
            return handled
        }
        check(!wheel(-1, at: NSPoint(x: pt.x, y: pt.y - 65)) && native.contentView.bounds.minX == initialOffset,
              "Wheel outside the tab row does not move the tab strip")
        let forward = wheel(-1, at: pt)
        let firstOffset = native.contentView.bounds.minX
        _ = wheel(-1, at: pt)
        let forwardOffset = native.contentView.bounds.minX
        check(forward && initialOffset < firstOffset && firstOffset < forwardOffset && selectionUnchanged(),
              "Each wheel tick scrolls the tabs without modifying the active group, slots, or shortcut target")
        let backward = wheel(2, at: pt)
        check(backward && abs(native.contentView.bounds.minX - initialOffset) < 1 && selectionUnchanged(),
              "Reversing the wheel returns to the beginning without selecting a tab")
        let verticalTrackpad = wheel(-160, precise: true, at: pt)
        let verticalOffset = native.contentView.bounds.minX
        check(verticalTrackpad && verticalOffset > initialOffset && selectionUnchanged(),
              "Vertical trackpad motion moves the strip without changing the selected group")
        // The adapter must hand horizontal gestures to AppKit. A synthetic
        // phase-less event need not start an AppKit trackpad session in an
        // isolated window; don't use that native animation as the assertion.
        let horizontalCaptured = wheel(-380, horizontal: true, precise: true, at: pt)
        check(!horizontalCaptured && selectionUnchanged(),
              "Horizontal trackpad gestures remain native and never change the active group")
        _ = wheel(-100, at: pt)
        await wait { probe.hiddenEdges.leading && !probe.hiddenEdges.trailing }
        check(probe.hiddenEdges.leading && !probe.hiddenEdges.trailing && selectionUnchanged()
              && abs(frame(addID).minX - add.minX) < 1,
              "Browsing to the end leaves the selection untouched and the Add button fixed")
        let tapped = await press("group-tab-\(last.id)")
        await wait { store.currentSpecialSlotId == last.id && !store.transientUI.navigationGate.isPending }
        check(tapped && store.currentSpecialSlotId == last.id, "Explicitly pressing a tab still switches the slot group")
        store.switchSpecialSlot(id: first, fromNavigation: true)
        await wait { store.currentSpecialSlotId == first && !probe.hiddenEdges.leading }
        store.switchSpecialSlot(id: last.id, fromNavigation: true)
        await wait { store.currentSpecialSlotId == last.id && !probe.hiddenEdges.trailing }
        check(probe.hiddenEdges.leading && !probe.hiddenEdges.trailing && abs(frame(addID).minX - add.minX) < 1,
              "Selection reveals an offscreen group, fades only the hidden left edge, and keeps Add fixed")
        UserDefaults.standard.set(ThemeMode.light.rawValue, forKey: AppearanceDefaults.key)
        NSApp.appearance = ThemeMode.light.nsAppearance
        try? await Task.sleep(for: .milliseconds(300))
        capture("Space-槽位组-浅色")
        let created = await press(addID)
        await wait { store.currentPageSlotGroups.count == 10 && store.currentSpecialSlotId != last.id }
        check(created && store.currentPageSlotGroups.count == 10 && store.currentPageSlotGroups.last?.id == store.currentSpecialSlotId,
              "The fixed Add button really creates and reveals the new group")
        NSApp.appearance = ThemeMode.dark.nsAppearance
        UserDefaults.standard.set(ThemeMode.dark.rawValue, forKey: AppearanceDefaults.key)
    }

    @MainActor private final class GroupMenuProbe {
        var opened: NSMenu?
    }

    private final class SearchFixture: ObservableObject {
        let selection = SearchResultSelection()
        var selected: String? {
            get { selection.id }
            set { selection.id = newValue }
        }
        @Published var sort: SlotSearchSortRule = .smart
        let results = (1...300).map {
            SlotGlobalSearchResult(pageId: "p", pageName: "创作素材", groupId: "group-\($0 / 10)",
                groupName: "镜头参考", slot: $0 % 10 + 1,
                content: SlotContent(text: "镜头 \($0) · 保持自然光影与空间层次"), label: "",
                pageOrder: 0, groupOrder: $0 / 10)
        }
    }
    private struct SearchFixtureView: View {
        @ObservedObject var state: SearchFixture
        var body: some View {
            GlobalSearchResultsView(results: state.results, currentPageId: "p", currentGroupId: "",
                onJump: { _ in }, sortRule: $state.sort, selectionModel: state.selection)
                .padding(12)
        }
    }
}
#endif
