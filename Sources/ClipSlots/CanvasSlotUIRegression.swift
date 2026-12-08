#if DEBUG
import AppKit
import SwiftUI
import ClipSlotsKit

extension CanvasWorkspaceView {
    @MainActor
    func runSlotUIProbe(directory: URL) async {
        var live: CanvasWorkspaceView { CanvasAgentGroupsProbeBridge.current ?? self }
        var passed = 0
        var failures: [String] = []
        let runMedia = ProcessInfo.processInfo.environment["CLIPSLOTS_SLOT_MEDIA_PROBE"] == "1"
        var geometry: [String: [Double]] = [:]
        func check(_ condition: Bool, _ title: String) {
            if condition { passed += 1 } else { failures.append(title) }
            NSLog("[SlotUI] \(condition ? "PASS" : "FAIL") \(title)")
        }
        func settle() async { try? await Task.sleep(for: .seconds(0.3)) }
        func report() {
            let value: [String: Any] = ["passed": passed, "failures": failures, "complete": true,
                "input": "native AppKit mouse events and mounted canvas control regions",
                "expectedCrateSubmissions": runMedia ? 2 : 0, "geometry": geometry]
            try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("report.json"))
        }
        func descendants(_ object: AnyObject) -> [AnyObject] {
            var result: [AnyObject] = [], pending = [object]
            var seen: Set<ObjectIdentifier> = []
            while let current = pending.popLast() {
                guard seen.insert(ObjectIdentifier(current)).inserted else { continue }
                result.append(current)
                pending += (current.accessibilityChildren?() ?? []).map { $0 as AnyObject }
                pending += (current as? NSView)?.subviews ?? []
            }
            return result
        }
        func send(_ event: NSEvent, to window: NSWindow) {
            // Invoke the same monitor routing, then hand unclaimed events to
            // AppKit. The system queue can drop injected fixture clicks on an
            // inactive display even while its window is key.
            if !live.inputRouter.routeForRegression(event) { window.sendEvent(event) }
        }
        func click(_ identifier: String) async -> Bool {
            for window in NSApp.windows where window.isVisible {
                guard let content = window.contentView,
                      let item = descendants(content).first(where: {
                          ($0.accessibilityIdentifier?() ?? "") == identifier
                      }), let frame = item.accessibilityFrame?(),
                      frame.width > 0, frame.height > 0 else { continue }
                let point = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
                window.makeKeyAndOrderFront(nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { return false }
                    send(event, to: window)
                }
                await settle()
                return true
            }
            return false
        }
        func capture(_ name: String) {
            guard let content = live.inputRouter.anchorView?.window?.contentView,
                  let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?
                .write(to: directory.appendingPathComponent(name + ".png"))
        }
        func closeInputs() async {
            live.inputFilesNodeId = nil
            await settle()
        }
        func centerFixture(_ node: CanvasNode) async {
            pan = CGSize(width: max(0, (viewSize.width - node.width) / 2) - node.x,
                         height: max(95, (viewSize.height - node.height) / 2 - 35) - node.y)
            await settle()
        }
        func movePointer(to point: CGPoint) async {
            guard let view = live.inputRouter.anchorView, let window = view.window,
                  let event = NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(point, to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                    clickCount: 0, pressure: 0) else { return }
            window.acceptsMouseMovedEvents = true
            send(event, to: window)
            await settle()
        }

