import AppKit
import SwiftUI
import ClipSlotsKit

/// Actual workspace, card rendering, graph projection and native pointer owner.
/// The fixture deliberately uses tiny generated media and an isolated data directory.
@main enum PileWorkspaceRegression {
    @MainActor static func main() {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        precondition(ProcessInfo.processInfo.environment["CLIPSLOTS_DATA_DIR"]?.hasPrefix(root.path + "/") == true)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.appearance = NSAppearance(named: .aqua)
        UserDefaults.standard.set(true, forKey: UserPreferenceKeys.enableSlotConnection)
        let store = SlotStoreObservable()
        let canvas = CanvasStore()
        let host = NSHostingView(rootView: CanvasWorkspaceView(store: store, canvas: canvas,
            agentVisible: .constant(false), entryPrepared: true))
        let window = NSWindow(contentRect: CGRect(x: 40, y: 40, width: 1200, height: 800),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.title = "ClipSlots · Pile workspace regression"
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        Task { @MainActor in
            var passes: [String] = [], failures: [String] = [], samples: [[String: Any]] = []
            func check(_ value: Bool, _ name: String) {
                print("\(value ? "PASS" : "FAIL"): \(name)")
                if value { passes.append(name) } else { failures.append(name) }
            }
            func pause(_ seconds: Double = 0.55) async {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
            var live: CanvasWorkspaceView { CanvasAgentGroupsProbeBridge.current! }
            @MainActor func capture(_ name: String, pile: CanvasPile) {
                host.layoutSubtreeIfNeeded()
                let frame = live.pileScreenFrame(pile)
                if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?
                        .write(to: root.appendingPathComponent(name + ".png"))
                }
                samples.append(["name": name, "frame": [frame.minX, frame.minY, frame.width, frame.height],
                                "uptime": ProcessInfo.processInfo.systemUptime])
            }
            @MainActor func mouse(_ type: NSEvent.EventType, _ point: CGPoint) -> Bool {
                guard let anchor = live.inputRouter.anchorView, let currentWindow = anchor.window else { return false }
                let event = NSEvent.mouseEvent(with: type, location: anchor.convert(point, to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: currentWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                return live.inputRouter.routeForRegression(event)
            }
            await pause()
            guard CanvasAgentGroupsProbeBridge.current != nil else { fatalError("Workspace never attached") }
            canvas.isLibraryExpanded = false
            live.pan = CGSize(width: 130, height: 100)
            live.zoom = 0.75
            await pause()
            var nodes: [CanvasNode] = []
            for index in 0..<17 {
                let node = live.createNode(kind: index == 14 ? .video : .image,
                    at: CGPoint(x: 250 + index * 45, y: 210 + (index % 3) * 25),
                    parentNodeId: nil, beginEditing: false, quiet: true)!
                let image = SlotContent.SlotAttachment(name: "generated-pile.png", type: .image,
                    storagePath: root.appendingPathComponent("generated-pile.png").path)
                let saved = store.appendCanvasGeneratedAttachment(image, groupId: node.groupId, slot: node.slot)!
                canvas.updateNode(id: node.id) {
                    $0.width = 320; $0.height = 180; $0.outputAttachmentIds = [saved.id.uuidString]
                    $0.mediaLayoutAttachmentID = saved.id.uuidString
                    if index == 1 || index == 16 { $0.mediaRole = .generation }
                }
                nodes.append(canvas.node(id: node.id)!)
            }
            check(canvas.connect(from: nodes[0].id, to: nodes[1].id) == nil, "Create internal edge using production graph API")
            check(canvas.connect(from: nodes[15].id, to: nodes[16].id) == nil, "Create external edge using production graph API")
            canvas.updateNode(id: nodes[16].id) { $0.x = 1120; $0.y = 310 }
            await pause()
            canvas.selectedNodeIds = Set(nodes.prefix(16).map(\.id))
            live.createSelectionPile()
            await pause(0.85)
            let original = canvas.piles.first!
            let protectedNodes = canvas.nodes, protectedEdges = canvas.edges
            check(original.memberIDs.count == 16, "Sixteen members form one pile")
            check(live.renderedCanvasEdges.count == 1, "Internal edge hides; external edge remains")
            check(canvas.nodes.allSatisfy { abs($0.width / $0.height - 16 / 9) < 0.001 }, "Native media ratios stay 16:9")
            capture("workspace-initial", pile: original)
            let start = live.pileScreenFrame(original)
            let center = CGPoint(x: start.midX, y: start.midY)
            check(mouse(.leftMouseDown, center), "Native pointer accepts pile press")
            if case .pile(let id) = live.pointerSession?.target {
                check(id == original.id, "Pile owns the pointer")
            } else { check(false, "Pile owns the pointer") }
            for (index, delta) in [CGSize(width: 130, height: 40), CGSize(width: 220, height: 85),
                                   CGSize(width: 65, height: -10), CGSize(width: -90, height: 60)].enumerated() {
                let point = CGPoint(x: center.x + delta.width, y: center.y + delta.height)
                check(mouse(.leftMouseDragged, point), "Continuous drag \(index) reaches native router")
                await pause(0.04)
                let frame = live.pileScreenFrame(original)
                check(abs(frame.minX - start.minX - delta.width) < 0.01
                    && abs(frame.minY - start.minY - delta.height) < 0.01, "Continuous drag \(index) follows pointer")
                check(live.nodeScreenFrames[nodes[15].id] == frame, "Continuous drag \(index) projects external edge to moving pile")
                capture("workspace-drag-\(index)", pile: original)
            }
            let end = CGPoint(x: center.x - 90, y: center.y + 60)
            _ = mouse(.leftMouseUp, end)
            await pause(0.04)
            capture("workspace-release", pile: canvas.piles.first!)
            check(canvas.nodes == protectedNodes && canvas.edges == protectedEdges, "Dragging preserves members and graph")
            check(canvas.undo() != nil && canvas.piles.first == original, "Undo restores pile in one transaction")
            await pause()
            let beforeCancel = canvas.history.count
            _ = mouse(.leftMouseDown, center)
            _ = mouse(.leftMouseDragged, CGPoint(x: center.x + 100, y: center.y + 65))
            await pause(0.04)
            live.cancelCanvasPointer()
            await pause(0.04)
            check(canvas.piles.first == original && canvas.history.count == beforeCancel,
                  "Cancelled drag preserves persisted geometry and history")
            check(live.dragDelta == .zero && live.draggingIds.isEmpty && live.pileDragID == nil,
                  "Cancellation clears every pile drag state")
            capture("workspace-cancel", pile: original)
            canvas.selectedNodeIds = [original.id, nodes[16].id]
            let loose = canvas.node(id: nodes[16].id)!, history = canvas.history.cursor
            _ = mouse(.leftMouseDown, center)
            _ = mouse(.leftMouseDragged, CGPoint(x: center.x + 100, y: center.y + 40))
            await pause(0.04)
            check(live.draggingIds == [original.id, loose.id], "Mixed selection shares one drag owner")
            live.hoveredPileID = original.id
            live.controlRegionBuffer.latest?["pile-toolbar-\(original.id)"] = start
            check(live.activeControlRegions["pile-toolbar-\(original.id)"] == nil,
                  "Moving pile excludes stale hover toolbar from native hit testing")
            check(abs(live.screenFrame(of: loose).minX - (loose.x * live.zoom + live.effectivePan.width) - 100) < 0.01,
                  "Mixed ordinary node follows pile displacement")
            capture("workspace-mixed", pile: original)
            _ = mouse(.leftMouseUp, CGPoint(x: center.x + 100, y: center.y + 40))
            await pause()
            check(canvas.history.cursor == history + 1, "Mixed drag creates one history transaction")
            check(abs(canvas.node(id: loose.id)!.x - loose.x - (canvas.piles.first!.x - original.x)) < 0.01,
                  "Mixed drag commits equal world displacement")
            _ = canvas.undo()
            await pause()
            check(canvas.piles.first == original && canvas.node(id: loose.id) == loose,
                  "One undo restores both pile and ordinary node")
            canvas.selectedNodeIds = [original.id, loose.id]
            if let group = canvas.groupNodes(canvas.selectedNodeIds, name: "Pile regression group") {
                await pause()
                let bounds = live.groupHeaderFrame(group)!
                let point = CGPoint(x: bounds.midX, y: bounds.midY)
                _ = mouse(.leftMouseDown, point)
                _ = mouse(.leftMouseDragged, CGPoint(x: point.x - 65, y: point.y + 25))
                await pause(0.04)
                check(live.groupDragID == group.id && live.draggingIds.contains(original.id), "Group drag includes pile entity")
                capture("workspace-group", pile: canvas.piles.first!)
                _ = mouse(.leftMouseUp, CGPoint(x: point.x - 65, y: point.y + 25))
                await pause()
                check(canvas.piles.first!.groupID == group.id, "Group drag retains pile membership")
                _ = canvas.undo()
                _ = canvas.undo()
                await pause()
            } else { check(false, "Group containing pile can be created") }
            for (index, zoom) in [CGFloat(0.5), 1.2, 0.75].enumerated() {
                live.zoom = zoom
                live.pan = CGSize(width: 160, height: 130)
                await pause(0.04)
                capture("workspace-camera-\(index)", pile: canvas.piles.first!)
                check(live.nodeScreenFrames[nodes[15].id] == live.pileScreenFrame(canvas.piles.first!),
                      "Camera \(index) keeps graph projection synchronized")
            }
            canvas.selectedNodeIds = [original.id]
            live.pileGalleryID = original.id
            await pause(0.7)
            check(CanvasPileGalleryProbeBridge.sources[original.id]?.count == 16, "Gallery retains all sixteen source members")
            check(CanvasPileGalleryProbeBridge.grids[original.id]?.count == 16, "Gallery lays out all sixteen members")
            live.requestPileGalleryClose()
            await pause(0.8)
            check(live.pileGalleryID == nil, "Gallery returns cleanly to pile")
            live.unstackPile(canvas.piles.first!)
            await pause(0.65)
            check(canvas.piles.isEmpty && canvas.nodes.count == 17 && canvas.edges == protectedEdges,
                  "Unstack preserves all nodes and graph")
            check(canvas.undo() != nil && canvas.piles.first?.memberIDs.count == 16, "Undo unstack restores member identities")
            canvas.updateViewport(pan: live.pan, zoom: live.zoom)
            await pause()
            try! JSONSerialization.data(withJSONObject: ["passed": failures.isEmpty, "passes": passes, "failures": failures,
                "samples": samples, "input": "native AppKit events delivered to production canvas pointer owner",
                "system_mouse_validated": false, "performance_benchmark": false], options: [.prettyPrinted, .sortedKeys])
                .write(to: root.appendingPathComponent("workspace-regression.json"))
            window.close()
            app.terminate(nil)
        }
        app.run()
    }
}
