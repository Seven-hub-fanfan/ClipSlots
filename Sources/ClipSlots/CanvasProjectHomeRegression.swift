#if DEBUG || CINEMAP_INSPECTION
import AppKit
import SwiftUI
import WebKit
import Foundation
import CryptoKit
import ClipSlotsKit

/// Isolated persistence checks and a small fixture for the real application.
@MainActor enum CanvasProjectHomeRegression {
    static func runReadinessIfRequested() {
        CanvasHomeVideoRegression.runIfRequested()
        let env = ProcessInfo.processInfo.environment
        guard env["CLIPSLOTS_HOME_READINESS_REGRESSION"] == "1",
              let report = env["CLIPSLOTS_HOME_REPORT"],
              report.hasPrefix("/private/tmp/clipslots-cinemap-") else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            var checks: [[String: Any]] = []
            var renderingStates: [[String: Any]] = []
            func check(_ passed: Bool, _ name: String) {
                checks.append(["name": name, "passed": passed])
                print("\(passed ? "PASS" : "FAIL") \(name)")
            }
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            for empty in [false, true] {
                var notified = false, failed = false
                var snapshot = CanvasHomeSnapshot.metadata(empty ? [] : [.init(name: "加载测试")])
                if !empty { snapshot.projects[0].suggestion = "保留构图，补一段夜景。" }
                var action: (String, String, String)?
                let parent = CanvasHomeWebView(snapshot: snapshot, activeID: snapshot.projects.first?.project.id ?? "",
                    light: empty, onReadiness: { result in
                        if case .success = result { notified = true } else {
                            failed = true
                            print("READINESS ERROR \(result)")
                        }
                    }, onAction: { kind, id, text, _ in action = (kind, id, text) })
                let coordinator = CanvasHomeWebView.Coordinator(parent)
                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = .nonPersistent()
                let handler = CanvasHomeSchemeHandler(directory: CanvasProjectHomeResources.directory!)
                configuration.setURLSchemeHandler(handler, forURLScheme: "clipslots-home")
                coordinator.handler = handler
                configuration.userContentController.add(coordinator, name: "projectHome")
                // Delay only the transport marker, while the actual page loads.
                configuration.userContentController.addUserScript(WKUserScript(source: """
                    const bridge = window.webkit.messageHandlers.projectHome;
                    const send = bridge.postMessage.bind(bridge);
                    bridge.postMessage = message => message.action === "ready"
                        ? setTimeout(() => send(message), 700) : send(message);
                    """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
                let web = WKWebView(frame: window.contentView!.bounds, configuration: configuration)
                web.navigationDelegate = coordinator
                coordinator.webView = web
                window.contentView = web
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                web.load(URLRequest(url: URL(string: "clipslots-home://app/index.html")!))
                coordinator.startDeadline()
                try? await Task.sleep(nanoseconds: 300_000_000)
                check(!notified && !coordinator.displayed, "Slow \(empty ? "empty" : "populated") home remains gated before transport")
                for _ in 0..<100 {
                    if notified || failed { break }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                check(notified && !failed && coordinator.displayed, "Native readiness accepts initialized \(empty ? "empty" : "populated") WebKit layout")
                @MainActor func read(_ script: String) async throws -> Any? {
                    try await withCheckedThrowingContinuation { continuation in
                        web.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) {
                            continuation.resume(with: $0.map { Optional($0) })
                        }
                    }
                }
                let evidence: Any?
                do {
                    evidence = try await read("return {...window.projectHome.inspect(), visibility:document.visibilityState, fonts:document.fonts.status}")
                } catch {
                    evidence = nil
                    print("INSPECTION ERROR \(error)")
                    let diagnostic = try? await read("return JSON.stringify({url:location.href,ready:document.readyState,home:typeof window.projectHome,errors:window.homeErrors})")
                    print("PAGE DIAGNOSTIC \(diagnostic as Any)")
                }
                let state = evidence as? [String: Any]
                renderingStates.append(["empty": empty, "visibility": state?["visibility"] as? String ?? "unknown",
                                        "fonts": state?["fonts"] as? String ?? "unknown"])
                check((state?["cells"] as? [Any])?.count == (empty ? 1 : 2), "Rendered project count includes the new-project cell")
                check(state?["light"] as? Bool == empty, "Theme is applied before readiness")
                check(state?["fonts"] as? String == "loaded", "Font layout is ready before accepting the page")
                if !empty {
                    let prefill = try? await read("return document.querySelector('.home-prompt-editor').textContent")
                    check(prefill as? String == "保留构图，补一段夜景。", "Active project pre-fills its own prompt")
                    _ = try? await read("""
                        const input = document.querySelector('.home-prompt-editor');
                        input.textContent = '改成雨夜，保留皮革';
                        input.dispatchEvent(new Event('input', {bubbles:true}));
                        window.projectHome.setLanguage('en');
                        input.dispatchEvent(new KeyboardEvent('keydown', {key:'Enter', isComposing:true, bubbles:true}));
                        """)
                    check(action == nil, "Confirming a Chinese composition does not activate the project")
                    let kept = try? await read("return document.querySelector('.home-prompt-editor').textContent")
                    check(kept as? String == "改成雨夜，保留皮革", "Changing language preserves the live draft")
                    _ = try? await read("document.querySelector('#continue').click()")
                    for _ in 0..<30 where action == nil { try? await Task.sleep(for: .milliseconds(20)) }
                    check(action?.0 == "prompt" && action?.1 == snapshot.projects[0].project.id
                        && action?.2 == "改成雨夜，保留皮革", "Continue sends the edited prompt with the selected project ID")
                } else {
                    _ = try? await read("document.querySelector('#blank').click()")
                    for _ in 0..<30 where action == nil { try? await Task.sleep(for: .milliseconds(20)) }
                    check(action?.0 == "create" && action?.1 == "", "Blank action is independent of the prompt")
                }
                print("VISIBILITY \(state?["visibility"] as Any)")
                coordinator.invalidate()
                configuration.userContentController.removeScriptMessageHandler(forName: "projectHome")
                web.stopLoading(); web.navigationDelegate = nil; coordinator.webView = nil
            }
            var callbacks = 0
            let parent = CanvasHomeWebView(snapshot: .metadata([]), activeID: "", light: false,
                onReadiness: { _ in callbacks += 1 }, onAction: { _, _, _, _ in })
            let coordinator = CanvasHomeWebView.Coordinator(parent)
            let web = WKWebView()
            coordinator.webView = web
            coordinator.webViewWebContentProcessDidTerminate(web)
            check(callbacks == 1 && !coordinator.displayed, "Web process failure reports a recoverable error without revealing content")
            window.orderOut(nil)
            let failed = checks.filter { $0["passed"] as? Bool == false }.count
            let output: [String: Any] = ["checks": checks, "failed": failed, "completed": true,
                                        "renderingStates": renderingStates,
                                        "coversFullWorkspaceSwitch": false]
            do {
                try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
                    .write(to: URL(fileURLWithPath: report))
            } catch { print(error); exit(1) }
            exit(failed == 0 ? 0 : 1)
        }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { _ in exit(1) }
        NSApplication.shared.run()
        exit(1)
    }
    static func runIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard environment["CLIPSLOTS_HOME_MODEL_REGRESSION"] == "1",
              let path = environment["CLIPSLOTS_DATA_DIR"], path.hasPrefix("/tmp/clipslots-project-picker-"),
              let report = environment["CLIPSLOTS_HOME_REPORT"] else { return }
        var checks: [[String: Any]] = []
        func check(_ passed: Bool, _ name: String) {
            checks.append(["name": name, "passed": passed])
            print("\(passed ? "PASS" : "FAIL") \(name)")
        }
        let root = URL(fileURLWithPath: path)
        let storage = CanvasStorage(rootOverride: root)
        let projectStorage = CanvasProjectStorage(rootOverride: root)
        let canvas = CanvasStore(storage: storage, projectStorage: projectStorage)
        check(canvas.projectHomePresented, "First canvas entry presents the project-home page")
        canvas.projectHomePresented = false
        check(!canvas.projectHomePresented, "Canvas-home dismissal persists in its per-window store")
        canvas.projectHomePresented = true
        let first = canvas.activeProject
        let second = canvas.createProject(name: "图像项目")
        check(second.id != first.id, "Native project creation keeps the original project")
        let third = canvas.createProject(name: "文本与空节点")
        check(third.id != second.id, "Project IDs remain independent")
        let privateSlots = SpecialSlotStorage(baseDirectory: root.appendingPathComponent("canvas/private_slots"), role: .canvasPrivate)
        _ = try? privateSlots.ensureReservedGroup(id: second.privateGroupId, name: second.privateGroupName)
        _ = try? privateSlots.ensureReservedGroup(id: third.privateGroupId, name: third.privateGroupName)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 360, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for y in 0..<360 { for x in 0..<640 {
            let offset = y * bitmap.bytesPerRow + x * 3
            bitmap.bitmapData![offset] = UInt8(x * 255 / 640)
            bitmap.bitmapData![offset + 1] = UInt8(y * 255 / 360)
            bitmap.bitmapData![offset + 2] = 90
        }}
        var imageContent = SlotContent()
        imageContent.attachments = [.init(name: "preview.jpg", type: .image,
            data: bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]))]
        check(privateSlots.set(1, content: imageContent, in: second.privateGroupId), "Fixture media writes to an existing private group")
        var imageNode = CanvasNode(pageId: SpecialSlotStorage.canvasPrivatePageId,
            groupId: second.privateGroupId, slot: 1, kind: .image, x: 80, y: 60)
        imageNode.mediaRole = .source
        imageNode.textGenerationPrompt = "与图像生成无关"
        var promptSlot = SlotContent()
        promptSlot.items = [[.init(type: "public.utf8-plain-text", data: Data("保留白色皮革".utf8))]]
        check(privateSlots.set(2, content: promptSlot, in: second.privateGroupId), "Fixture saves the real media slot prompt")
        var generationNode = CanvasNode(pageId: SpecialSlotStorage.canvasPrivatePageId,
            groupId: second.privateGroupId, slot: 2, kind: .video, x: 440, y: 90)
        generationNode.mediaRole = .generation
        _ = storage.save(CanvasDocument(nodes: [imageNode, generationNode]), projectId: second.id)
        var text = SlotContent(); text.items = [[.init(type: "public.utf8-plain-text", data: Data("原文 <安全> & 保留".utf8))]]
        check(privateSlots.set(1, content: text, in: third.privateGroupId), "Fixture text writes to an existing private group")
        canvas.placeSlot(pageId: SpecialSlotStorage.canvasPrivatePageId, groupId: third.privateGroupId,
                         slot: 1, name: "文本", at: CGPoint(x: 260, y: 160), kind: .text)
        let node = canvas.nodes[0]
        let document = root.appendingPathComponent("canvas/projects/\(third.id)/canvas.json")
        check(canvas.flushSave(), "Fixture canvas saves through the native persistence path")
        let before = try? Data(contentsOf: document)
        let input = canvas.projectHomeInput()
        let snapshot = CanvasHomeSnapshot.load(projects: canvas.projects, root: input.root, documents: input.documents)
        check(canvas.activeProjectId == third.id && canvas.nodes == [node], "Preview generation leaves the active document and nodes intact")
        check(before == (try? Data(contentsOf: document)), "Preview generation does not rewrite canvas.json")
        check(snapshot.projects.count == 3, "All native projects appear in the preview snapshot")
        let preview = snapshot.projects.first(where: { $0.project.id == second.id })?.outputs.first
        check(snapshot.projects.first(where: { $0.project.id == second.id })?.suggestion == "保留白色皮革"
            && snapshot.projects.first(where: { $0.project.id == third.id })?.suggestion == "",
              "Each homepage suggestion comes only from its own local project")
        check(preview?.ticket != nil && snapshot.images.count == 1, "Inactive project resolves its actual local media to an opaque thumbnail ticket")
        check(abs((preview?.aspect ?? 0) - 16.0 / 9) < 0.001, "Preview aspect derives from original media pixels")
        check(snapshot.projects.first(where: { $0.project.id == third.id })?.outputs.first?.text == "原文 <安全> & 保留",
              "Preview reads actual slot text without escaping or modifying it")
        canvas.placeSlot(pageId: SpecialSlotStorage.canvasPrivatePageId, groupId: third.privateGroupId,
                         slot: 2, name: "未保存", at: CGPoint(x: 700, y: 160), kind: .text)
        let pending = canvas.projectHomeInput()
        check(pending.documents[third.id]?.nodes.count == 2, "Current unsaved nodes take precedence over the disk snapshot")
        check(canvas.switchProject(to: second.id), "Native switch opens the selected project")
        check(storage.load(projectId: third.id).nodes.count == 2, "Switch saves pending changes in the project being left")
        check(canvas.renameProject(id: third.id, name: "重命名项目"), "Homepage can rename a project without switching to it")
        check(canvas.activeProjectId == second.id, "Renaming a preview does not adopt it")
        check(!canvas.switchProject(to: "missing"), "Stale project identities cannot switch the canvas")
        check(canvas.projects.count == 3, "Stale selection preserves the complete project index")
        check(CanvasProjectHomeResources.directory != nil, "Packaged application resolves offline project-home resources")
        canvas.projectHomePresented = true
        check(canvas.flushSave(), "Final fixture saves before native UI verification")
        do {
            let fm = FileManager.default
            let inactive = canvas.createProject(name: "Inactive deletion fixture")
            _ = try privateSlots.ensureReservedGroup(id: inactive.privateGroupId, name: inactive.privateGroupName)
            check(privateSlots.set(1, content: SlotContent(text: "Retained inactive body"), in: inactive.privateGroupId),
                  "Deletion fixture uses real private contents")
            privateSlots.slotStorage(for: inactive.privateGroupId).finishPendingWritesBeforeMovingDirectory()
            canvas.placeSlot(pageId: SpecialSlotStorage.canvasPrivatePageId, groupId: inactive.privateGroupId,
                             slot: 1, name: "Pending inactive generation", at: CGPoint(x: 100, y: 100), kind: .text)
            if let ticket = canvas.beginGeneration(canvas.nodes[0]) {
                let generation = Task<Void, Never> {}
                canvas.trackGeneration(generation, token: ticket.token)
                check(canvas.switchProject(to: second.id), "Generation fixture becomes inactive through a real switch")
                let graph = projectStorage.docURL(projectId: inactive.id)
                let graphBackup = graph.appendingPathExtension("saved")
                try fm.moveItem(at: graph, to: graphBackup)
                try fm.createDirectory(at: graph, withIntermediateDirectories: false)
                try Data("blocked save".utf8).write(to: graph.appendingPathComponent("blocker"))
                canvas.updateGeneration(ticket.token) { $0.textGenerationPrompt = "Pending generation result" }
                check(canvas.projectHomeInput().documents[inactive.id]?.nodes.first?.textGenerationPrompt == "Pending generation result",
                      "Actual inactive generation write retains its failed pending snapshot")
                if case .failed(let failure) = canvas.deleteProject(id: inactive.id) {
                    check(failure.stage == .save && !failure.requiresRecovery,
                          "Inactive pending disk failure reports a preserved-data save failure")
                } else { check(false, "Inactive pending disk failure must reject deletion") }
                check(!generation.isCancelled && canvas.generationNode(ticket.token) != nil,
                      "Rejected deletion preserves the relevant generation task and identity")
                check(canvas.activeProjectId == second.id && canvas.projects.contains { $0.id == inactive.id },
                      "Rejected deletion does not navigate or change project visibility")
                try fm.removeItem(at: graph)
                try fm.moveItem(at: graphBackup, to: graph)
                let privateTrash = privateSlots.storageRoot.appendingPathComponent(".trash")
                let trashBackup = privateSlots.storageRoot.appendingPathComponent("saved-trash")
                let hadTrash = fm.fileExists(atPath: privateTrash.path)
                if hadTrash { try fm.moveItem(at: privateTrash, to: trashBackup) }
                try Data("blocked private deletion".utf8).write(to: privateTrash)
                if case .failed(let failure) = canvas.deleteProject(id: inactive.id) {
                    check(failure.stage == .privateContents && !failure.requiresRecovery,
                          "Private-content deletion failure restores the pending inactive document")
                } else { check(false, "Private-content failure must reject native deletion") }
                check(!generation.isCancelled && canvas.projectHomeInput().documents[inactive.id] != nil,
                      "Uncommitted deletion retains pending state and generation after a successful flush")
                try fm.removeItem(at: privateTrash)
                if hadTrash { try fm.moveItem(at: trashBackup, to: privateTrash) }
                if case .deleted(let receipt) = canvas.deleteProject(id: inactive.id) {
                    let trashedGraph = receipt.documentTrashURL.map { $0.appendingPathComponent("canvas.json") }
                    let restored = try trashedGraph.map {
                        try JSONDecoder().decode(CanvasDocument.self, from: Data(contentsOf: $0))
                    }
                    check(restored?.nodes.first?.textGenerationPrompt == "Pending generation result",
                          "Committed deletion trashes the latest inactive pending graph")
                    check(!receipt.privateContentsTrashURLs.isEmpty,
                          "Committed native deletion includes private-content recovery locations")
                } else { check(false, "Repaired disk permits committed native deletion") }
                check(generation.isCancelled && canvas.generationNode(ticket.token) == nil,
                      "Only committed deletion cancels generation and retires its ticket")
                check(canvas.projectHomeInput().documents[inactive.id] == nil,
                      "Committed deletion clears inactive pending state")
                check(canvas.flushSave() && canvas.saveStatus == .saved,
                      "Deleted project's save failures no longer poison later flushes")
                canvas.updateGeneration(ticket.token) { $0.textGenerationPrompt = "Late generation result" }
                check(canvas.flushSave() && !fm.fileExists(atPath: graph.path),
                      "Later save and generation completion cannot resurrect a deleted project")
            } else { check(false, "Real native generation ticket is available for the deletion fixture") }
            if case .notFound = canvas.deleteProject(id: "missing") {
                check(true, "Stale native deletion reports notFound, not lastProject")
            } else { check(false, "Stale native deletion must report notFound") }
        } catch { check(false, "Native deletion fixture failed: \(error)") }
        let failed = checks.filter { $0["passed"] as? Bool == false }.count
        let output: [String: Any] = ["checks": checks, "failed": failed,
            "dataRoot": root.path, "projects": canvas.projects.map(\.id),
            "canvasSHA256BeforePreview": before.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? ""]
        do {
            try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
                .write(to: URL(fileURLWithPath: report))
        } catch { print(error); exit(1) }
        exit(failed == 0 ? 0 : 1)
    }
}
#endif