        NativeAccessibilityProbe.enable()
        check(NSImage(systemSymbolName: "tray", accessibilityDescription: nil) != nil,
              "native slot media glyph is available on this macOS version")
        canvas.projectHomePresented = false
        canvas.isLibraryExpanded = false
        await settle()
        pan = CGSize(width: 80, height: 100)
        zoom = 1
        guard let empty = createNode(kind: .slot, at: CGPoint(x: 200, y: 250), parentNodeId: nil,
                                    beginEditing: false, quiet: true),
              let textSlot = createNode(kind: .slot, at: CGPoint(x: 520, y: 250), parentNodeId: nil,
                                       beginEditing: false, quiet: true),
              let files = createNode(kind: .slot, at: CGPoint(x: 840, y: 250), parentNodeId: nil,
                                    beginEditing: false, quiet: true) else {
            check(false, "create isolated slot fixtures"); report(); NSApp.terminate(nil); return
        }
        let body = "清晨的光线透过窗户，落在木质桌面上。\n画面保持自然、简洁，呈现柔和的明暗层次。\n镜头缓慢推进，突出材质和细节。"
        commitEdit(textSlot, text: body)
        commitEdit(files, text: "根据参考文案，整理画面构图与镜头节奏。")
        let reference = SlotContent.SlotAttachment(name: "参考文案.md", type: .file,
            data: Data("# 画面参考\n自然光、木质桌面、缓慢推进。".utf8))
        check(store.writeCanvasSlotAttachments(groupId: files.groupId, slot: files.slot, attachments: [reference]),
              "add minimal reference file through the actual slot store")
        canvas.clearSelection()
        hoverHoldNodeId = nil
        await settle()
        let videoSize = CanvasNodeSizing.initialSize(for: .video)
        check([empty, textSlot, files].allSatisfy { $0.frame.size == videoSize },
              "all new slots use the same 16:9 dimensions as a video node")

        for theme in ["light", "dark"] {
            await centerFixture(empty)
            canvas.select(id: empty.id, additive: false)
            hoverHoldNodeId = nil
            UserDefaults.standard.set(theme, forKey: AppearanceDefaults.key)
            NSApp.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
            await settle()
            capture("slot-ui-" + theme)
            check(FileManager.default.fileExists(atPath: directory.appendingPathComponent("slot-ui-" + theme + ".png").path),
                  "\(theme) mounted native canvas captured")
            check(live.controlRegions["slot-add-media-\(empty.id)"] != nil &&
                  live.activeControlRegions["slot-add-media-\(empty.id)"] != nil,
                  "\(theme) empty media area is exposed to native pointer routing")
            check(await click("slot-add-media-\(empty.id)") && live.inputFilesNodeId == empty.id,
                  "\(theme) clicking the empty media area opens the input manager")
            await closeInputs()
            await centerFixture(files)
            let cover = live.controlRegions["slot-gallery-\(files.id)"]
            check(live.controlRegions["slot-input-\(files.id)"] == nil &&
                  cover.map { abs($0.width / $0.height - 16.0 / 9) < 0.002 } == true,
                  "\(theme) single attachment fills the 16:9 node with no management footer")
            live.openInputFiles(files)
            check(live.inputFilesNodeId == files.id, "\(theme) existing context action still opens the manager")
            await closeInputs()
        }

