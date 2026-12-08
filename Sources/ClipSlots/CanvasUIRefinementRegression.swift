#if DEBUG || CINEMAP_INSPECTION
import AppKit
import SwiftUI
import ClipSlotsKit

/// Mounts the affected production views and exercises a real stdio MCP approval.
@MainActor enum CanvasUIRefinementRegression {
    private final class SidebarState { var visible = false }
    private final class ApprovalEvidence {
        var models: [AgentChatModel] = []
        var pendingAtDelivery: [Bool] = []
    }

    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard env["CLIPSLOTS_CANVAS_UI_REGRESSION"] == "1",
              let root = env["CLIPSLOTS_DATA_DIR"],
              root.hasPrefix("/private/tmp/clipslots-ui-147/fixtures/canvas/"),
              let output = env["CLIPSLOTS_CANVAS_UI_REPORT"] else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in await run(root: URL(fileURLWithPath: root), output: URL(fileURLWithPath: output)) }
        Timer.scheduledTimer(withTimeInterval: 100, repeats: false) { _ in exit(1) }
        NSApplication.shared.run()
        exit(1)
    }

    private static func run(root: URL, output: URL) async {
        let defaults = UserDefaults.standard
        let oldLanguage = defaults.object(forKey: AppInterfaceLanguage.preferenceKey)
        let oldAppearance = NSApp.appearance
        defaults.set("en", forKey: AppInterfaceLanguage.preferenceKey)
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        var checks: [[String: Any]] = []
        var evidence: [[String: Any]] = []
        func check(_ passed: Bool, _ name: String) {
            checks.append(["name": name, "passed": passed])
            print("\(passed ? "PASS" : "FAIL") \(name)")
        }
        func settle(_ milliseconds: Int = 250) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        func elements(_ root: AnyObject) -> [AnyObject] {
            var visited = Set<ObjectIdentifier>()
            func visit(_ node: AnyObject, _ depth: Int) -> [AnyObject] {
                guard depth < 40, visited.insert(ObjectIdentifier(node)).inserted else { return [] }
                return [node] + ((node.accessibilityChildren?() ?? []) + ((node as? NSView)?.subviews ?? []))
                    .flatMap { visit($0 as AnyObject, depth + 1) }
            }
            return visit(root, 0)
        }
        func find(_ root: AnyObject, _ id: String) -> AnyObject? {
            elements(root).first { $0.accessibilityIdentifier?() == id }
        }
        func capture(_ view: NSView, _ name: String) -> NSBitmapImageRep? {
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: output.deletingLastPathComponent().appendingPathComponent(name + ".png"))
            return bitmap
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1280, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let store = SlotStoreObservable()
        let canvas = CanvasStore(storage: CanvasStorage(rootOverride: root), projectStorage: CanvasProjectStorage(rootOverride: root))
        let projectID = canvas.activeProjectId
        let document = canvas.nodes
        check(!canvas.isLibraryExpanded, "Fresh Canvas opens with assets collapsed")
        let sidebar = SidebarState()
        canvas.projectHomePresented = true
        let workspace = NSHostingView(rootView: CanvasWorkspaceView(store: store, canvas: canvas,
            agentVisible: Binding(get: { sidebar.visible }, set: { sidebar.visible = $0 })))
        window.contentView = workspace
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        await settle(1000)
        check(!canvas.isLibraryExpanded, "Mounting the project homepage does not reopen assets")
        canvas.projectNavigationRequest = .init(action: "assets", projectID: "", name: "")
        await settle()
        check(canvas.isLibraryExpanded, "Explicit asset navigation still opens the library")
        check(find(workspace, "canvas-library-collapse")?.accessibilityPerformPress?() == true, "Library close responds to native press")
        await settle()
        check(!canvas.isLibraryExpanded && canvas.activeProjectId == projectID && canvas.nodes == document,
              "Closing the library preserves the project and graph")
        canvas.projectHomePresented = false
        await settle(600)
        for initiallyVisible in [false, true] {
            sidebar.visible = initiallyVisible
            check(find(workspace, "canvas-connect-agent")?.accessibilityPerformPress?() == true, "Canvas Connect Agent button responds")
            await settle(500)
            let modal = NSApp.windows.first { $0.isVisible && find($0, "agent-external-close") != nil }
            check(modal != nil && sidebar.visible == initiallyVisible,
                  "Handoff picker preserves sidebar visibility \(initiallyVisible)")
            check(canvas.activeProjectId == projectID && canvas.nodes == document, "Handoff picker preserves active document")
            if let modal {
                if let view = modal.contentView { _ = capture(view, "handoff-sidebar-\(initiallyVisible)") }
                check(find(modal, "agent-external-close")?.accessibilityPerformPress?() == true, "Handoff close responds")
            }
            await settle()
            check(sidebar.visible == initiallyVisible && window.attachedSheet == nil,
                  "Closing handoff leaves sidebar visibility \(initiallyVisible) intact")
        }
        AgentSessionStore.shared.sidebarSession(canvas: canvas, store: store).stop()

        let nodeHost = NSHostingView(rootView: NodeCanvasSheet(store: store))
        window.contentView = nodeHost
        await settle()
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let theme = dark ? "dark" : "light"
            store.currentConnectionMap = .empty
            store.saveConnectionMapForCurrentGroup()
            await settle()
            _ = capture(nodeHost, "\(theme)-nodes-unlinked")
            store.connectSlots(fromSlot: 1, fromPort: .right, toSlot: 2, toPort: .left)
            await settle()
            check(store.currentConnectionMap.colorId(for: 1) == store.currentConnectionMap.colorId(for: 2)
                  && store.currentConnectionMap.colorId(for: 3) == nil, "\(theme): connected and unconnected slots remain distinct")
            // All eight palette captures are validated separately by visual_check.py.
            // This interaction pass needs only the blue connection.
            for color in [SlotConnectionColor.blue] {
                store.currentConnectionMap.edges[0].colorId = color.rawValue
                store.saveConnectionMapForCurrentGroup()
                await settle()
                _ = capture(nodeHost, "\(theme)-nodes-\(color)")
            }
            check(find(nodeHost, "connection-node-number-1") != nil && find(nodeHost, "connection-node-number-2") != nil,
                  "\(theme): connected node numbers remain accessible")
            check(find(nodeHost, "slot-attachment-1")?.accessibilityPerformPress?() == true,
                  "\(theme): connected attachment button retains native press")
            await settle()
            check(AttachmentManagerPanelController.shared.isVisible(forSlot: 1),
                  "\(theme): connected attachment opens the native manager")
            AttachmentManagerPanelController.shared.close()
            if let edge = store.currentConnectionMap.edges.first { store.disconnectEdge(id: edge.id) }
            await settle()
            check(store.currentConnectionMap.colorId(for: 1) == nil && store.currentConnectionMap.colorId(for: 2) == nil,
                  "\(theme): disconnect restores default appearance inputs")
            _ = capture(nodeHost, "\(theme)-nodes-disconnected")

            let mode = NSHostingView(rootView: ConnectionFullscreenView(store: store, onClose: {},
                onOpenNodeCanvas: {}, onOpenManager: {}))
            window.contentView = mode
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            await settle()
            _ = capture(mode, "\(theme)-connection-mode")
            let labels = elements(mode).flatMap {
                [$0.accessibilityLabel?(), ($0 as? NSAccessibilityProtocol)?.accessibilityValue() as? String].compactMap { $0 }
            }
            evidence.append(["view": "\(theme)-connection", "labels": labels])
            check(labels.joined(separator: " ").contains("Connection mode")
                  && labels.joined(separator: " ").contains("Current connections"),
                  "\(theme): restored connection page keeps English labels")
            window.contentView = nodeHost
        }

        let modeDefaults = UserDefaults(suiteName: "com.clipslots.ui147.modes")!
        modeDefaults.removePersistentDomain(forName: "com.clipslots.ui147.modes")
        let auto = AutoModeState(defaults: modeDefaults)
        auto.autoStoreEnabled = false; auto.autoPasteEnabled = false
        let controls = NSHostingView(rootView: SpaceAutomationPanel(store: store, ui: store.transientUI,
            autoMode: auto, saveShortcut: "⌥ 1", pasteShortcut: "⌘ 1"))
        window.contentView = controls
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        controls.layoutSubtreeIfNeeded()
        await settle()
        check(find(controls, "editor-store-back") == nil, "Inactive auto save hides cursor controls")
        for (id, enabled) in [("editor-auto-store", { auto.autoStoreEnabled }),
                              ("editor-auto-paste", { auto.autoPasteEnabled })] {
            _ = find(controls, id)?.accessibilityPerformPress?()
            await settle()
            check(enabled(), "\(id) retains native press")
        }
        check(auto.autoStoreEnabled && auto.autoPasteEnabled && auto.autoAdvanceEnabled,
              "Automation switches retain persistence and auto-advance linkage")
        check(find(controls, "editor-store-reset")?.accessibilityPerformPress?() == true
              && find(controls, "editor-paste-reset")?.accessibilityPerformPress?() == true,
              "Automation panel buttons invoke both cursor resets")
        _ = capture(controls, "automation-controls-en")

        let sessions = AgentSessionStore(dataRoot: root.appendingPathComponent("approval-sessions"))
        let model = sessions.sidebarSession(canvas: canvas, store: store)
        model.selectAccessMode(.fullAccess)
        model.selectAutomaticApproval(false)
        let approval = ApprovalEvidence()
        let observer = NotificationCenter.default.addObserver(forName: AgentChatModel.externalApprovalNotification,
            object: nil, queue: .main) { event in
                MainActor.assumeIsolated {
                    if let source = event.object as? AgentChatModel {
                        approval.models.append(source)
                        approval.pendingAtDelivery.append(source.pendingInteractions.contains(where: \.isPending))
                    }
                }
            }
        do {
            let handoff = try model.externalHandoffContext()
            check(approval.models.isEmpty && model.pendingInteractions.isEmpty, "Creating live MCP handoff emits no sidebar approval notification")
            let configuration = try handoff.mcpConfiguration()["mcpServers"]?["clipflow-project"] ?? [:]
            let env = configuration["env"]?[AgentLiveMCPLease.environmentKey]?.stringValue ?? ""
            let args = configuration["args"]?.arrayValue?.compactMap(\.stringValue) ?? []
            check(!env.isEmpty && handoff.sessionID == model.selectedConversationID
                  && handoff.liveLease?.projectID == projectID, "Handoff retains the active project, session and live MCP lease")
            for accept in [false, true] {
                let countBefore = canvas.nodes.count
                let rpc: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                    "params": ["name": "canvas_create_node", "arguments": ["kind": "text", "text": "UI147 approval fixture", "x": 200, "y": 200]]]
                let process = Task {
                    await AgentProcessRunner.run(executable: "/usr/bin/env",
                        arguments: [AgentLiveMCPLease.environmentKey + "=" + env, handoff.cliPath] + args,
                        standardInput: try rpc.encodedText() + "\n", timeout: 15, maxOutputBytes: 100_000)
                }
                var pending: AgentInteraction?
                for _ in 0..<100 {
                    pending = model.pendingInteractions.first(where: \.isPending)
                    if pending != nil { break }
                    await settle(50)
                }
                check(pending != nil && approval.models.last === model && approval.pendingAtDelivery.last == true,
                      "Real stdio MCP write delivers a pending native approval (\(accept ? "accept" : "decline"))")
                if let pending { _ = try await pending.respond(["decision": accept ? "accept" : "decline"]) }
                let result = try await process.value
                evidence.append(["view": "stdio-mcp-\(accept)", "exit": result.exitCode,
                                 "stdout": result.stdout, "stderr": result.stderr])
                check(result.exitCode == 0 && !result.timedOut, "Real MCP request finishes after native approval response")
                await settle()
                check(canvas.nodes.count == countBefore + (accept ? 1 : 0), "Native \(accept ? "accept applies" : "decline prevents") the external write")
                check(!model.pendingInteractions.contains(where: \.isPending), "Completed external approval is cleared")
            }
        } catch { check(false, "Live MCP verification: \(error.localizedDescription)") }
        model.stop()
        NotificationCenter.default.removeObserver(observer)
        modeDefaults.removePersistentDomain(forName: "com.clipslots.ui147.modes")
        window.orderOut(nil)
        NSApp.appearance = oldAppearance
        if let oldLanguage { defaults.set(oldLanguage, forKey: AppInterfaceLanguage.preferenceKey) }
        else { defaults.removeObject(forKey: AppInterfaceLanguage.preferenceKey) }
        let failed = checks.filter { $0["passed"] as? Bool != true }.count
        try? JSONSerialization.data(withJSONObject: ["checks": checks, "count": checks.count, "failed": failed, "evidence": evidence],
            options: [.prettyPrinted, .sortedKeys]).write(to: output)
        exit(failed == 0 ? 0 : 1)
    }
}
#endif
