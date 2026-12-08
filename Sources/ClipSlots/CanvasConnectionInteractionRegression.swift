#if DEBUG
import SwiftUI
import AppKit
import AVFoundation
import ClipSlotsKit

extension CanvasWorkspaceView {
    @MainActor func runConnectionInteractionProbe(directory: URL) async {
        var passed = 0
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if condition { passed += 1 } else { failures.append(message) }
            NSLog("[CanvasConnection] \(condition ? "PASS" : "FAIL") \(message)")
        }
        func finish() {
            let report: [String: Any] = [
                "passed": passed, "failures": failures, "complete": true,
                "expectedCrateSubmissions": 0, "systemInputValidated": false,
                "scope": "native AppKit router, displayed port motion, live target follow, pending wire lifecycle, composer occlusion, stable paint/hit order",
                "competitorNodeMagnetThresholdsVerified": false
            ]
            try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("report.json"))
            NSApp.terminate(nil)
        }
        func settle() async { try? await Task.sleep(for: .milliseconds(360)) }
        func center(_ frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
        func screenshot(_ name: String, crop: CGRect? = nil) {
            guard let content = inputRouter.anchorView?.window?.contentView else { return }
            let capture = crop ?? content.bounds
            guard let bitmap = content.bitmapImageRepForCachingDisplay(in: capture) else { return }
            content.cacheDisplay(in: capture, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name + ".png"))
        }
        let motion = CanvasPortMotion(ticksAutomatically: false)
        let home = CGPoint(x: 500, y: 400)
        motion.update(cursor: CGPoint(x: 520, y: 412), home: home, output: true, zoom: 1, now: 10)
        check(motion.offset(at: 10) == .zero && motion.offset(at: 10.125).x > 20,
              "entry interpolates with recovered cubic overshoot rather than teleporting")
        motion.update(cursor: CGPoint(x: 530, y: 410), home: home, output: true, zoom: 1, now: 10.3)
        check(motion.offset(at: 10.3) == CGPoint(x: 30, y: 10),
              "after entry the port follows immediately without accumulating animation lag")
        motion.update(cursor: CGPoint(x: 600, y: 400), home: home, output: true, zoom: 1, now: 11)
        check(motion.offset(at: 11) == CGPoint(x: 30, y: 10)
              && motion.offset(at: 11.4) == .zero,
              "leaving recovered bounds returns from the displayed point over 400ms")
        motion.update(cursor: CGPoint(x: 512, y: 406), home: home, output: true, zoom: 1, now: 12)
        motion.update(cursor: CGPoint(x: 520, y: 414), home: CGPoint(x: 510, y: 410),
                      output: true, zoom: 2, now: 12.3)
        check(motion.offset(at: 12.3) == .zero,
              "viewport changes start a fresh hover session with no stale screen offset")
        canvas.isLibraryExpanded = false
        canvas.projectHomePresented = false
        await settle()
        gridSnapEnabled = false
        pan = CGSize(width: 100, height: 90)
        zoom = 1
        guard let source = createNode(kind: .image, at: CGPoint(x: 320, y: 320),
                                      parentNodeId: nil, beginEditing: false, quiet: true),
              let target = createNode(kind: .image, at: CGPoint(x: 840, y: 320),
                                      parentNodeId: nil, beginEditing: false, quiet: true),
              let covered = createNode(kind: .image, at: CGPoint(x: 410, y: 660),
                                       parentNodeId: nil, beginEditing: false, quiet: true) else {
            check(false, "isolated connection fixture creates its three nodes"); finish(); return
        }
        for node in [source, target, covered] {
            canvas.updateNode(id: node.id) {
                $0.width = 220; $0.height = 160; $0.mediaRole = .generation
                $0.x = node.id == target.id ? 840 : 320
                $0.y = node.id == covered.id ? 660 : 200
            }
        }
        canvas.select(id: source.id, additive: false)
        inputRouter.cursorPoint = center(screenFrame(of: canvas.node(id: source.id)!))
        hoverHoldNodeId = nil
        await settle()
        guard let anchor = inputRouter.anchorView, let window = anchor.window else {
            check(false, "connection canvas has a mounted native input anchor"); finish(); return
        }
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, flags: NSEvent.ModifierFlags = []) -> Bool {
            guard let event = NSEvent.mouseEvent(with: type, location: anchor.convert(point, to: nil),
                modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                clickCount: 1, pressure: 1) else { return false }
            return inputRouter.routeForRegression(event)
        }

        guard let port = outputPortPoint else {
            check(false, "selected connection fixture exposes its output port"); finish(); return
        }
        let original = canvas.node(id: source.id)!.frame
        let end = CGPoint(x: 1170, y: 660)
        check(mouse(.leftMouseDown, port) && pointerSession?.linkPortPoint != nil && linkDrag == nil,
              "press owns the source and waits for connection threshold")
        var continuous = true
        for index in 1...80 {
            let amount = CGFloat(index) / 80
            let point = CGPoint(x: port.x + (end.x - port.x) * amount,
                                y: port.y + (end.y - port.y) * amount)
            if index == 40 { inputRouter.anchorView = nil }
            continuous = mouse(.leftMouseDragged, point, flags: index.isMultiple(of: 2) ? .shift : [])
                && linkDrag?.fromNodeId == source.id && continuous
            if index == 40 { inputRouter.anchorView = anchor }
        }
        check(continuous, "80 continuous moves retain the same connection owner")
        let before = canvas.nodes.count
        check(mouse(.leftMouseUp, end) && addMenu?.parentNodeId == source.id && linkDrag == nil,
              "blank release removes the live wire and opens the create menu")
        check(canvas.nodes.count == before && canvas.edges.isEmpty,
              "pending preview never adds a persisted node or edge")
        await settle()
        screenshot("connection-pending-menu")
        if let request = addMenu {
            handleAddNode(.image, request: request)
            await menuCreationTask?.value
            await settle()
            let children = canvas.nodes.filter { ![source.id, target.id, covered.id].contains($0.id) }
            check(children.count == 1 && canvas.edges.count == 1
                  && canvas.edges.first?.fromNodeId == source.id
                  && canvas.edges.first?.toNodeId == children.first?.id,
                  "choosing a node commits exactly one real edge")
        } else { check(false, "pending menu exists for selection") }
        check(canvas.node(id: source.id)?.frame == original, "connection never moves the source")

        canvas.select(id: source.id, additive: false)
        hoverHoldNodeId = nil
        inputRouter.cursorPoint = center(screenFrame(of: canvas.node(id: source.id)!))
        await settle()
        if let port = outputPortPoint {
            let body = center(screenFrame(of: canvas.node(id: target.id)!))
            _ = mouse(.leftMouseDown, port)
            // Coalesced events can deliver a release without a final drag.
            _ = mouse(.leftMouseUp, body)
            check(canvas.edges.contains { $0.fromNodeId == source.id && $0.toNodeId == target.id },
                  "far release without a final drag still connects the intended node")
            let count = canvas.edges.count
            canvas.select(id: source.id, additive: false)
            hoverHoldNodeId = nil
            inputRouter.cursorPoint = center(screenFrame(of: canvas.node(id: source.id)!))
            await settle()
            _ = mouse(.leftMouseDown, outputPortPoint ?? port)
            _ = mouse(.leftMouseDragged, body)
            _ = mouse(.leftMouseUp, body)
            check(canvas.edges.count == count && addMenu?.parentNodeId == source.id,
                  "duplicate body offers a new node without mutating the graph")
            addMenu = nil
            _ = mouse(.leftMouseDown, port)
            _ = mouse(.leftMouseDragged, end)
            cancelCanvasPointer()
            _ = mouse(.leftMouseUp, end)
            check(linkDrag == nil && addMenu == nil && pointerSession == nil && canvas.edges.count == count,
                  "cancel followed by release cannot create a ghost connection")
        } else { check(false, "source port remains available after creating a child") }

        // Put an unselected node inside the selected node's generation form.
        canvas.select(id: source.id, additive: false)
        inputRouter.cursorPoint = center(screenFrame(of: canvas.node(id: source.id)!))
        hoverHoldNodeId = nil
        await settle()
        if let form = composerFrame {
            let point = CGPoint(x: form.midX, y: form.midY)
            let world = CanvasGeometry.canvasPoint(screen: point, pan: effectivePan, zoom: zoom)
            canvas.updateNode(id: covered.id) {
                $0.x = world.x - 110; $0.y = world.y - 80
            }
            await settle()
            check(nodeBody(at: point)?.id == covered.id && composerContains(point),
                  "generation form covers the adjacent card")
            check(inputRouter.canFocusEditorAt?(point) == true && !isCanvasSurface(at: point),
                  "visible editor owns focus and excludes canvas presses")
            screenshot("connection-adjacent-over-form")
            let origin = canvas.node(id: covered.id)!.frame
            check(!mouse(.leftMouseDown, point), "canvas yields a press to the foreground form")
            let moved = CGPoint(x: point.x + 160, y: point.y + 80)
            _ = mouse(.leftMouseDragged, moved)
            _ = mouse(.leftMouseUp, moved)
            check(canvas.node(id: covered.id)?.frame == origin && pointerSession == nil && draggingNodeId == nil
                  && canvas.selectedNodeIds == [source.id],
                  "dragging over the form never moves or selects an underlying card")
        } else { check(false, "selected source has a generation form") }
        // The foreground form now correctly acquires editor focus. Finish that
        // scenario before testing exposed node ports, which hide while editing.
        endInlineEditing()

        let sourceNow = canvas.node(id: source.id)!
        canvas.updateNode(id: target.id) {
            $0.x = sourceNow.x; $0.y = sourceNow.y
            $0.width = sourceNow.width; $0.height = sourceNow.height
        }
        canvas.select(id: source.id, additive: false)
        let overlap = center(screenFrame(of: sourceNow))
        check(nodeBody(at: overlap)?.id == source.id,
              "selected front card and body hit agree despite document order")
        canvas.select(id: target.id, additive: false)
        check(nodeBody(at: overlap)?.id == target.id,
              "changing selection changes paint and hit order together")
        screenshot("connection-overlap-selection")

        // Overlapping input hover bounds must choose the closer anchor, not
        // whichever moving glyph happened to collapse its distance to zero.
        canvas.updateNode(id: source.id) { $0.x = 200; $0.y = 200 }
        canvas.updateNode(id: target.id) { $0.x = 820; $0.y = 200 }
        canvas.updateNode(id: covered.id) { $0.x = 860; $0.y = 220 }
        canvas.select(id: source.id, additive: false)
        hoverHoldNodeId = nil
        portMotions = CanvasPortMotions()
        await settle()
        // Native onFocus is delivered asynchronously after the form press.
        // Drain it and finish the actual responder before this independent case.
        endInlineEditing()
        await settle()
        check(editingNodeId == nil && composingNodeId == nil,
              "previous composer editing ends before the exposed port scenario")
        NSLog("[PortResetProbe] container=%@ opacity=%@ point=%@ static=%@ editor=%@ composing=%@ interaction=%@ menu=%@ dragging=%@ inputs=%@",
              String(describing: ObjectIdentifier(portMotions)),
              String(portMotions.motion(nodeID: source.id, output: true).opacity()),
              String(describing: outputPortPoint), staticPortNodes.map(\.id).description,
              editingNodeId ?? "", composingNodeId ?? "", interactionNode?.id ?? "",
              String(addMenu != nil), draggingNodeId ?? "", inputFilesNodeId ?? "")
        if let current = canvas.node(id: source.id) {
            let home = outputPortHome(of: current), point = portPoint(of: current, output: true)
            NSLog("[PortResetProbe] home=%@ homeExposed=%@ presentationExposed=%@ blockers=%@",
                  NSStringFromPoint(home), String(portIsExposed(home, nodeId: source.id)),
                  String(portIsExposed(point, nodeId: source.id)),
                  activeControlRegions.filter { $0.value.intersects(CGRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32)) }.description)
        }
        let targetHome = inputPortHome(of: canvas.node(id: target.id)!)
        let sharedBounds = CGPoint(x: targetHome.x + 10, y: targetHome.y + 8)
        // Remove the pre-existing source -> target edge for this valid target.
        for edge in canvas.edges.filter({ $0.fromNodeId == source.id && $0.toNodeId == target.id }) {
            _ = canvas.disconnect(edgeId: edge.id)
        }
        check(linkTarget(at: sharedBounds, from: source.id) == target.id,
              "overlapping input capture regions pick the closest actual anchor")
        if let port = outputPortPoint {
            let pressOwned = mouse(.leftMouseDown, port)
            NSLog("[PortResetProbe] press=%@ target=%@ opacity=%@",
                  String(pressOwned), String(describing: pointerSession?.target),
                  String(portMotions.motion(nodeID: source.id, output: true).opacity()))
            _ = mouse(.leftMouseDragged, targetHome)
            await settle()
            let farther = CGPoint(x: targetHome.x + 18, y: targetHome.y + 12)
            _ = mouse(.leftMouseDragged, farther)
            // Inner reveal lasts 300ms independently of the outer 250ms
            // magnet. Sample after both have settled.
            try? await Task.sleep(for: .milliseconds(360))
            NSLog("[PortResetProbe] actual=%@ expected=%@ hover=%@ target=%@",
                  NSStringFromPoint(inputPortPoint(of: canvas.node(id: target.id)!)),
                  NSStringFromPoint(farther), hoverHoldNodeId ?? "nil", linkDrag?.targetNodeId ?? "nil")
            check(inputPortPoint(of: canvas.node(id: target.id)!) == farther,
                  "input presentation follows live drag events after prior hover")
            check(outputPortPoint == pointerSession?.linkPortPoint && linkDrag?.fromNodeId == source.id,
                  "following target input leaves the source glyph and owner frozen")
            _ = mouse(.leftMouseUp, farther)
            check(canvas.edges.contains { $0.fromNodeId == source.id && $0.toNodeId == target.id },
                  "release at the displayed target connects exactly that target")
        } else { check(false, "live input follow has an available source") }

        canvas.select(id: source.id, additive: false)
        hoverHoldNodeId = nil
        portMotions = CanvasPortMotions()
        await settle()
        let frame = screenFrame(of: canvas.node(id: source.id)!)
        let edgePoint = CGPoint(x: frame.maxX - 1, y: frame.midY)
        _ = mouse(.leftMouseDown, edgePoint)
        if case .node(let id, _) = pointerSession?.target {
            check(id == source.id && linkDrag == nil, "card edge press keeps node dragging rather than acquiring a hidden link")
        } else { check(false, "card edge press keeps node dragging rather than acquiring a hidden link") }
        _ = mouse(.leftMouseUp, edgePoint)
        let sourceHome = outputPortHome(of: canvas.node(id: source.id)!)
        let under = CanvasGeometry.canvasPoint(screen: sourceHome, pan: effectivePan, zoom: zoom)
        canvas.updateNode(id: covered.id) { $0.x = under.x - 20; $0.y = under.y - 80 }
        hoverHoldNodeId = source.id
        await settle()
        check(portIsExposed(sourceHome, nodeId: source.id) && outputPortPoint == sourceHome,
              "selected source port stays visible over a lower adjacent card")
        check(resolvedHoverHold(at: sourceHome) == source.id,
              "hover over the visible overlapping glyph retains its source")
        _ = mouse(.leftMouseDown, sourceHome)
        check(pointerSession?.linkPortPoint == sourceHome && linkDrag == nil,
              "visible front glyph captures its displayed owner before drag")
        cancelCanvasPointer()
        _ = mouse(.leftMouseUp, sourceHome)
        check(linkDrag == nil && addMenu == nil,
              "cancelling an overlapping front port leaves no pending connection")
        let adjacentBody = center(screenFrame(of: canvas.node(id: covered.id)!))
        check(resolvedHoverHold(at: adjacentBody) == covered.id,
              "outside the glyph the adjacent body remains directly reachable")
        _ = mouse(.leftMouseDown, adjacentBody)
        if case .node(let id, _) = pointerSession?.target {
            check(id == covered.id && linkDrag == nil, "adjacent body owns its first press beside a front glyph")
        } else { check(false, "adjacent body owns its first press beside a front glyph") }
        check(!portIsExposed(sourceHome, nodeId: source.id),
              "selecting the adjacent card covers a lower source port")
        let adjacentEnd = CGPoint(x: adjacentBody.x + 100, y: adjacentBody.y + 40)
        _ = mouse(.leftMouseDragged, adjacentEnd)
        check(draggingNodeId == covered.id, "adjacent body drag does not change to a link")
        _ = mouse(.leftMouseUp, adjacentEnd)

        for scale in [CGFloat(0.25), 0.65, 1, 2, 4] {
            let moving = CGRect(x: 0, y: 0, width: 100, height: 100)
            let stationary = CGRect(x: 250, y: 0, width: 100, height: 100)
            let acquired = CanvasMagnetGeometry.resolve(moving: [moving], stationary: [stationary],
                proposed: CGSize(width: 150 + 5 / scale, height: 0), zoom: scale, grid: false)
            let held = CanvasMagnetGeometry.resolve(moving: [moving], stationary: [stationary],
                proposed: CGSize(width: 150 + 11 / scale, height: 0), zoom: scale, grid: false, state: acquired.state)
            let released = CanvasMagnetGeometry.resolve(moving: [moving], stationary: [stationary],
                proposed: CGSize(width: 150 + 16 / scale, height: 0), zoom: scale, grid: false, state: held.state)
            check(abs(acquired.delta.width - 150) < 0.001 && acquired.state.x != nil,
                  "alignment acquires at a constant screen distance \(scale)x")
            check(abs(held.delta.width - 150) < 0.001 && held.state.x?.guide == acquired.state.x?.guide,
                  "alignment retains the actual x guide independently \(scale)x")
            check(abs(released.delta.width - 150) > 0.001,
                  "alignment releases beyond the hold distance \(scale)x")
            let home = CGPoint(x: 500, y: 400)
            let inward = CGPoint(x: home.x - 23 * scale, y: home.y + 12 * scale)
            let outside = CGPoint(x: home.x - 25 * scale, y: home.y)
            check(CanvasPortInteractionGeometry.point(cursor: inward, home: home, output: true, zoom: scale) == inward,
                  "output handle follows inward cursor within recovered bounds \(scale)x")
            check(CanvasPortInteractionGeometry.point(cursor: outside, home: home, output: true, zoom: scale) == home,
                  "output handle returns home outside recovered bounds \(scale)x")
        }
        let first = CGRect(x: 20, y: 0, width: 100, height: 100)
        let leftmost = CGRect(x: -100, y: 0, width: 100, height: 100)
        let multi = CanvasMagnetGeometry.resolve(moving: [first, leftmost], stationary: [],
            proposed: CGSize(width: 2, height: 0), zoom: 1, grid: true)
        check(multi.delta.width == -5, "multi-grid correction uses first dragged item rather than union minimum")
        let negative = CanvasMagnetGeometry.resolve(moving: [CGRect(x: -7.5, y: 0, width: 10, height: 10)],
            stationary: [], proposed: .zero, zoom: 1, grid: true)
        check(negative.delta.width == 7.5, "grid reproduces JavaScript negative half-cell rounding")

        canvas.clearSelection()
        canvas.removeNodes(ids: Set(canvas.nodes.map(\.id)))
        portMotions = CanvasPortMotions()
        if let text = createNode(kind: .text, at: CGPoint(x: 310, y: 210),
                                 parentNodeId: nil, beginEditing: false, quiet: true) {
            canvas.updateNode(id: text.id) { $0.x = 110; $0.y = 280; $0.width = 210; $0.height = 156 }
            _ = store.writeCanvasSlotText(groupId: text.groupId, slot: text.slot, text: "A short narration for the canvas.")
            let origin = canvas.node(id: text.id)!
            for (kind, file) in [(CanvasNodeKind.image, "fixture.png"), (.video, "fixture.mp4"), (.audio, "tone.wav")] {
                guard let upload = createNode(kind: kind, at: CGPoint(x: 710, y: 370),
                    parentNodeId: nil, beginEditing: false, quiet: true) else {
                    check(false, "legacy \(kind) fixture exists"); continue
                }
                canvas.updateNode(id: upload.id) {
                    $0.x = 620; $0.y = 215; $0.width = 220; $0.height = 160; $0.mediaRole = .source
                    if kind == .audio {
                        var config = CanvasToolConfiguration()
                        config.audioSource = true
                        $0.tools = config
                    }
                }
                let target = canvas.node(id: upload.id)!
                let body = center(screenFrame(of: target))
                canvas.select(id: text.id, additive: false)
                hoverHoldNodeId = nil
                portMotions = CanvasPortMotions()
                inputRouter.cursorPoint = outputPortHome(of: origin)
                await settle()
                if kind != .audio {
                    check(canvasOverlayContains(body) && target.isMediaSource,
                          "ordinary \(kind) click still reaches an unconnected upload control")
                }
                let handle = outputPortPoint ?? outputPortHome(of: origin)
                _ = mouse(.leftMouseDown, handle)
                _ = mouse(.leftMouseDragged, body)
                await settle()
                check(linkDrag?.targetNodeId == target.id && visiblePortIDs(output: false).contains(target.id) &&
                      isTextMediaDrag(from: origin.id, toward: target, reverse: false) &&
                      connectionAppearance(for: target, aimedNodeID: linkAppearanceTargetID) == .valid(reverse: false),
                      "text can land on \(kind) and show its input port and the shared sweep")
                screenshot("text-\(kind)-snap")
                var attachment = SlotContent.SlotAttachment(name: file, type: kind == .image ? .image : .file)
                attachment.storagePath = directory.appendingPathComponent(file).path
                let storedOriginal = store.appendCanvasGeneratedAttachment(attachment, groupId: target.groupId, slot: target.slot)
                _ = mouse(.leftMouseUp, body)
                await settle()
                let edges = canvas.edges.filter { $0.fromNodeId == origin.id && $0.toNodeId == target.id }
                let promoted = canvas.node(id: target.id)
                check(edges.count == 1 && edges.first?.id == canvas.selectedEdgeId &&
                      edges.first?.purpose == .generationInput &&
                      (kind == .audio ? promoted?.hasToolComposer == true : promoted?.canGenerate == true) &&
                      composerNode?.id == target.id && composerFrame != nil,
                      "\(kind) release commits one wire and opens its generator while keeping the wire selected")
                let stored = store.canvasSlotAttachments(groupId: target.groupId, slot: target.slot)
                check(storedOriginal != nil && stored.map(\.id) == storedOriginal.map { [$0.id] } &&
                      (kind == .audio || promoted.flatMap {
                    CanvasMediaPick.primary(node: $0, attachments: stored)
                }?.name == file), "\(kind) keeps its original attachment available after promotion")
                screenshot("text-\(kind)-connected")
                if kind == .audio {
                    await runAudioComposerConnectionProbe(node: target, directory: directory,
                                                         mouse: { _ = mouse($0, $1) }, check: check)
                    let oldAppearance = NSApp.appearance
                    let oldPreference = UserDefaults.standard.object(forKey: AppearanceDefaults.key)
                    UserDefaults.standard.set("light", forKey: AppearanceDefaults.key)
                    NSApp.appearance = NSAppearance(named: .aqua)
                    await settle()
                    screenshot("audio-composer-light")
                    UserDefaults.standard.set(oldPreference, forKey: AppearanceDefaults.key)
                    NSApp.appearance = oldAppearance
                }
                canvas.removeNodes(ids: [target.id])
                await settle()
            }
        } else { check(false, "shared text fixture is available") }

        canvas.removeNodes(ids: Set(canvas.nodes.map(\.id)))
        for kind in [CanvasNodeKind.image, .video, .audio] {
            let request = AddNodeRequest(screenPoint: CGPoint(x: 650, y: 350), canvasPoint: CGPoint(x: 550, y: 260),
                                         parentNodeId: nil)
            await createNodeFromMenu(kind: kind, request: request)
            guard let node = canvas.nodes.first, node.kind == kind else {
                check(false, "the menu creates \(kind)"); continue
            }
            await settle()
            check(composerNode?.id == node.id && composerFrame != nil, "the menu opens the \(kind) composer immediately")
            canvas.clearSelection()
            await settle()
            let body = center(screenFrame(of: node))
            _ = mouse(.leftMouseDown, body)
            _ = mouse(.leftMouseUp, body)
            await settle()
            check(canvas.soleSelectedNode?.id == node.id && composerFrame != nil,
                  "one click reopens the \(kind) composer")
            _ = canvas.undo()
            check(canvas.nodes.isEmpty, "one undo removes the new \(kind) node and its defaults")
            if !canvas.nodes.isEmpty { canvas.removeNodes(ids: Set(canvas.nodes.map(\.id))) }
        }
        canvas.isLibraryExpanded = true
        await settle()
        zoom = 0.25
        pan = CGSize(width: 340, height: 160)
        let world = CanvasGeometry.canvasPoint(screen: CGPoint(x: libraryRect.maxX + 100, y: 220),
                                              pan: effectivePan, zoom: zoom)
        if let prompt = createNode(kind: .text, at: world, parentNodeId: nil, beginEditing: false, quiet: true),
           let audio = createNode(kind: .audio, at: world, parentNodeId: nil, beginEditing: false, quiet: true) {
            canvas.updateNode(id: prompt.id) { $0.x = world.x; $0.y = world.y; $0.width = 240; $0.height = 220 }
            // Keep the destination above the source's prompt editor, which
            // correctly owns the pointer wherever it covers the canvas.
            canvas.updateNode(id: audio.id) { $0.x = world.x + 960; $0.y = world.y - 110; $0.width = 444; $0.height = 250 }
            let source = canvas.node(id: prompt.id)!, target = canvas.node(id: audio.id)!
            canvas.select(id: source.id, additive: false)
            inputRouter.cursorPoint = outputPortHome(of: source)
            hoverHoldNodeId = nil
            portMotions = CanvasPortMotions()
            await settle()
            let start = outputPortPoint ?? outputPortHome(of: source)
            let frame = screenFrame(of: target)
            let near = CGPoint(x: frame.minX - 12, y: frame.midY)
            _ = mouse(.leftMouseDown, start)
            let openSpace = CGPoint(x: frame.minX - 65, y: frame.midY + 10)
            _ = mouse(.leftMouseDragged, openSpace)
            let free = linkDrag
            check(free?.targetNodeId == nil && free.map { linkDragPreviewEndpoint($0) } == openSpace,
                  "the wire follows the pointer before a target is acquired")
            _ = mouse(.leftMouseDragged, near)
            await settle()
            check(linkDrag?.targetNodeId == target.id, "zoomed-out audio accepts a drop beside its input with assets open")
            let upper = CGPoint(x: frame.midX, y: frame.minY + 12)
            let lower = CGPoint(x: frame.midX, y: frame.maxY - 12)
            let input = CanvasEdgeGeometry.connectionAnchor(of: frame, output: false, zoom: zoom)
            _ = mouse(.leftMouseDragged, upper)
            await settle()
            check(linkDrag?.targetNodeId == target.id &&
                  connectionAppearance(for: target, aimedNodeID: linkAppearanceTargetID) == .valid(reverse: false) &&
                  visiblePortIDs(output: false).contains(target.id), "the audio card gains the shared sweep while its input stays visible")
            check(linkDrag.map { linkDragPreviewEndpoint($0) } == input && linkDrag?.cursor == upper,
                  "acquiring audio immediately snaps the preview while keeping the pointer independent")
            screenshot("audio-pointer-upper")
            _ = mouse(.leftMouseDragged, lower)
            await settle()
            check(linkDrag.map { linkDragPreviewEndpoint($0) } == input && linkDrag?.cursor == lower,
                  "moving inside the acquired audio card keeps the original snapped endpoint")
            screenshot("audio-pointer-lower")
            var sweepCrop: CGRect?
            if let content = anchor.window?.contentView {
                let region = CGRect(x: frame.minX - 72, y: frame.minY - 24, width: frame.width + 102, height: frame.height + 52)
                let capture = content.convert(region, from: anchor).integral.intersection(content.bounds)
                sweepCrop = capture
                func normalized(_ point: CGPoint) -> CGPoint {
                    let converted = content.convert(point, from: anchor)
                    return CGPoint(x: (converted.x - capture.minX) / capture.width,
                                   y: (content.isFlipped ? converted.y - capture.minY : capture.maxY - converted.y) / capture.height)
                }
                let start = normalized(frame.origin)
                let end = normalized(CGPoint(x: frame.maxX, y: frame.maxY))
                let sample = normalized(CGPoint(x: frame.minX - 22, y: frame.midY))
                let row: [String: Double] = ["x": sample.x, "y": sample.y, "left": start.x, "top": start.y,
                                             "right": end.x, "bottom": end.y]
                try? JSONEncoder().encode(row).write(to: directory.appendingPathComponent("audio-pointer-sample.json"))
            }
            // Keep the pointer still throughout one sweep; record the actual
            // window at known intervals rather than checking a view's state alone.
            for phase in 0..<12 {
                screenshot(String(format: "audio-sweep-%02d", phase), crop: sweepCrop)
                try? await Task.sleep(for: .milliseconds(115))
            }
            _ = mouse(.leftMouseUp, lower)
            await settle()
            check(canvas.edges.contains { $0.fromNodeId == source.id && $0.toNodeId == target.id } &&
                  composerNode?.id == target.id && (composerFrame?.minX ?? 0) > libraryRect.maxX,
                  "audio connection commits and opens its composer beside the asset pane")
            screenshot("audio-sweep-released", crop: sweepCrop)
            screenshot("audio-zoomed-out-connected")
            check(connectionAppearance(for: target, aimedNodeID: linkAppearanceTargetID) == .idle,
                  "releasing the pointer clears the target sweep without affecting the committed wire")
            canvas.select(id: source.id, additive: false)
            inputRouter.cursorPoint = outputPortHome(of: source)
            hoverHoldNodeId = nil
            portMotions = CanvasPortMotions()
            await settle()
            let blank = CGPoint(x: min(viewSize.width - 75, frame.maxX + 235), y: frame.maxY + 126)
            _ = mouse(.leftMouseDown, outputPortPoint ?? outputPortHome(of: source))
            _ = mouse(.leftMouseDragged, blank)
            _ = mouse(.leftMouseUp, blank)
            await settle()
            check(linkDrag == nil && addMenu?.parentNodeId == source.id && canvas.edges.count == 1,
                  "empty drop clears the wire, opens the referenced create menu and keeps existing edges")
            screenshot("audio-empty-drop")
        } else { check(false, "zoomed-out audio fixtures were created") }
        finish()
    }

    @MainActor private func runAudioComposerConnectionProbe(
        node: CanvasNode, directory: URL, mouse: (NSEvent.EventType, CGPoint) -> Void,
        check: (Bool, String) -> Void
    ) async {
        guard let content = inputRouter.anchorView?.window?.contentView else { check(false, "audio composer window"); return }
        NativeAccessibilityProbe.enable()
        func element(_ id: String) -> AnyObject? {
            for window in NSApp.windows where window.isVisible {
                if let root = window.contentView, let match = NativeAccessibilityProbe.elements(root)
                    .first(where: { $0.accessibilityIdentifier?() == id }) { return match }
            }
            return NativeAccessibilityProbe.elements(content).first { $0.accessibilityIdentifier?() == id }
        }
        func press(_ id: String) async -> Bool {
            let pressed = element(id)?.accessibilityPerformPress?() == true
            try? await Task.sleep(for: .milliseconds(250))
            return pressed
        }
        for scene in [CanvasAudioConfiguration.Scene.music, .sound, .voiceDesign, .speech] {
            check(await press("canvas-audio-mode-\(scene.rawValue)") && canvas.node(id: node.id)?.tools?.audio.scene == scene,
                  "the mounted audio composer switches to \(scene.rawValue)")
        }
        check(element("canvas-audio-model") != nil && element("tool-cloud-settings") != nil,
              "audio model and advanced settings are visible")
        if await press("canvas-audio-parameter-language") {
            check(await press("canvas-audio-language-choice-1") && canvas.node(id: node.id)?.tools?.audio.language == "en-US",
                  "the language card selects a real narration locale")
        } else { check(false, "the speech language card opens") }
        if await press("canvas-audio-parameter-expression") {
            let chosen = await press("canvas-audio-expression-choice-1")
            let audio = canvas.node(id: node.id)?.tools?.audio
            check(chosen && audio?.expression == "deep" && audio?.pitch == 0.74 && audio?.rate == 0.45,
                  "expression card changes the narration pitch and rate")
        } else { check(false, "the expression card opens") }
        if await press("canvas-audio-pick-reference"), audioReferenceTarget == node.id {
            let blank = CGPoint(x: 1050, y: 220)
            mouse(.leftMouseDown, blank); mouse(.leftMouseUp, blank)
            check(audioReferenceTarget == nil, "clicking empty canvas exits audio reference selection")
        } else { check(false, "audio composer enters reference selection") }
        if let reference = createNode(kind: .text, at: CGPoint(x: 270, y: 105), parentNodeId: nil,
                                      beginEditing: false, quiet: true) {
            canvas.updateNode(id: reference.id) { $0.x = 150; $0.y = 45; $0.width = 200; $0.height = 105 }
            canvas.select(id: node.id, additive: false)
            try? await Task.sleep(for: .milliseconds(350))
            let armed = await press("canvas-audio-pick-reference") && audioReferenceTarget == node.id
            let frame = screenFrame(of: canvas.node(id: reference.id)!)
            let body = CGPoint(x: frame.midX, y: frame.midY)
            mouse(.leftMouseDown, body); mouse(.leftMouseUp, body)
            check(armed && audioReferenceTarget == nil &&
                  canvas.incomingEdges(of: node.id).contains { $0.fromNodeId == reference.id },
                  "pick on canvas adds a real text reference and returns to the audio composer")
            canvas.removeNodes(ids: [reference.id])
        } else { check(false, "audio reference fixture") }
        try? await Task.sleep(for: .milliseconds(350))
        let original = store.canvasSlotAttachments(groupId: node.groupId, slot: node.slot)
        let session = CanvasToolWindows.shared.session(node: node, canvas: canvas, store: store, attachments: original)
        let originalIDs = Set(store.canvasSlotAttachments(groupId: node.groupId, slot: node.slot).map(\.id))
        var generated = false
        if let window = content.window, let stage = inputRouter.anchorView, let composerFrame {
            let position = element("tool-generate")?.accessibilityFrame?()
            let point = if let position, !position.isEmpty {
                window.convertPoint(fromScreen: CGPoint(x: position.midX, y: position.midY))
            } else {
                stage.convert(CGPoint(x: composerFrame.maxX - 24, y: composerFrame.maxY - 24), to: nil)
            }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1) {
                    window.sendEvent(event)
                    generated = true
                }
            }
        }
        for _ in 0..<45 where canvas.node(id: node.id)?.tools?.resourceAttachmentID == nil {
            try? await Task.sleep(for: .milliseconds(150))
        }
        let outputID = canvas.node(id: node.id)?.tools?.resourceAttachmentID
        let outputs = store.canvasSlotAttachments(groupId: node.groupId, slot: node.slot)
        NSLog("[CanvasConnectionAudio] clicked=%d busy=%d promptLength=%d audioMode=%@ hasResource=%d attachments=%d message=%@",
              generated ? 1 : 0, session.busy ? 1 : 0, session.effectivePrompt("").count,
              session.configuration.audio.scene.rawValue, outputID == nil ? 0 : 1, outputs.count, session.message)
        check(generated && outputID != nil && outputs.contains {
            !originalIDs.contains($0.id) && $0.id.uuidString == outputID && $0.canvasLocalURL != nil
        } && originalIDs.isSubset(of: Set(outputs.map(\.id))),
              "the composer generates from the connected text and saves playable audio beside the original")
        for rate in [24000, 48000] {
            var speech = CanvasAudioConfiguration()
            speech.scene = .speech
            speech.language = "en-US"
            speech.sampleRate = rate
            speech.text = "ClipFlow audio sample rate check."
            do {
                let url = directory.appendingPathComponent("speech-\(rate).wav")
                _ = try await CanvasSpeechExporter().export(speech, to: url)
                let audio = try AVAudioFile(forReading: url)
                check(audio.fileFormat.sampleRate == Double(rate) && audio.length > 0,
                      "on-device narration exports real \(rate) Hz audio")
            } catch { check(false, "on-device narration at \(rate) Hz: \(error.localizedDescription)") }
        }
    }
}
#endif