        canvas.clearSelection()
        await centerFixture(textSlot)
        hoverHoldNodeId = nil
        await settle()
        let passive = live.controlRegions["slot-prompt-\(textSlot.id)"]
        let passiveFooter = live.controlRegions["slot-input-\(textSlot.id)"]
        check(!live.usesIdleTextSurface(textSlot, isEditing: false), "text-only slot uses the same landscape poster shell")
        canvas.select(id: textSlot.id, additive: false)
        await settle()
        let active = live.controlRegions["slot-prompt-\(textSlot.id)"]
        let activeFooter = live.controlRegions["slot-input-\(textSlot.id)"]
        for (name, frame) in [("passivePrompt", passive), ("activePrompt", active),
                              ("passiveFooter", passiveFooter), ("activeFooter", activeFooter)] {
            if let frame { geometry[name] = [frame.minX, frame.minY, frame.width, frame.height].map(Double.init) }
        }
        func matches(_ a: CGRect?, _ b: CGRect?) -> Bool {
            guard let a, let b else { return false }
            return abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1
                && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
        }
        check(matches(passive, active) && passiveFooter == nil && activeFooter == nil,
              "selecting a text-only slot preserves the hit area and does not add a footer")
        check(active.map { $0.height > 160 } == true && live.controlRegions["slot-fan-\(textSlot.id)"] == nil,
              "text-only slot has one full-surface edit target with no duplicate text cards")
        check(live.controlRegions["composer-polish"] != nil && live.controlRegions["composer-text-inputs"] == nil &&
              live.controlRegions["slot-input-\(textSlot.id)"] == nil,
              "text composer retains polish without restoring duplicate controls")
        capture("slot-text-editor")
        live.beginEdit(textSlot)
        await settle()
        check(live.controlRegions["slot-editor-\(textSlot.id)"] != nil &&
              live.controlRegions["slot-fan-\(textSlot.id)"] == nil,
              "inline editing does not bring back text cards")
        if let window = live.inputRouter.anchorView?.window,
           let editor = window.firstResponder as? NSTextView, editor.isEditable,
           CanvasPromptEditor.owns(editor), editor.string == body,
           let returnKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
               context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            let historyBeforeTyping = canvas.history.cursor
            editor.setSelectedRange(NSRange(location: (body as NSString).length, length: 0))
            send(returnKey, to: window)
            await settle()
            editor.insertText("新增一行 🙂", replacementRange: editor.selectedRange())
            await settle()
            check(live.editingNodeId == textSlot.id && live.liveText(for: textSlot) == body + "\n新增一行 🙂",
                  "Return creates a new line and input is immediately available on the slot")
            live.endInlineEditing()
            check(store.flushCanvasTextDocuments() &&
                  store.canvasReadFullContent(groupId: textSlot.groupId, slot: textSlot.slot)?.plainText == body + "\n新增一行 🙂",
                  "shared editor preserves the full multiline input after blur and save")
            // The two inputs may save together or in separate debounce windows.
            var undidTyping = false
            for _ in 0..<2 where canvas.history.cursor > historyBeforeTyping {
                if canvas.undo() != nil { undidTyping = true }
            }
            check(undidTyping && canvas.history.cursor == historyBeforeTyping && live.liveText(for: textSlot) == body,
                  "canvas undo restores the previous stored slot body")
        } else { check(false, "inline slot editor has native keyboard focus") }
        for _ in 0..<20 {
            if live.renderText(for: textSlot) == body { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        check(renderText(for: textSlot) == body, "prompt editing preserves full slot content")
        check(renderAttachments(for: files).count == 1, "reference file remains attached after UI state changes")
        if runMedia { await live.checkSlotMediaInputs(directory: directory, slot: textSlot, check: check, capture: capture) }
        if ProcessInfo.processInfo.environment["CLIPSLOTS_SLOT_GALLERY_PROBE"] == "1" {
            live.endInlineEditing()
            canvas.clearSelection()
            let diskBefore = canvas.libraryPreferredWidth
            let referenceColors: [(NSColor, NSColor)] = [
                (.systemOrange, .systemRed), (.systemBlue, .systemIndigo), (.systemTeal, .black),
                (.systemMint, .systemGreen), (.systemBrown, .systemYellow), (.systemPink, .systemPurple),
                (.systemCyan, .systemBlue)
            ]
            let sampleNames = ["camera_2240x1680.jpg", "shoe_2240x1680.jpg", "space_2240x1680.jpg",
                               "desert_2560x1440.jpg", "camera-detail_2240x1680.jpg"]
            let assets = ProcessInfo.processInfo.environment["CLIPSLOTS_LIBRARY_ASSETS"].map {
                URL(fileURLWithPath: $0, isDirectory: true)
            }
            let images = referenceColors.enumerated().compactMap { index, colors -> SlotContent.SlotAttachment? in
                let size = index == 2 ? NSSize(width: 220, height: 352) : NSSize(width: 416, height: 264)
                let sample = assets.flatMap { NSImage(contentsOf: $0.appendingPathComponent(sampleNames[index % sampleNames.count])) }
                let image = NSImage(size: size, flipped: false) { rect in
                    if let sample, sample.size.width > 0, sample.size.height > 0 {
                        let ratio = max(rect.width / sample.size.width, rect.height / sample.size.height)
                        let w = rect.width / ratio, h = rect.height / ratio
                        let x = (sample.size.width - w) * (index > 4 ? 0.1 : 0.5)
                        let crop = CGRect(x: x, y: (sample.size.height - h) / 2, width: w, height: h)
                        sample.draw(in: rect, from: crop, operation: .copy, fraction: 1)
                        return true
                    }
                    NSGradient(colors: [colors.0, colors.1])?.draw(in: rect, angle: 34)
                    NSColor.white.withAlphaComponent(0.65).setFill()
                    NSBezierPath(ovalIn: CGRect(x: size.width * 0.65, y: size.height * 0.58,
                                                width: size.height * 0.24, height: size.height * 0.24)).fill()
                    let path = NSBezierPath()
                    path.move(to: .zero); path.line(to: CGPoint(x: size.width * 0.42, y: size.height * 0.73))
                    path.line(to: CGPoint(x: size.width, y: size.height * 0.2))
                    path.line(to: CGPoint(x: size.width, y: 0)); path.close()
                    NSColor.black.withAlphaComponent(0.4).setFill(); path.fill()
                    return true
                }
                guard let data = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?
                    .representation(using: .png, properties: [:]) else { return nil }
                return SlotContent.SlotAttachment(name: "镜头 \(index + 1).png", type: .image, data: data)
            } + [reference]
            check(images.count == 8 && store.writeCanvasSlotAttachments(groupId: files.groupId, slot: files.slot,
                                                                        attachments: images),
                  "slot gallery has eight distinct persisted attachments")
            func find(_ id: String) -> AnyObject? {
                for window in NSApp.windows where window.isVisible {
                    if let host = window.contentView,
                       let element = descendants(host).first(where: { ($0.accessibilityIdentifier?() ?? "") == id }) {
                        return element
                    }
                }
                return nil
            }
            let coverID = "slot-gallery-cover-\(files.id)"
            let styleID = "slot-gallery-style-\(files.id)"
            func waitFor(_ identifier: String) async -> Bool {
                for _ in 0..<40 {
                    if find(identifier) != nil { return true }
                    try? await Task.sleep(for: .milliseconds(65))
                }
                return false
            }
            await centerFixture(files)
            UserDefaults.standard.set("filmstrip", forKey: "canvas.slotPreviewStyle")
            live.refreshCanvasContent()
            await settle()
            if images.count == 8 {
                func turn(_ delta: Int32, at point: CGPoint, horizontal: Bool = false,
                          precise: Bool = false, command: Bool = false) -> Bool {
                    guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                                           wheelCount: 2, wheel1: horizontal ? 0 : delta,
                                           wheel2: horizontal ? delta : 0, wheel3: 0) else { return false }
                    if precise { cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1) }
                    if command { cg.flags = .maskCommand }
                    guard let event = NSEvent(cgEvent: cg) else { return false }
                    return live.inputRouter.routeScrollForRegression(event, at: point)
                }
                func front(_ index: Int) -> Bool { find(coverID)?.accessibilityLabel?() == images[index].name }
                let mounted = await waitFor(coverID)
                check(mounted && front(0) && live.inputRouter.galleryScrollHandlers[files.id] != nil,
                      "filmstrip opens on the first input and mounts a visible wheel target")
                let galleryID = "slot-gallery-\(files.id)"
                let initialGallery = live.controlRegions[galleryID]
                let captionID = "slot-gallery-hit-\(files.id)/caption"
                let initialPan = live.pan, initialZoom = live.zoom
                let point = live.controlRegions["slot-gallery-\(files.id)"].map { CGPoint(x: $0.midX, y: $0.midY) }
                if let point {
                    check(live.controlRegions[captionID] == nil, "artwork poster has no persistent caption")
                    await movePointer(to: point)
                    check(live.controlRegions[captionID] != nil && matches(initialGallery, live.controlRegions[galleryID]),
                          "artwork hover reveals a caption without moving or resizing the node")
                    capture("gallery-caption-dark")
                    if let frame = initialGallery {
                        await movePointer(to: CGPoint(x: frame.midX, y: frame.minY + 4))
                    }
                    check(live.controlRegions[captionID] == nil, "moving from artwork to the empty top edge hides its caption")
                    let wheel = turn(-1, at: point)
                    await settle()
                    check(wheel && front(1) && initialPan == live.pan && initialZoom == live.zoom,
                          "mouse wheel advances one real attachment without moving the canvas")
                    let precise = turn(-52, at: point, horizontal: true, precise: true)
                    let acrossEdge = turn(-52, at: CGPoint(x: point.x, y: point.y - 155), horizontal: true, precise: true)
                    await settle()
                    check(precise && acrossEdge && front(2) && initialPan == live.pan,
                          "horizontal trackpad input stays with the gallery across its edge and settles on a card")
                } else { check(false, "slot gallery has registered bounds for native scroll input") }
                capture("gallery-filmstrip-dark")
                UserDefaults.standard.set("arc", forKey: "canvas.slotPreviewStyle")
                await settle()
                check(front(2) && find(styleID) == nil,
                      "changing the stored layout preserves the centered attachment without a permanent switcher")
                check(matches(initialGallery, live.controlRegions[galleryID]) && live.debugPreviewAttachmentID == nil &&
                      live.controlRegions["slot-prompt-\(files.id)"] == nil,
                      "browsing and changing style leave the card geometry unchanged and text hidden")
                capture("gallery-arc-dark")
                if let point {
                    check(turn(-1, at: point), "arc receives the same mouse-wheel input")
                    await settle()
                    check(front(3), "arc brings the next attachment to the front")
                }
                if let point {
                    for _ in 0..<4 { _ = turn(-1, at: point); await settle() }
                }
                let last = front(7)
                check(last, "scrolling reaches the last attachment in the same input order")
                capture("gallery-arc-document")
                let openedDocument = await click(coverID)
                let documentVisible = await waitFor("slot-gallery-file-close")
                let closedDocument = await click("slot-gallery-file-close")
                check(last && openedDocument && documentVisible && closedDocument && live.inputFilesNodeId == nil,
                      "document opens its own preview directly without detouring through the input manager")
                if let point {
                    for _ in 0..<5 { _ = turn(1, at: point); await settle() }
                }
                check(front(2), "reverse scrolling returns through the same attachments")
                if let point { _ = turn(1, at: point); await settle() }
                let selectedSecond = front(1)
                let openedCover = await click(coverID)
                check(selectedSecond && openedCover && live.debugPreviewAttachmentID == images[1].id,
                      "cover opens the exact image chosen, rather than the first input")
                _ = live.handleKeyAction(.cancel)
                await settle()
                if let frame = find(coverID)?.accessibilityFrame?(),
                   let window = live.inputRouter.anchorView?.window,
                   let nodeBefore = canvas.node(id: files.id) {
                    let start = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
                    for (type, x) in [(NSEvent.EventType.leftMouseDown, 0), (.leftMouseDragged, -11),
                                      (.leftMouseDragged, -24), (.leftMouseUp, -24)] {
                        if let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: start.x + CGFloat(x), y: start.y),
                            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
                            send(event, to: window)
                            try? await Task.sleep(for: .milliseconds(32))
                        }
                    }
                    await settle()
                    check(canvas.node(id: files.id)?.x != nodeBefore.x && live.debugPreviewAttachmentID == nil,
                          "dragging by the cover still moves the node without opening the file")
                } else { check(false, "cover has a native drag target") }
                canvas.clearSelection()
                check(store.canvasSlotAttachments(groupId: files.groupId, slot: files.slot).map(\.id) == images.map(\.id),
                      "paging and opening a preview leave input order untouched")
                UserDefaults.standard.set("light", forKey: AppearanceDefaults.key)
                NSApp.appearance = NSAppearance(named: .aqua)
                await settle()
                capture("gallery-arc-light")
                UserDefaults.standard.set("filmstrip", forKey: "canvas.slotPreviewStyle")
                await settle()
                capture("gallery-filmstrip-light")
            }
            do {
                let originalPage = live.libraryBrowser.pageID
                let second = try store.specialStorage.createPage(name: "镜头资料", defaultGroupName: "参考素材")
                store.reloadAll()
                canvas.isLibraryExpanded = true
                await settle()
                let width = live.libraryRect.width
                let pageID = "library-page-\(second.page.id)"
                check(await click(pageID) && live.libraryBrowser.pageID == second.page.id && live.libraryBrowser.groupID == nil,
                      "asset library page row selects through the real sidebar and defaults to all slots")
                if let group = second.defaultGroup {
                    let groupID = "slot-group-toggle-\(group.id)"
                    let pageFrame = find(pageID)?.accessibilityFrame?()
                    let groupFrame = find(groupID)?.accessibilityFrame?()
                    check(pageFrame?.width == groupFrame?.width && abs((groupFrame?.height ?? 0) - WorkspaceSidebarStyle.rowHeight) < 1,
                          "page and group use the same sidebar button geometry")
                    check(await click(groupID) && live.libraryBrowser.groupID == group.id,
                          "full-width group row selects the group without changing the current page")
                    capture("library-directory-light")
                    UserDefaults.standard.set("dark", forKey: AppearanceDefaults.key)
                    NSApp.appearance = NSAppearance(named: .darkAqua)
                    await settle()
                    capture("library-directory-dark")
                    check(await click("library-group-all") && live.libraryBrowser.groupID == nil &&
                          live.libraryRect.width == width && canvas.libraryPreferredWidth == diskBefore,
                          "all-slots selection retains the existing panel width")
                    if let row = find(groupID) as? NSView,
                       let window = row.window, window.makeFirstResponder(row),
                       let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                           context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
                        send(key, to: window)
                        await settle()
                        check(live.libraryBrowser.groupID == group.id, "Return selects the focused draggable directory row")
                    } else { check(false, "draggable directory row accepts native keyboard focus") }
                } else { check(false, "library group fixture created") }
                live.libraryBrowser.navigate(page: originalPage, group: nil)
            } catch { check(false, "library directory fixture: \(error.localizedDescription)") }
            if let video = canvas.nodes.first(where: { $0.kind == .video }),
               var compact = canvas.node(id: files.id) {
                var target = video
                compact.x = 320; compact.y = 336; compact.width = 260; compact.height = 146.25
                target.x = 750; target.y = compact.frame.midY - videoSize.height / 2
                target.width = videoSize.width; target.height = videoSize.height
                let connection = CanvasEdge(fromNodeId: compact.id, toNodeId: target.id)
                let saved = CanvasDocument(nodes: [compact, target], edges: [connection])
                let originalID = canvas.activeProjectId
                let project = canvas.createProject(name: "槽位尺寸回归")
                if project.id != originalID, canvas.switchProject(to: originalID),
                   CanvasStorage.shared.save(saved, projectId: project.id) {
                    CanvasStorage.shared.invalidateCache()
                    let reopened = canvas.switchProject(to: project.id)
                    canvas.isLibraryExpanded = false
                    canvas.clearSelection()
                    zoom = 1
                    pan = CGSize(width: 42, height: -12)
                    UserDefaults.standard.set("arc", forKey: "canvas.slotPreviewStyle")
                    UserDefaults.standard.set("dark", forKey: AppearanceDefaults.key)
                    NSApp.appearance = NSAppearance(named: .darkAqua)
                    live.refreshCanvasContent()
                    await settle()
                    let slotFrame = canvas.node(id: compact.id)?.frame
                    let videoFrame = canvas.node(id: target.id)?.frame
                    check(reopened && slotFrame?.size == videoSize && videoFrame == target.frame,
                          "reopening a saved 260-point slot gives it the same full size as the connected video")
                    check(slotFrame.map { !$0.intersects(target.frame) } == true &&
                          canvas.edges.contains { $0.id == connection.id },
                          "migration repositions only the slot and preserves the saved connection")
                    let artwork = live.controlRegions["slot-gallery-\(compact.id)"]
                    check(artwork.map { abs($0.width - videoSize.width) < 1 && abs($0.height - videoSize.height) < 1 } == true,
                          "the mounted native slot artwork uses the full video dimensions at the same zoom")
                    if let slotFrame, let videoFrame {
                        geometry["migratedSlot"] = [slotFrame.minX, slotFrame.minY, slotFrame.width, slotFrame.height].map(Double.init)
                        geometry["connectedVideo"] = [videoFrame.minX, videoFrame.minY, videoFrame.width, videoFrame.height].map(Double.init)
                    }
                    // Use a common zoom to fit both full outer frames beside
                    // the app's project sidebar in the screenshot.
                    zoom = 0.9
                    pan = CGSize(width: -112, height: 12)
                    await settle()
                    capture("slot-same-size-as-video")
                } else { check(false, "persisted compact slot fixture was opened in the isolated workspace") }
            } else { check(false, "compact slot and video fixtures exist") }
        }
        report()
        NSApp.terminate(nil)
    }

    private func checkSlotMediaInputs(directory: URL, slot: CanvasNode,
                                      check: (Bool, String) -> Void, capture: (String) -> Void) async {
        let text = "  镜头缓缓向前，保留新行 🙂\n第二行提示。"
        let files = ["reference-A.png", "reference-B.png"].map { directory.appendingPathComponent($0) }
        do {
            let image = try Data(contentsOf: directory.appendingPathComponent("fixture.png"))
            for file in files { try image.write(to: file) }
        } catch { check(false, "two readable PNG fixtures"); return }
        commitEdit(slot, text: text)
        let attachments = files.map { file -> SlotContent.SlotAttachment in
            var attachment = SlotContent.SlotAttachment(name: file.lastPathComponent, type: .image)
            attachment.storagePath = file.path
            return attachment
        }
        check(store.writeCanvasSlotAttachments(groupId: slot.groupId, slot: slot.slot, attachments: attachments),
              "attach both PNGs without touching the live slot body")
        guard let image = createNode(kind: .image, at: CGPoint(x: 820, y: 620), parentNodeId: slot.id,
                                     beginEditing: false, quiet: true),
              let video = createNode(kind: .video, at: CGPoint(x: 1240, y: 620), parentNodeId: slot.id,
                                     beginEditing: false, quiet: true),
              let audio = createNode(kind: .audio, at: CGPoint(x: 1240, y: 980), parentNodeId: slot.id,
                                     beginEditing: false, quiet: true) else {
            check(false, "create image, video and audio receivers with slot connections"); return
        }
        for (node, model) in [(image, "seedream45"), (video, "seedance2-mini")] {
            canvas.updateNode(id: node.id) {
                $0.mediaRole = .generation
                $0.model = model
                $0.ratio = "16:9"
            }
        }
        let expected = slotReferenceImagePaths(for: slot)
        check(expected.count == 2, "both reference files open through the real slot store")
        canvas.select(id: image.id, additive: false)
        try? await Task.sleep(for: .milliseconds(500))
        capture("slot-image-linked")
        for snapshot in [image, video] {
            guard let current = canvas.node(id: snapshot.id), let task = startGeneration(current) else {
                check(false, "\(snapshot.kind) submits from empty local prompt with upstream slot"); continue
            }
            await task.value
            let completed = canvas.node(id: snapshot.id)
            check(completed.map { if case .succeeded = $0.state { return !$0.outputAttachmentIds.isEmpty }; return false } == true,
                  "\(snapshot.kind) returns and attaches its fixture result; state: \(String(describing: completed?.state))")
        }
        let lines = (try? String(contentsOf: directory.appendingPathComponent("commands.jsonl"), encoding: .utf8)) ?? ""
        let args = lines.split(separator: "\n").compactMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) }
        func values(_ args: [String], keys: Set<String>) -> [String] {
            args.indices.dropLast().compactMap { keys.contains(args[$0]) ? args[$0 + 1] : nil }
        }
        let commandFlags: [(String, Set<String>)] = [
            ("image", ["--image"]), ("video", ["--first-frame", "--last-frame", "--reference-image", "--image"])
        ]
        for (kind, flags) in commandFlags {
            let submission = args.first { $0.starts(with: ["generate", kind]) } ?? []
            check(values(submission, keys: ["--prompt"]) == [text] && values(submission, keys: flags) == expected && expected.count == 2,
                  "\(kind) CLI receives the exact UTF-8 prompt and both ordered input files")
        }
        let session = CanvasToolWindows.shared.session(node: audio, canvas: canvas, store: store, attachments: [])
        check(session.effectivePrompt("") == text && session.preparedCloud(.init()).prompt == text,
              "local speech and built-in cloud audio read slot text including leading spaces and newlines")
        do {
            let facts = CanvasWorkflowCapture.facts(nodes: [slot, audio], store: store)
            let question = try ModelCanvasInput.question(node: audio, facts: facts, edges: canvas.edges, promptOverride: "")
            var profile = ModelProfile(); profile.kind = .audio; profile.contract = .audioSpeech
            profile.name = "Local test receiver"; profile.model = "fixture"; profile.requiresKey = false
            let port = ProcessInfo.processInfo.environment["CLIPSLOTS_FIXTURE_PORT"] ?? ""
            profile.endpoint = "http://127.0.0.1:\(port)/slot-audio"
            profile.outputExtension = "wav"
            var mapping = ModelInputMapping(); mapping.promptField = "input"
            mapping.referenceFields = ["image": "reference_images"]
            profile.mapping = mapping
            let service = ModelEvaluationService()
            let output = try await service.submit(question: question, profile: profile, key: nil, didConfirmTask: { _ in })
            let data = try Data(contentsOf: directory.appendingPathComponent("slot-audio-request.json"))
            let payload = try JSONDecoder().decode(JSONValue.self, from: data)
            let images = payload["reference_images"]?.arrayValue?.compactMap(\.stringValue)
            let expectedImages = try files.map { "data:image/png;base64," + (try Data(contentsOf: $0)).base64EncodedString() }
            check(payload["input"]?.stringValue == text && images == expectedImages &&
                  question.references.map(\.name) == attachments.map { Optional($0.name) },
                  "mapped audio API receives exact prompt text plus both ordered image byte payloads")
            check(output?.paths.first.map { FileManager.default.fileExists(atPath: $0) } == true,
                  "audio API fixture returns a valid WAV result")
            profile.mapping = nil
            do {
                _ = try service.input(question: question, profile: profile)
                check(false, "audio API without media mapping rejects rather than dropping files")
            } catch { check(true, "audio API without media mapping rejects rather than dropping files") }
        } catch { check(false, "mapped audio request: \(error.localizedDescription)") }
        let polished = "晨光从窗边洒入，镜头平缓向前移动，木质桌面映出层次清晰的柔和光影，安静自然的纪实风格。"
        if let beforePolish = canvas.node(id: slot.id),
           let payload = try? JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": polished], "finish_reason": "stop"]]]),
           let bytes = String(data: payload, encoding: .utf8) {
            let backend = AgentScriptedTransport(steps: [.sse("data: \(bytes)\n\ndata: [DONE]\n\n")])
            startTextGeneration(beforePolish, service: AgentService(transport: backend,
                secretStore: AgentInMemorySecretStore(key: "fixture")))
            for _ in 0..<100 where canvas.hasActiveGeneration(beforePolish) {
                try? await Task.sleep(for: .milliseconds(40))
            }
            let after = canvas.node(id: slot.id)
            check(liveText(for: slot) == polished &&
                  store.canvasSlotAttachments(groupId: slot.groupId, slot: slot.slot).map(\.id) == attachments.map(\.id)
                  && after?.state == beforePolish.state && after?.model == beforePolish.model,
                  "slot polish updates the shared document and retains its media configuration and files")
        } else { check(false, "slot polish fixture is ready") }
    }
}
#endif
