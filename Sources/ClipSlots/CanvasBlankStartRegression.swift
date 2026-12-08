#if DEBUG
import AppKit
import ClipSlotsKit
import WebKit

@MainActor
enum CanvasBlankStartRegression {
    private static var started = false

    static func schedule(canvas: CanvasStore, cinemap: CinemapWorkspaceOwner,
                         request: @escaping (WorkspaceMode) -> Void, ready: @escaping () -> Bool,
                         session: @escaping () -> AgentChatModel, closeAgent: @escaping () -> Void) {
        let env = ProcessInfo.processInfo.environment
        guard !started, let path = env["CLIPSLOTS_BLANK_START_PROBE"] else { return }
        guard path.hasPrefix("/private/tmp/clipflow-canvas-start-"),
              env["CLIPSLOTS_DATA_DIR"] == path + "/data",
              Bundle.main.bundleIdentifier == "com.clipslots.app.canvas-start-regression",
              Bundle.main.object(forInfoDictionaryKey: "ClipSlotsIsolatedCandidate") as? Bool == true else { exit(2) }
        started = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            await run(URL(fileURLWithPath: path), canvas, cinemap, request, ready, session, closeAgent)
        }
    }

    private static func run(_ directory: URL, _ canvas: CanvasStore, _ cinemap: CinemapWorkspaceOwner,
                            _ request: (WorkspaceMode) -> Void, _ ready: () -> Bool,
                            _ session: () -> AgentChatModel, _ closeAgent: () -> Void) async {
        var passed = 0, failures: [String] = []
        func check(_ condition: Bool, _ label: String) {
            if condition { passed += 1 } else { failures.append(label) }
            NSLog("[CanvasStart] \(condition ? "PASS" : "FAIL") \(label)")
        }
        func pause(_ ms: Int = 150) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func wait(_ condition: () -> Bool, steps: Int = 90) async -> Bool {
            for _ in 0..<steps {
                if condition() { return true }
                await pause(35)
            }
            return condition()
        }
        guard let win = NSApp.windows.first(where: { $0.canBecomeMain }), let root = win.contentView else { exit(3) }
        NativeAccessibilityProbe.enable()
        func element(_ id: String) -> AnyObject? {
            NativeAccessibilityProbe.elements(root).first { $0.accessibilityIdentifier?() == id }
        }
        func descendants<T: NSView>(_ view: NSView, of type: T.Type) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, of: type) }
        }
        func anchor() -> CanvasInputAnchor.AnchorView? {
            descendants(root, of: CanvasInputAnchor.AnchorView.self).first { !$0.isHiddenOrHasHiddenAncestor }
        }
        func capture(_ name: String) {
            root.layoutSubtreeIfNeeded()
            if let image = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                root.cacheDisplay(in: root.bounds, to: image)
                try? image.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name + ".png"))
            }
        }
        func mouse(_ point: CGPoint, types: [NSEvent.EventType], count: Int = 1) async {
            for type in types {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                    context: nil, eventNumber: count, clickCount: count, pressure: 1) else { continue }
                NSApp.postEvent(event, atStart: false)
                await pause(22)
            }
        }
        func click(_ id: String) async -> Bool {
            guard let frame = element(id)?.accessibilityFrame?(), !frame.isEmpty else { return false }
            let point = win.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
            await mouse(point, types: [.mouseMoved, .leftMouseDown, .leftMouseUp])
            return true
        }
        func theme(_ dark: Bool) {
            UserDefaults.standard.set(dark ? "dark" : "light", forKey: AppearanceDefaults.key)
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        }
        func verifyStage(_ child: NSView, _ label: String, fullBleed: Bool = false) {
            let rect = child.convert(child.bounds, to: root)
            let top = root.isFlipped ? rect.minY - root.bounds.minY : root.bounds.maxY - rect.maxY
            let bottom = root.bounds.height - top - rect.height
            check(abs(top - (fullBleed ? 0 : CinemapDesktopChrome.headerHeight)) < 1,
                  "\(label) \(fullBleed ? "reaches the top of the window behind navigation" : "begins below the shared header"): \(rect)")
            let gutter: CGFloat = fullBleed ? 0 : WorkspaceStageMetrics.gutter
            check(abs(root.bounds.maxX - rect.maxX - gutter) < 1 && abs(bottom - gutter) < 1,
                  "\(label) \(fullBleed ? "reaches the trailing and bottom window edges" : "preserves the trailing and bottom gutters")")
            check(abs(rect.minX - WorkspaceSidebarStyle.width(cinemap.sidebarWidth, collapsed: cinemap.sidebarCollapsed)) < 1,
                  "\(label) meets the sidebar without resizing it")
        }
        func cornerLevels(_ stage: NSView) -> (corner: Double, interior: Double, sidebar: Double)? {
            root.layoutSubtreeIfNeeded()
            guard let image = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return nil }
            root.cacheDisplay(in: root.bounds, to: image)
            func level(x: CGFloat, y: CGFloat) -> Double? {
                let p = stage.convert(CGPoint(x: x, y: y), to: root)
                let px = Int((p.x - root.bounds.minX) * CGFloat(image.pixelsWide) / root.bounds.width)
                let top = root.isFlipped ? p.y - root.bounds.minY : root.bounds.maxY - p.y
                let py = Int(top * CGFloat(image.pixelsHigh) / root.bounds.height)
                guard px >= 0, px < image.pixelsWide, py >= 0, py < image.pixelsHigh else { return nil }
                guard let color = image.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { return nil }
                return Double(color.redComponent)
            }
            guard let corner = level(x: 2, y: 2), let interior = level(x: 9, y: 27),
                  let sidebar = level(x: -12, y: 2) else { return nil }
            return (corner, interior, sidebar)
        }
        func verifySquareCorner(_ stage: NSView, _ label: String) async {
            if let samples = cornerLevels(stage) {
                check(abs(samples.corner - samples.interior) < 0.025
                      && abs(samples.corner - samples.sidebar) > 0.025,
                      "\(label) background fills the corner without a frame: \(samples)")
            } else { check(false, "\(label) has a measurable corner") }
            let top = CinemapDesktopChrome.headerHeight
            let point = stage.convert(CGPoint(x: 20, y: top + 8), to: nil)
            CanvasMenuLatencyObservation.events = []
            await mouse(point, types: [.leftMouseDown, .leftMouseUp])
            await mouse(point, types: [.leftMouseDown, .leftMouseUp], count: 2)
            let opened = await wait { element("canvas-add-node-image") != nil }
            check(opened, "\(label) accepts a double-click immediately below navigation")
            if !opened { NSLog("[CanvasStart] Pointer detail: \(CanvasMenuLatencyObservation.events)") }
            await mouse(stage.convert(CGPoint(x: 8, y: top + 10), to: nil), types: [.leftMouseDown, .leftMouseUp])
            check(await wait { element("canvas-add-node-image") == nil }, "\(label) closes the corner menu normally")
        }
        closeAgent()
        canvas.isLibraryExpanded = false
        cinemap.sidebarCollapsed = false
        theme(true)
        win.setContentSize(CGSize(width: 1180, height: 740))
        win.collectionBehavior.insert(.moveToActiveSpace)
        win.level = .floating
        win.center()
        NSApp.unhide(nil)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        request(.canvas)
        check(await wait { ready() && anchor() != nil }, "Canvas mounts in the app")
        canvas.projectNavigationRequest = .init(action: "home", projectID: "", name: "")
        check(await wait { element("canvas-project-home") != nil }, "project home is visible")
        check(element("canvas-start-image") == nil, "project home does not show editor starter")
        if let stage = anchor(), let samples = cornerLevels(stage) {
            verifyStage(stage, "Project picker")
            check(abs(samples.corner - samples.sidebar) < 0.025,
                  "project home's rounded corner still reveals the outer frame: \(samples)")
        } else { check(false, "project home has a measurable corner") }
        capture("canvas-home-rounded-dark")
        canvas.projectNavigationRequest = .init(action: "create", projectID: "", name: "Starter Test")
        check(await wait { element("canvas-start-image") != nil }, "new blank project shows its starter")
        let projectID = canvas.activeProjectId
        if let stage = anchor() {
            verifyStage(stage, "Blank editor", fullBleed: true)
            await verifySquareCorner(stage, "Blank editor")
        }
        check(element("canvas-library-expand") == nil && element("canvas-choose-project") == nil,
              "duplicate in-canvas launchers are absent")
        for id in ["folder", "image", "video", "audio", "prompt"] {
            check(element("canvas-start-\(id)") != nil, "starter shows \(id)")
        }
        _ = await wait { cinemap.regressionSidebarReady }
        await pause(260)
        capture("canvas-empty-dark")
        theme(false)
        await pause(320)
        capture("canvas-empty-light")
        theme(true)
        if let stage = anchor() {
            let point = stage.convert(CGPoint(x: 145, y: 140), to: nil)
            await mouse(point, types: [.leftMouseDown, .leftMouseUp])
            await mouse(point, types: [.leftMouseDown, .leftMouseUp], count: 2)
            check(await wait { element("canvas-add-node-image") != nil },
                  "double-click still opens the node menu")
            await mouse(stage.convert(CGPoint(x: 20, y: 120), to: nil), types: [.leftMouseDown, .leftMouseUp])
            await mouse(point, types: [.rightMouseDown])
            check(await wait { element("canvas-add-node-image") != nil },
                  "right-click still opens the node menu")
            await mouse(stage.convert(CGPoint(x: 20, y: 120), to: nil), types: [.leftMouseDown, .leftMouseUp])
        }
        for (id, kind) in [("image", CanvasNodeKind.image), ("video", .video), ("audio", .audio)] {
            check(await click("canvas-start-\(id)"), "clickable \(id) card")
            check(await wait { canvas.nodes.first?.kind == kind }, "\(id) card creates the real node")
            let hasGenerator = kind == .audio ? canvas.nodes.first?.hasToolComposer == true
                : canvas.nodes.first?.mediaRole == .generation && canvas.nodes.first?.canGenerate == true
            check(canvas.nodes.count == 1 && hasGenerator, "\(id) exposes its real generator without a second node")
            check(await wait { element("canvas-start-\(id)") == nil }, "nonblank editor hides starter after \(id)")
            if id == "image" {
                let nodeID = canvas.nodes.first?.id
                canvas.projectNavigationRequest = .init(action: "home", projectID: "", name: "")
                check(await wait { canvas.projectHomePresented && element("canvas-project-home") != nil },
                      "returning to the project picker restores the home view")
                canvas.projectNavigationRequest = .init(action: "project", projectID: projectID, name: "")
                check(await wait { !canvas.projectHomePresented && element("canvas-project-home") == nil }
                      && canvas.nodes.first?.id == nodeID, "selecting an existing project keeps its nodes")
                if let stage = anchor() {
                    verifyStage(stage, "Existing project's editor", fullBleed: true)
                    await verifySquareCorner(stage, "Existing project's editor")
                }
                capture("canvas-project-square-dark")
            }
            _ = canvas.undo()
            check(await wait { element("canvas-start-\(id)") != nil }, "undo returns to the blank editor")
        }
        check(await wait { cinemap.regressionSidebarReady }, "shared sidebar is ready")
        if let sidebar = cinemap.regressionSidebarWebView {
            _ = try? await sidebar.evaluateJavaScript("document.querySelector('[data-kind=\"assets\"]').click()")
            check(await wait { canvas.isLibraryExpanded }, "shared sidebar Assets button opens the existing library")
            check(await click("canvas-library-collapse"), "library close remains clickable")
            check(await wait { !canvas.isLibraryExpanded }, "library close restores canvas width")
        }
        check(await click("canvas-start-folder"), "local folder entry responds")
        let folderPanel = { NSApp.windows.compactMap { $0 as? NSOpenPanel }.first(where: \.isVisible) }
        check(await wait { folderPanel() != nil }, "local folder entry opens a native chooser")
        if let panel = folderPanel() {
            check(panel.canChooseDirectories && !panel.canChooseFiles && !panel.allowsMultipleSelection,
                  "folder chooser requests one explicit directory")
            panel.cancel(nil)
            await pause(180)
        }
        let model = session()
        model.draft = "Existing project draft"
        check(await click("canvas-start-prompt"), "prompt can receive native input")
        if let editor = win.firstResponder as? NSTextView {
            editor.insertText("Canvas starter prompt", replacementRange: editor.selectedRange())
        }
        await pause(150)
        check(await click("canvas-start-send"), "composer exposes a send arrow")
        check(await wait { model.draft.contains("Canvas starter prompt") }, "starter hands text to the correct project session")
        check(model.draft.hasPrefix("Existing project draft") && canvas.activeProjectId == projectID,
              "starter preserves the existing project draft")
        closeAgent()
        win.makeKeyAndOrderFront(nil)
        if let nav = descendants(root, of: WKWebView.self).first(where: { $0.url?.path == "/_host/navigation/index.html" }),
           let point = try? await nav.evaluateJavaScript("""
               (() => {
                 const link = [...document.querySelectorAll('a')].find(a => a.textContent.trim() === 'Cinemap');
                 if (!link) return null;
                 const r = link.getBoundingClientRect();
                 return [r.x + r.width / 2, r.y + r.height / 2];
               })()
               """) as? [CGFloat], point.count == 2 {
            await mouse(nav.convert(CGPoint(x: point[0], y: point[1]), to: nil), types: [.leftMouseDown, .leftMouseUp])
        }
        let navWorked = await wait { cinemap.regressionContentWebView?.window === win }
        check(navWorked, "pinned navigation remains clickable over the full-bleed canvas")
        if !navWorked { request(.cinemap) }
        let screenLocked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
        var homeDocumentChecked = false
        for _ in 0..<300 {
            if cinemap.homeReady { break }
            if screenLocked, let web = cinemap.regressionContentWebView,
               ((try? await web.evaluateJavaScript("""
               document.readyState === 'complete' && document.visibilityState === 'hidden' &&
               document.documentElement.dataset.homeReady !== undefined && !!window.ClipSlotsCinemapHost &&
               !!document.querySelector('#home')
               """)) as? Bool) == true {
                homeDocumentChecked = true
                break
            }
            await pause(65)
        }
        let homeReady = cinemap.homeReady
        if screenLocked {
            check(homeReady || homeDocumentChecked, "Cinemap mounts its home document; visible animation requires an unlocked desktop")
        } else {
            check(homeReady, "Cinemap home mounts and reveals on the desktop")
        }
        if let web = cinemap.regressionContentWebView {
            verifyStage(web, "Cinemap")
            check(web.layer?.masksToBounds == true && web.layer?.cornerCurve == .continuous
                && web.layer?.cornerRadius == WorkspaceStageMetrics.radius, "Cinemap clips its live content to the shared corner radius")
        } else { check(false, "Cinemap content viewport available") }
        capture(homeReady ? "cinemap-dark" : "cinemap-loading-dark")
        let report: [String: Any] = ["passed": passed, "failures": failures,
            "screenLocked": screenLocked, "cinemapVisibleReveal": homeReady,
            "cinemapHomeDocumentReady": homeReady || homeDocumentChecked]
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("report.json"))
        NSApp.terminate(nil)
    }
}
#endif
