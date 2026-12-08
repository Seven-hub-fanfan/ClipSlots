#if DEBUG
import AppKit
import SwiftUI
import ClipSlotsKit

extension CanvasWorkspaceView {
    @MainActor
    func runNodeDesignProbe(directory: URL) async {
        // Keep bottom navigation above the macOS Dock during physical mouse tests.
        if let window = inputRouter.anchorView?.window, let screen = window.screen {
            let visible = screen.visibleFrame.insetBy(dx: 16, dy: 16)
            window.setFrame(CGRect(x: visible.minX, y: visible.minY,
                                  width: min(1440, visible.width), height: min(860, visible.height)), display: true)
        }
        var passed = 0
        var failures: [String] = []
        func check(_ condition: Bool, _ title: String) {
            if condition { passed += 1 } else { failures.append(title) }
            NSLog("[NodeDesign] \(condition ? "PASS" : "FAIL") \(title)")
        }
        func settle(_ seconds: Double = 0.2) async { try? await Task.sleep(for: .seconds(seconds)) }
        func writeReport(_ complete: Bool) {
            let result: [String: Any] = ["passed": passed, "failures": failures,
                "complete": complete, "expectedCrateSubmissions": 0,
                "input": ProcessInfo.processInfo.environment["CANVAS_SYSTEM_MOUSE"] == "1"
                    ? "system CGEvent clicks, native AppKit drag/key events and accessibility geometry"
                    : "native AppKit mouse events and accessibility geometry"]
            try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("report.json"))
        }
        func descendants(_ object: AnyObject, depth: Int = 0) -> [AnyObject] {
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
        func find(_ identifier: String) -> (AnyObject, NSWindow)? {
            for window in NSApp.windows where window.isVisible {
                guard let content = window.contentView else { continue }
                if let item = descendants(content).first(where: {
                    if let view = $0 as? NSView,
                       view.window !== window || view.isHiddenOrHasHiddenAncestor { return false }
                    return ($0.accessibilityIdentifier?() ?? "") == identifier ||
                    ($0.accessibilityLabel?() ?? "") == identifier
                }) { return (item, window) }
            }
            return nil
        }
        func click(_ identifier: String) async -> Bool {
            guard let window = find(identifier)?.1 else {
                NSLog("[NodeDesign] MISSING \(identifier)")
                return false
            }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            await settle(0.08)
            guard let (item, liveWindow) = find(identifier), liveWindow === window,
                  let frame = item.accessibilityFrame?(), frame.width > 0, frame.height > 0 else { return false }
            let point = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
            NSLog("[NodeDesign] CLICK \(identifier) window=\(window.windowNumber) point=\(point)")
            if identifier.hasPrefix("canvas-cinema-guide") || identifier.hasPrefix("canvas-cinema-inspector"),
               let anchor = inputRouter.anchorView, anchor.window === window {
                let local = anchor.convert(point, from: nil)
                NSLog("[NodeDesign] cinema hit local=\(local) viewport=\(viewSize) surface=\(isCanvasSurface(at: local)) composer=\(String(describing: composerFrame)) ribbon=\(String(describing: controlRegions["composer-cinema-strip"])) inspector=\(String(describing: controlRegions["inspector"]))")
            }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if ProcessInfo.processInfo.environment["CANVAS_SYSTEM_MOUSE"] == "1" {
                    let payload: [String: Any] = [
                        "pid": Int(ProcessInfo.processInfo.processIdentifier), "window": window.windowNumber,
                        "type": (type == .leftMouseDown ? CGEventType.leftMouseDown : .leftMouseUp).rawValue,
                        "x": frame.midX, "y": (NSScreen.screens.first?.frame.maxY ?? 0) - frame.midY, "clicks": 1]
                    if var bytes = try? JSONSerialization.data(withJSONObject: payload) {
                        bytes.append(10)
                        let file = directory.appendingPathComponent("mouse-events.jsonl")
                        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
                        if let handle = try? FileHandle(forWritingTo: file) {
                            handle.seekToEndOfFile(); handle.write(bytes); try? handle.close()
                        }
                    }
                    await settle(0.12)
                    continue
                }
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { return false }
                NSApp.postEvent(event, atStart: false)
                // NSButton tracks mouse-up in a nested AppKit event loop.
                // Queue both native events before yielding the main actor.
                if !(item is NSButton) { await settle(0.06) }
            }
            await settle(0.3)
            return true
        }
        func screenshot(_ name: String, window: NSWindow? = nil) {
            guard let content = (window ?? inputRouter.anchorView?.window)?.contentView,
                  let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name + ".png"))
        }
        func escape() async {
            guard let window = NSApp.keyWindow ?? CanvasParameterPopoverSession.popover?.contentViewController?.view.window
                ?? inputRouter.anchorView?.window else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            await settle(0.08)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                    isARepeat: false, keyCode: 53) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            await settle(0.25)
        }
        func frame(_ id: String) -> CGRect? { find(id)?.0.accessibilityFrame?() }
        _ = await AgentProcessRunner.run(executable: "/usr/bin/swift", arguments: [
            "-e", """
            import ApplicationServices
            let app = AXUIElementCreateApplication(pid_t(CommandLine.arguments[1])!)
            print(AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue).rawValue)
            var windows: CFTypeRef?
            print(AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows).rawValue)
            """, String(ProcessInfo.processInfo.processIdentifier)
        ], timeout: 15)
        canvas.isLibraryExpanded = false
        if ProcessInfo.processInfo.environment["CLIPSLOTS_TIMELINE_PICK_PROBE"] == "1" {
            await runTimelineVideoPickProbe(directory: directory, check: check,
                find: { find($0)?.0 }, click: click, escape: escape,
                screenshot: { screenshot($0) })
            writeReport(true)
            NSApp.terminate(nil)
            return
        }
        pan = CGSize(width: 80, height: 80); zoom = 0.7
        guard let source = createNode(kind: .text, at: CGPoint(x: 200, y: 350), parentNodeId: nil, beginEditing: false, quiet: true),
              let image = createNode(kind: .image, at: CGPoint(x: 700, y: 350), parentNodeId: source.id, beginEditing: false, quiet: true),
              let video = createNode(kind: .video, at: CGPoint(x: 1200, y: 350), parentNodeId: source.id, beginEditing: false, quiet: true)
        else { check(false, "create image/video fixtures"); writeReport(false); NSApp.terminate(nil); return }
        commitEdit(image, text: "尺寸切换保留这段提示词")
        commitEdit(video, text: "视频尺寸切换保留这段提示词")
        canvas.updateNodeGeneration(id: video.id, model: "seedance2-mini")
        modelCatalog.reload()
        for _ in 0..<60 { if !modelCatalog.isLoading { break }; await settle(0.05) }
        canvas.select(id: image.id, additive: false)
        await settle()
        if ProcessInfo.processInfo.environment["CLIPSLOTS_CINEMA_GUIDE_PROBE"] == "1" {
            UserDefaults.standard.set(AppInterfaceLanguage.chinese.rawValue, forKey: AppInterfaceLanguage.preferenceKey)
            canvas.projectHomePresented = false
            NSApp.appearance = NSAppearance(named: .darkAqua)
            await settle(0.7)
            pan = CGSize(width: -50, height: 60)
            zoom = 0.7
            canvas.select(id: image.id, additive: false)
            await settle(0.65)
            func wheelInput(_ id: String) -> NSView? {
                guard let window = find("canvas-cinema-\(id)")?.1, let content = window.contentView else { return nil }
                return descendants(content).compactMap { $0 as? NSView }
                    .first { $0.identifier?.rawValue == "canvas-cinema-wheel-input-\(id)" }
            }
            func turn(_ id: String, _ steps: Int32, precise: Bool = false, packets: Int = 1) async -> Bool {
                guard let view = wheelInput(id), let content = view.window?.contentView else { return false }
                let center = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: content.superview)
                guard content.hitTest(center) === view else { return false }
                for _ in 0..<packets {
                    guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                                           wheelCount: 1, wheel1: steps, wheel2: 0, wheel3: 0),
                          let event = NSEvent(cgEvent: cg), event.hasPreciseScrollingDeltas == precise else { return false }
                    view.scrollWheel(with: event)
                }
                await settle(0.32)
                return true
            }
            func dragWheel(_ id: String, ratio: CGFloat, whileHeld: (() -> Void)? = nil) async -> Bool {
                guard let view = wheelInput(id), let window = view.window else { return false }
                let start = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY + view.bounds.height * 0.22), to: nil)
                let length = view.bounds.height * ratio
                func post(_ type: NSEvent.EventType, offset: CGFloat) {
                    if let event = NSEvent.mouseEvent(with: type,
                        location: CGPoint(x: start.x, y: start.y + offset), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 3, clickCount: 1, pressure: 1) {
                        NSApp.postEvent(event, atStart: false)
                    }
                }
                post(.leftMouseDown, offset: 0)
                await settle(0.09)
                for step in 1...5 {
                    post(.leftMouseDragged, offset: length * CGFloat(step) / 5)
                    await settle(0.036)
                }
                await settle(0.11)
                whileHeld?()
                post(.leftMouseUp, offset: length)
                await settle(0.35)
                return true
            }
            func openLens() async -> Bool {
                if find("canvas-cinema-guide-lens") == nil, !(await click("canvas-cinema-guide")) { return false }
                guard await click("canvas-cinema-guide-lens") else { return false }
                return find("canvas-cinema-preview") != nil
            }
            func showsTools(_ names: [String]) -> Bool {
                ["style", "palette", "composition", "rhythm", "lens"].filter {
                    find("canvas-cinema-guide-" + $0) != nil
                } == names
            }
            func showsClipFlowStyleLibrary() -> Bool {
                guard let (_, window) = find("canvas-film-picker-style"), let root = window.contentView else { return false }
                let items = descendants(root)
                let tabs = Set(items.compactMap { $0.accessibilityIdentifier?() }.filter { $0.hasPrefix("canvas-film-tab-") })
                let label = items.first { $0.accessibilityIdentifier?() == "canvas-film-tab-official" }?.accessibilityLabel?()
                return tabs == Set(["canvas-film-tab-mine", "canvas-film-tab-official", "canvas-film-tab-recent"])
                    && label == "ClipFlow 风格库" && find("canvas-film-carousel") != nil
            }
            func clickPanel(_ marker: String, x: CGFloat, y: CGFloat, host: NSWindow? = nil) async {
                guard let window = host ?? find(marker)?.1, let box = window.contentView?.bounds else { return }
                let point = CGPoint(x: box.width * x, y: box.height * (1 - y))
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 2, clickCount: 1, pressure: 1) {
                        NSApp.postEvent(event, atStart: false)
                    }
                    await settle(0.07)
                }
                await settle(0.5)
            }
            check(showsTools(["style", "palette", "composition"]),
                  "ordinary image nodes expose exactly style, palette and composition")
            screenshot("image-guide", window: find("canvas-cinema-guide-style")?.1)
            _ = await click("canvas-cinema-guide")
            check(find("canvas-cinema-guide-strip") == nil && canvas.node(id: image.id)?.filmGuideCollapsed == true,
                  "the clapper collapses only this node's film tools")
            _ = await click("canvas-cinema-guide")
            check(showsTools(["style", "palette", "composition"]), "expanding the image guide restores its three tiles")
            let untouched = liveText(for: image)
            let styleOpened = await click("canvas-cinema-guide-style")
            check(styleOpened && find("canvas-film-picker-style") != nil, "style opens a live library")
            check(showsClipFlowStyleLibrary(), "image style panel shows ClipFlow’s working library without an external library tab")
            screenshot("style-library", window: find("canvas-film-confirm")?.1)
            await clickPanel("canvas-film-picker-style", x: 0.961, y: 0.49)
            await clickPanel("canvas-film-picker-style", x: 0.54, y: 0.867)
            _ = await click("canvas-film-tab-mine")
            check(find("canvas-film-preset-style-wuxia") != nil, "the starred style appears in My library")
            _ = await click("canvas-film-confirm")
            check(canvas.node(id: image.id)?.filmDirection?[.style]?.id == "style-wuxia" && liveText(for: image) == untouched,
                  "style confirm writes the node guide and leaves prompt text intact")
            if canvas.node(id: image.id)?.filmDirection?[.style] != nil { _ = canvas.undo() }
            check(canvas.node(id: image.id)?.filmDirection == nil, "one undo clears the applied style")
            if find("canvas-film-picker-style") != nil { _ = await click("canvas-film-cancel") }

            let paletteOpened = await click("canvas-cinema-guide-palette")
            check(paletteOpened && find("canvas-film-preset-palette-deepgreen") != nil, "palette opens the reference grid")
            let paletteWindow = find("canvas-film-confirm")?.1
            screenshot("palette-library", window: paletteWindow)
            _ = await click("canvas-film-create-palette")
            await settle(0.35)
            check(paletteWindow?.isVisible == true && find("canvas-film-create-palette") == nil,
                  "custom palette opens its editor above the library")
            screenshot("palette-editor", window: paletteWindow)
            if !(await click("canvas-film-save-palette")) {
                await clickPanel("canvas-film-picker-palette", x: 0.85, y: 0.874, host: paletteWindow)
            }
            _ = await click("canvas-film-confirm")
            check(canvas.node(id: image.id)?.filmDirection?[.palette]?.colors?.count == 5,
                  "saving a color board and confirming applies its colors")
            if find("canvas-film-picker-palette") != nil { _ = await click("canvas-film-cancel") }
            let compositionOpened = await click("canvas-cinema-guide-composition")
            check(compositionOpened && find("canvas-film-preset-composition-thirds") != nil, "composition opens its official grid")
            screenshot("composition-library", window: find("canvas-film-confirm")?.1)
            await clickPanel("canvas-film-picker-composition", x: 0.12, y: 0.25)
            _ = await click("canvas-film-confirm")
            check(canvas.node(id: image.id)?.filmDirection?[.composition]?.id == "composition-thirds",
                  "composition saves normalized direction on the image node")
            check(canvas.node(id: image.id)?.guidedGenerationPrompt(untouched).contains("构图") == true,
                  "stored palette and framing are included in generation direction")
            if find("canvas-film-picker-composition") != nil { _ = await click("canvas-film-cancel") }
            canvas.select(id: video.id, additive: false)
            pan = CGSize(width: -420, height: 60)
            await settle(0.65)
            check(showsTools(["style", "palette", "composition", "rhythm", "lens"]),
                  "video nodes expose the five film tools in order")
            _ = await click("canvas-cinema-guide-style")
            check(showsClipFlowStyleLibrary(), "video style panel shows the same three ClipFlow library tabs")
            if find("canvas-film-picker-style") != nil { _ = await click("canvas-film-cancel") }
            let rhythmOpened = await click("canvas-cinema-guide-rhythm")
            check(rhythmOpened && find("canvas-film-picker-rhythm") != nil, "rhythm opens a playable gallery")
            screenshot("rhythm-library", window: find("canvas-film-confirm")?.1)
            await clickPanel("canvas-film-picker-rhythm", x: 0.961, y: 0.49)
            _ = await click("canvas-film-confirm")
            check(canvas.node(id: video.id)?.filmDirection?[.rhythm]?.id == "rhythm-steady" &&
                  canvas.node(id: image.id)?.filmDirection?[.rhythm] == nil, "editing rhythm is applied to video only")
            if find("canvas-film-picker-rhythm") != nil { _ = await click("canvas-film-cancel") }
            screenshot("video-guide", window: find("canvas-cinema-guide-lens")?.1)
            let newCamera = await openLens()
            check(newCamera && find("canvas-cinema-camera-thumbnails") != nil, "video opens the camera picker")
            let infoOpened = await click("canvas-cinema-optical-info")
            let independentInfo = find("canvas-cinema-independent-settings-info")
            check(infoOpened && independentInfo?.1.isVisible == true,
                  "camera’s optical help opens and exposes its independent settings explanation")
            if let (_, infoWindow) = independentInfo {
                screenshot("camera-optical-info", window: infoWindow)
                _ = await click("canvas-cinema-optical-info")
            }
            let rigWheels = ["body", "lens", "focal", "aperture"].compactMap(wheelInput)
            check(rigWheels.count == 4 && rigWheels.allSatisfy { abs($0.bounds.width - rigWheels[0].bounds.width) < 1 },
                  "four official camera wheels have equal hit areas")
            func bounds(_ marker: String) -> CGRect? { find(marker)?.0.accessibilityFrame?() }
            if let rail = bounds("canvas-cinema-camera-thumbnails"),
               let monitor = bounds("canvas-cinema-preview"), let meter = bounds("canvas-cinema-aperture-meter") {
                check(rail.width > 90 && meter.width > 90 && rail.maxX < monitor.minX && monitor.maxX < meter.minX &&
                      min(rail.maxY, monitor.maxY) > max(rail.minY, monitor.minY) &&
                      min(meter.maxY, monitor.maxY) > max(meter.minY, monitor.minY),
                      "the two previews flank the centered viewfinder with no overlap")
            } else { check(false, "the two previews flank the centered viewfinder with no overlap") }
            screenshot("camera-defaults", window: find("canvas-cinema-apply")?.1)
            let bodyWheel = await turn("body", -1)
            let thumbnails = await turn("camera-thumbnails", -8, precise: true, packets: 2)
            let changedBody = CanvasCinemaOptics.Body.vRaptor
            check(bodyWheel && thumbnails && canvas.node(id: video.id)?.cinemaOptics == nil,
                  "the camera and image rail accept wheel input without committing the draft")
            screenshot("camera-side-panels-synced", window: find("canvas-cinema-apply")?.1)
            _ = await click("canvas-cinema-apply")
            check(canvas.node(id: video.id)?.cinemaOptics?.body == changedBody,
                  "trackpad navigation resumes at the selected lower camera detent")
            if canvas.node(id: video.id)?.cinemaOptics != nil { _ = canvas.undo() }
            _ = await openLens()
            let railDrag = await dragWheel("camera-thumbnails", ratio: 0.34)
            let bottomStep = await turn("body", -1)
            _ = await click("canvas-cinema-apply")
            check(railDrag && bottomStep && canvas.node(id: video.id)?.cinemaOptics?.body == changedBody,
                  "thumbnail drag snaps and the lower selector continues from the same camera")
            if canvas.node(id: video.id)?.cinemaOptics != nil { _ = canvas.undo() }
            _ = await openLens()
            if let rail = wheelInput("camera-thumbnails"), let cameraWindow = rail.window,
               let box = cameraWindow.contentView?.bounds {
                let point = rail.convert(CGPoint(x: rail.bounds.midX, y: rail.bounds.height * 0.82), to: nil)
                await clickPanel("canvas-cinema-lens-panel", x: point.x / box.width,
                                 y: 1 - point.y / box.height, host: cameraWindow)
            }
            _ = await click("canvas-cinema-apply")
            check(canvas.node(id: video.id)?.cinemaOptics?.body == changedBody,
                  "clicking a visible sample selects that exact camera")
            if canvas.node(id: video.id)?.cinemaOptics != nil { _ = canvas.undo() }
            _ = await openLens()
            let didScroll = await turn("aperture", 1, packets: 3)
            check(didScroll && canvas.node(id: video.id)?.cinemaOptics == nil,
                  "wheel changes the explicit aperture without saving the draft")
            screenshot("laper-camera-open", window: find("canvas-cinema-apply")?.1)
            _ = await click("canvas-cinema-apply")
            let applied = canvas.node(id: video.id)?.cinemaOptics
            check(applied?.aperture == .f12 && applied?.body == .alexa35 && applied?.lens == .warm &&
                  applied?.focalLength == .mm35, "confirm saves f/1.2 with the Laper defaults in the other columns")
            _ = await openLens()
            let didDrag = await dragWheel("aperture", ratio: 1.06)
            _ = await click("canvas-cinema-apply")
            let draggedAperture = canvas.node(id: video.id)?.cinemaOptics?.aperture
            check(didDrag && (draggedAperture?.value ?? 0) > 1.2, "native drag advances and snaps the Laper iris wheel")
            if didDrag && draggedAperture != applied?.aperture { _ = canvas.undo() }
            _ = await openLens()
            _ = await turn("aperture", -1, packets: 10)
            screenshot("laper-camera-closed", window: find("canvas-cinema-apply")?.1)
            _ = await click("canvas-cinema-reset")
            _ = await click("canvas-cinema-cancel")
            check(applied != nil && canvas.node(id: video.id)?.cinemaOptics == applied, "cancel discards pending camera reset")
            if applied != nil { _ = canvas.undo() }
            check(canvas.node(id: video.id)?.cinemaOptics == nil, "one undo restores the previous camera state")
            var oldGuide = CanvasLibTVCamera()
            oldGuide[.camera] = "panavision_dxl2"; oldGuide[.focal] = "14mm"
            canvas.updateNode(id: video.id) { $0.libTVCamera = oldGuide }
            _ = await openLens()
            _ = await click("canvas-cinema-cancel")
            check(canvas.node(id: video.id)?.libTVCamera == oldGuide && canvas.node(id: video.id)?.cinemaOptics == nil,
                  "opening and cancelling leaves the saved LibTV rig intact")
            _ = await openLens()
            _ = await click("canvas-cinema-apply")
            check(canvas.node(id: video.id)?.libTVCamera == nil &&
                  canvas.node(id: video.id)?.cinemaOptics?.body == .dxl2 &&
                  canvas.node(id: video.id)?.cinemaOptics?.focalLength == .mm14,
                  "confirmation replaces a LibTV rig in a single transaction")
            _ = canvas.undo()
            check(canvas.node(id: video.id)?.libTVCamera == oldGuide && canvas.node(id: video.id)?.cinemaOptics == nil,
                  "undo restores the complete LibTV snapshot")
            if let owner = inputRouter.anchorView?.window {
                let previousSize = owner.contentView?.bounds.size ?? owner.frame.size
                NSApp.appearance = NSAppearance(named: .aqua)
                owner.appearance = NSAppearance(named: .aqua)
                owner.setContentSize(CGSize(width: 810, height: 690))
                pan = CGSize(width: -465, height: 50)
                await settle(0.5)
                _ = await click("canvas-cinema-guide-lens")
                if let rail = bounds("canvas-cinema-camera-thumbnails"),
                   let monitor = bounds("canvas-cinema-preview"), let meter = bounds("canvas-cinema-aperture-meter") {
                    check(rail.maxX < monitor.minX && monitor.maxX < meter.minX,
                          "light and narrow layout keeps the three previews apart")
                } else { check(false, "light and narrow layout keeps the three previews apart") }
                screenshot("camera-side-panels-light", window: find("canvas-cinema-apply")?.1)
                _ = await click("canvas-cinema-cancel")
                owner.setContentSize(previousSize)
                owner.appearance = nil
                NSApp.appearance = NSAppearance(named: .darkAqua)
            }
            let legacy = CanvasCinemaOptics(body: .miniLF, focalLength: .mm50, aperture: .f4)
            canvas.updateCinemaOptics(id: image.id, createdAt: image.createdAt, settings: legacy)
            canvas.select(id: image.id, additive: false)
            pan = CGSize(width: -50, height: 60)
            await settle(0.55)
            let legacyOpened = await openLens()
            check(legacyOpened && find("canvas-cinema-aperture-meter") != nil &&
                  canvas.node(id: image.id)?.cinemaOptics == legacy,
                  "existing optical rigs still open their original live focus and iris panel")
            _ = await click("canvas-cinema-cancel")
            writeReport(true)
            NSApp.terminate(nil)
            return
        }
        _ = await click("canvas-model-picker")
        _ = await click("creative-model-seedream5")
        check(canvas.node(id: image.id)?.model == "seedream5", "native model selection enables published 2K/3K image settings")
        for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            await settle()
            for node in (ProcessInfo.processInfo.environment["CLIPSLOTS_NODE_MAP_ONLY"] == "1" ? [] : [image, video]) {
                canvas.select(id: node.id, additive: false)
                pan = CGSize(width: node.kind == .image ? -50 : -350, height: 60); zoom = 0.7
                await settle(0.25)
                beginEdit(canvas.node(id: node.id)!)
                await settle(0.2)
                let prefix = theme + "-" + node.kind.rawValue
                let prompt = node.kind == .image ? "尺寸切换保留这段提示词" : "视频尺寸切换保留这段提示词"
                // Include an uncommitted edit in the exact blur -> size-picker path.
                if let editor = inputRouter.anchorView?.window?.firstResponder as? NSTextView {
                    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                    editor.insertText("。", replacementRange: editor.selectedRange())
                }
                let opened = await click("画面比例选择器")
                check(opened, "\(prefix) opens size picker during prompt edit")
                let ratios = node.kind == .image ? CanvasImageConfiguration.ratios
                    : ["9:16", "4:3", "3:4", "21:9", "adaptive", "16:9", "1:1"]
                let qualities = node.kind == .image ? ["3K", "2K"] : [""]
                for quality in qualities {
                    if !quality.isEmpty {
                        _ = await click("canvas-image-quality-" + quality)
                        check(canvas.node(id: node.id)?.resolution == quality, "\(prefix) quality \(quality) persists")
                    }
                    for ratio in ratios {
                        writeReport(false)
                        let picked = await click("canvas-ratio-" + ratio)
                        check(picked && canvas.node(id: node.id)?.ratio == ratio,
                              "\(prefix) \(quality) \(ratio) responds to tile-center mouse click")
                        check(find("canvas-ratio-" + ratio) != nil,
                              "\(prefix) \(quality) \(ratio) keeps popover mounted")
                        if let latest = canvas.node(id: node.id) {
                            if let aspect = CanvasNodeSizing.aspectRatio(ratio) {
                                check(abs(latest.width / latest.height - aspect) < 0.01,
                                      "\(prefix) \(quality) \(ratio) updates node frame")
                            }
                            check(liveText(for: latest).hasPrefix(prompt) && liveText(for: latest).hasSuffix("。"),
                                  "\(prefix) \(quality) \(ratio) retains edited prompt")
                        }
                    }
                }
                if let (_, popup) = find("canvas-ratio-1:1") { screenshot("size-popup-" + prefix, window: popup) }
                await escape()
                check(find("canvas-ratio-1:1") == nil, "\(prefix) Esc closes size picker")
                check(canvas.soleSelectedNode?.id == node.id, "\(prefix) Esc preserves node selection")
                for count in 1...4 {
                    _ = await click("canvas-generation-count")
                    _ = await click("canvas-count-option-\(count)")
                    check(canvas.node(id: node.id)?.count == count, "\(prefix) count \(count) persists")
                }
                if let model = frame("canvas-model-picker"), let count = frame("canvas-generation-count"),
                   let run = frame("canvas-generate") {
                    check(model.maxX < count.minX && count.maxX < run.minX && run.minX - count.maxX < 30,
                          "\(prefix) model left and count adjacent to generation control")
                } else { check(false, "\(prefix) action bar exposes all controls") }
                if node.kind == .video {
                    let before = canvas.node(id: node.id)?.generateAudio ?? true
                    _ = await click("canvas-video-audio")
                    check(canvas.node(id: node.id)?.generateAudio == !before, "\(prefix) audio toggles")
                    check(find("canvas-video-duration") != nil && find("canvas-video-resolution") != nil,
                          "\(prefix) published video duration and resolution are visible")
                }
                screenshot("node-" + prefix)
                _ = await click("canvas-inspector-toggle")
                _ = await click("canvas-inspector-size")
                _ = await click("canvas-ratio-9:16")
                check(canvas.node(id: node.id)?.ratio == "9:16", "\(prefix) inspector size updates same node")
                await escape()
                _ = await click("canvas-inspector-toggle")
                _ = await click("画面比例选择器")
                // Clicking another control dismisses the transient picker.
                _ = await click("canvas-generation-count")
                check(find("canvas-ratio-9:16") == nil, "\(prefix) outside control dismisses size popover")
                await escape()
                writeReport(false)
            }
            showMiniMap = true
            await settle()
            if let (item, _) = find("canvas-minimap"), let map = item as? CanvasMiniMapView,
               let bitmap = map.bitmapImageRepForCachingDisplay(in: map.bounds) {
                map.cacheDisplay(in: map.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("minimap-" + theme + ".png"))
                let color = bitmap.colorAt(x: 10, y: 10)?.usingColorSpace(.deviceRGB)
                let brightness = color.map { ($0.redComponent + $0.greenComponent + $0.blueComponent) / 3 } ?? -1
                check(theme == "light" ? brightness > 0.65 : brightness < 0.3, "\(theme) minimap renders matching palette")
                check(map.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == appearance,
                      "\(theme) minimap appearance follows live theme")
                let before = pan
                let center = CGPoint(x: map.viewportRect.midX, y: map.viewportRect.midY)
                for (type, point) in [(NSEvent.EventType.leftMouseDown, center),
                    (.leftMouseDragged, CGPoint(x: center.x + 15, y: center.y + 10)),
                    (.leftMouseUp, CGPoint(x: center.x + 15, y: center.y + 10))] {
                    if let window = map.window, let event = NSEvent.mouseEvent(with: type,
                        location: map.convert(point, to: nil), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 2, clickCount: 1, pressure: 1) {
                        NSApp.postEvent(event, atStart: false)
                        await settle(0.06)
                    }
                }
                await settle(0.4)
                check(pan != before && !map.isDraggingViewport, "\(theme) map drag pans canvas and releases")
            } else { check(false, "\(theme) map is rendered") }
            _ = await click("canvas-navigation-map")
            screenshot("map-hidden-" + theme)
            // AppStorage in this async View value is a snapshot; read the persisted
            // preference and mounted view after the real control changes it.
            check(!UserDefaults.standard.bool(forKey: "canvas.navigation.map") &&
                  find("canvas-minimap") == nil, "\(theme) map hides")
            _ = await click("canvas-navigation-map")
            check(UserDefaults.standard.bool(forKey: "canvas.navigation.map") &&
                  find("canvas-minimap") != nil, "\(theme) map reopens")
            screenshot("canvas-" + theme)
        }
        // Removing a size-picker anchor must dismiss the native window safely.
        canvas.select(id: image.id, additive: false)
        await settle()
        _ = await click("画面比例选择器")
        canvas.clearSelection()
        await settle()
        check(find("canvas-ratio-1:1") == nil, "selection teardown dismisses open size picker")
        writeReport(true)
        NSApp.terminate(nil)
    }
}
#endif
