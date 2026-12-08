#if DEBUG
import AppKit
import SwiftUI
import WebKit
import ClipSlotsKit

extension CanvasWorkspaceView {
    @MainActor func runImageFillProbe(directory: URL) async {
        var live: CanvasWorkspaceView { CanvasAgentGroupsProbeBridge.current ?? self }
        var passed = 0, failures: [String] = []
        var measurements: [String: [Double]] = [:]
        let sessionLocked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
        func dispatch(_ event: NSEvent, to window: NSWindow) {
            if sessionLocked {
                if !live.inputRouter.routeForRegression(event) { window.sendEvent(event) }
            } else {
                NSApp.postEvent(event, atStart: false)
            }
        }
        func check(_ value: Bool, _ title: String) {
            if value { passed += 1 } else { failures.append(title) }
            NSLog("[ImageFill] \(value ? "PASS" : "FAIL") \(title)")
        }
        func settle(_ ms: Int = 240) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func descendants(_ object: AnyObject) -> [AnyObject] {
            var result: [AnyObject] = [], pending = [object], seen = Set<ObjectIdentifier>()
            while let current = pending.popLast() {
                guard seen.insert(ObjectIdentifier(current)).inserted else { continue }
                result.append(current)
                pending += (current.accessibilityChildren?() ?? []).map { $0 as AnyObject }
                pending += (current as? NSView)?.subviews ?? []
            }
            return result
        }
        func item(_ id: String) -> AnyObject? {
            for window in NSApp.windows where window.isVisible {
                if let content = window.contentView {
                    let all = descendants(content)
                    if let surface = all.first(where: {
                        ($0 as? CanvasLibraryNativeSurface)?.librarySurfaceIdentifier == id
                            && ($0 as? NSView)?.window != nil
                    }) { return surface }
                    if let item = all.filter({
                        !($0 is CanvasLibraryNativeSurface) && ($0.accessibilityIdentifier?() ?? "") == id
                    }).filter({ ($0.accessibilityFrame?() ?? .zero).width > 0 })
                        .min(by: {
                            let a = $0.accessibilityFrame?() ?? .zero, b = $1.accessibilityFrame?() ?? .zero
                            return a.width * a.height < b.width * b.height
                        }) { return item }
                }
            }
            return nil
        }
        func nativeFrame(_ item: AnyObject) -> CGRect? {
            if item is CanvasLibraryNativeSurface {
                guard let view = item as? NSView, let window = view.window else { return nil }
                let visible = view.bounds.intersection(view.visibleRect)
                guard !visible.isEmpty else { return nil }
                return window.convertToScreen(view.convert(visible, to: nil))
            }
            return item.accessibilityFrame?()
        }
        func frame(_ id: String) -> CGRect? { item(id).flatMap(nativeFrame) }
        func hover(_ id: String, inside: Bool = true) async -> Bool {
            guard let view = item("library-asset-\(id)") as? NSView, let window = view.window,
                  view.trackingAreas.contains(where: { $0.options.contains(.mouseEnteredAndExited) }),
                  let event = NSEvent.enterExitEvent(with: inside ? .mouseEntered : .mouseExited,
                    location: view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                    trackingNumber: 0, userData: nil) else { return false }
            if inside { view.mouseEntered(with: event) } else { view.mouseExited(with: event) }
            await settle()
            return true
        }
        func checkResizeCursor(_ id: String) {
            let view = NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
                .flatMap { descendants($0) }.compactMap { $0 as? HorizontalResizeCursorView }
                .first {
                    (($0 as? CanvasLibraryNativeSurface)?.librarySurfaceIdentifier == id
                        || $0.accessibilityIdentifier() == id) && $0.window != nil
                }
            guard let view, let window = view.window,
                  let event = NSEvent.mouseEvent(with: .mouseMoved,
                    location: view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0)
            else { check(false, "\(id) has a mounted native cursor surface"); return }
            view.resetCursorRects()
            view.updateTrackingAreas()
            check(view.trackingAreas.contains { $0.options.contains(.cursorUpdate) },
                  "\(id) registers native cursor tracking")
            view.cursorUpdate(with: event)
            check(NSCursor.current == NSCursor.resizeLeftRight, "\(id) presents horizontal resize cursor")
            view.beginResizeCursor()
            view.mouseExited(with: event)
            check(view.resizeCursorIsDragging && NSCursor.current == NSCursor.resizeLeftRight,
                  "\(id) preserves cursor when dragging outside handle")
            view.endResizeCursor(with: event)
            view.mouseExited(with: event)
            check(!view.resizeCursorIsDragging && NSCursor.current == NSCursor.arrow,
                  "\(id) restores arrow after drag and exit")
        }
        func click(_ id: String, flags: NSEvent.ModifierFlags = [], clicks: Int = 1) async -> Bool {
            for window in NSApp.windows where window.isVisible {
                guard let content = window.contentView,
                      let item = {
                          let all = descendants(content)
                          return all.first(where: {
                              ($0 as? CanvasLibraryNativeSurface)?.librarySurfaceIdentifier == id
                                  && ($0 as? NSView)?.window != nil
                          }) ?? all.filter({
                              !($0 is CanvasLibraryNativeSurface) && ($0.accessibilityIdentifier?() ?? "") == id
                          }).filter({ ($0.accessibilityFrame?() ?? .zero).width > 0 })
                              .min(by: {
                                  let a = $0.accessibilityFrame?() ?? .zero, b = $1.accessibilityFrame?() ?? .zero
                                  return a.width * a.height < b.width * b.height
                              })
                      }(),
                      let frame = nativeFrame(item), frame.width > 0, frame.height > 0 else { continue }
                let point = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
                window.makeKeyAndOrderFront(nil)
                if id == "canvas-library-collapse" {
                    let hit = content.hitTest(content.convert(point, from: nil))
                    NSLog("[ImageFill] control target=%@ screen=%@ point=%@ hit=%@ hitID=%@ key=%d",
                          id, NSStringFromRect(frame), NSStringFromPoint(point),
                          hit.map { NSStringFromClass(type(of: $0)) } ?? "nil",
                          hit?.accessibilityIdentifier() ?? "", window.isKeyWindow ? 1 : 0)
                }
                if clicks > 1 {
                    let hit = content.hitTest(content.convert(point, from: nil))
                    NSLog("[ImageFill] double target=%@ point=%@ hit=%@ hitID=%@",
                          id, NSStringFromPoint(point), hit.map { NSStringFromClass(type(of: $0)) } ?? "nil",
                          hit?.accessibilityIdentifier() ?? "")
                }
                for count in 1...clicks {
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: count, clickCount: count, pressure: 1) {
                            dispatch(event, to: window)
                        }
                    }
                    if count < clicks { await settle(80) }
                }
                await settle(450)
                return true
            }
            return false
        }
        func mouse(_ type: NSEvent.EventType, at point: CGPoint) {
            guard let anchor = live.inputRouter.anchorView, let window = anchor.window,
                  let event = NSEvent.mouseEvent(with: type, location: anchor.convert(point, to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { return }
            dispatch(event, to: window)
        }
        func drag(_ from: CGPoint, _ to: CGPoint) async {
            mouse(.leftMouseDown, at: from); await settle(30)
            for step in 1...12 {
                mouse(.leftMouseDragged, at: CGPoint(x: from.x + (to.x - from.x) * CGFloat(step) / 12,
                                                    y: from.y + (to.y - from.y) * CGFloat(step) / 12))
                await settle(16)
            }
            mouse(.leftMouseUp, at: to); await settle(350)
        }
        func key(_ code: UInt16, flags: NSEvent.ModifierFlags = []) async {
            guard let window = live.inputRouter.anchorView?.window,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: code == 49 ? " " : "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: code) else { return }
            dispatch(event, to: window); await settle(350)
        }
        func capture(_ name: String, panel: Bool = true) {
            guard let anchor = live.inputRouter.anchorView, let content = anchor.window?.contentView else { return }
            let rect: CGRect
            if panel {
                let screen = anchor.convert(live.libraryRect, to: content)
                rect = screen.intersection(content.bounds)
            } else { rect = content.bounds }
            guard let bitmap = content.bitmapImageRepForCachingDisplay(in: rect) else { return }
            content.cacheDisplay(in: rect, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name + ".png"))
        }
        func checkCinemapScrollbar() async {
            guard let content = live.inputRouter.anchorView?.window?.contentView,
                  let scroll = descendants(content).compactMap({ ($0 as? ScrollTrackAutoFade.Anchor)?.enclosingScrollView })
                    .first(where: { view in
                        view.hasVerticalScroller && (view.documentView?.bounds.height ?? 0) > view.contentView.bounds.height + 60
                    }), let bar = scroll.verticalScroller else {
                check(false, "Cinemap long catalogue has a mounted overlay scroller"); return
            }
            check(scroll.scrollerStyle == .overlay && bar.alphaValue < 0.1, "Cinemap overlay is hidden at rest")
            let clip = scroll.contentView
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + 60))
            scroll.reflectScrolledClipView(clip)
            await settle(250)
            check(bar.alphaValue > 0.8, "Cinemap scroller reappears only after movement")
            await settle(1050)
            check(bar.alphaValue < 0.1, "Cinemap scroller fades once movement stops")
        }
        func gridFillsViewport(dark: Bool) -> Bool {
            let width: CGFloat = 1512, height: CGFloat = 982
            let renderer = ImageRenderer(content: CanvasGridBackground(pan: CGSize(width: 9.75, height: -21.5), zoom: 0.88)
                .frame(width: width, height: height).background(CanvasSkin.void))
            renderer.scale = 2
            guard let image = renderer.cgImage else { return false }
            let pixels = NSBitmapImageRep(cgImage: image)
            func dots(_ y: Int) -> Int {
                var count = 0
                for row in y..<(y + 80) {
                    for col in stride(from: 250, to: 720, by: 2) {
                        let luma = pixels.colorAt(x: col, y: row)?.redComponent ?? 0
                        if dark ? luma > 0.055 : luma < 0.93 { count += 1 }
                    }
                }
                return count
            }
            let upper = dots(100), lower = dots(pixels.pixelsHigh - 120)
            return min(upper, lower) > 10 && Double(min(upper, lower)) / Double(max(upper, lower)) > 0.60
        }
        func finish() {
            let report: [String: Any] = ["complete": true, "passed": passed, "failures": failures,
                "geometry": measurements, "input": "mounted native AppKit events, isolated storage, actual canvas references",
                "sessionLocked": sessionLocked]
            try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("report.json"))
            NSApp.terminate(nil)
        }
        NativeAccessibilityProbe.enable()
        do {
            guard let assetPath = ProcessInfo.processInfo.environment["CLIPSLOTS_LIBRARY_ASSETS"] else {
                check(false, "fixture asset path available"); finish(); return
            }
            let assets = URL(fileURLWithPath: assetPath)
            let page = try store.specialStorage.createPage(name: "品牌短片", withDefaultGroup: false).page
            let group = try store.specialStorage.createSpecialSlot(name: "镜头参考", pageId: page.id)
            let documents = try store.specialStorage.createSpecialSlot(name: "文案与资料", pageId: page.id, parentGroupId: group.id)
            let otherPage = try store.specialStorage.createPage(name: "产品提案", withDefaultGroup: false).page
            let otherGroup = try store.specialStorage.createSpecialSlot(name: "产品参考", pageId: otherPage.id)
            do {
                _ = try store.specialStorage.moveSpecialSlot(id: group.id, parentGroupId: documents.id)
                check(false, "moving a parent into its child is rejected")
            } catch SpecialSlotError.invalidGroupParent { check(true, "moving a parent into its child is rejected") }
            do {
                _ = try store.specialStorage.moveSpecialSlot(id: documents.id, parentGroupId: otherGroup.id)
                check(false, "moving a group to another page is rejected")
            } catch SpecialSlotError.invalidGroupParent { check(true, "moving a group to another page is rejected") }
            let temporaryGroup = try store.specialStorage.createSpecialSlot(name: "临时父组", pageId: page.id, parentGroupId: group.id)
            _ = try store.specialStorage.moveSpecialSlot(id: documents.id, parentGroupId: temporaryGroup.id)
            try store.specialStorage.deleteSpecialSlot(id: temporaryGroup.id)
            check(store.specialStorage.loadIndex().specialSlots.first { $0.id == documents.id }?.parentGroupId == group.id,
                  "deleting a parent rehomes its child with unchanged identity")
            for (index, pair) in [("camera_2240x1680.jpg", "复古相机 · 主视觉"), ("shoe_2240x1680.jpg", "轻盈跑鞋"),
                                  ("space_2240x1680.jpg", "空间与材质"), ("desert_2560x1440.jpg", "荒漠远景")].enumerated() {
                let url = assets.appendingPathComponent(pair.0)
                var content = SlotContent(items: [[.init(type: "public.file-url", data: Data(url.absoluteString.utf8))]], label: pair.1)
                if index == 0 {
                    content.attachments = [
                        .init(name: "相机细节.jpg", type: .image, path: assets.appendingPathComponent("camera-detail_2240x1680.jpg").path),
                        .init(name: "拍摄说明.md", type: .file, data: Data("# 拍摄说明\n保留金属纹理，自然侧光。".utf8))
                    ]
                }
                check(store.specialStorage.set(index + 1, content: content, in: group.id), "store real image fixture \(index + 1)")
            }
            var text = SlotContent(text: "清晨的光线透过窗户，落在木质桌面上。\n镜头缓慢推进，突出材质与细节。")
            text.label = "镜头节奏与旁白"
            text.attachments = [.init(name: "布光参考.jpg", type: .image,
                path: assets.appendingPathComponent("camera-detail_2240x1680.jpg").path)]
            check(store.specialStorage.set(1, content: text, in: documents.id), "store text fixture")
            var other = SlotContent(text: "相机产品提案：机身工艺与操作体验")
            other.label = "相机产品提案"
            check(store.specialStorage.set(1, content: other, in: otherGroup.id), "store cross-page search fixture")
            let video = directory.appendingPathComponent("fixture.mp4")
            if FileManager.default.fileExists(atPath: video.path) {
                let content = SlotContent(items: [[.init(type: "public.file-url", data: Data(video.absoluteString.utf8))]], label: "16:9 视频参考")
                check(store.specialStorage.set(5, content: content, in: group.id), "store original-ratio video fixture")
            }
            store.reloadAll()
            canvas.isLibraryExpanded = true; canvas.projectHomePresented = false
            live.libraryBrowser.setPresentation(.grid)
            canvas.libraryPreferredWidth = CanvasLibraryLayout.defaultWidth
            await settle(500)
            live.libraryBrowser.navigate(page: page.id, group: nil)
            await settle(1200)
            check(live.libraryBrowser.entries.count == 6, "current page includes its two groups only")
            check(live.libraryBrowser.directoryRows.first { $0.id == documents.id }?.depth == 1,
                  "stored parent and child render in order at different depths")
            let disclosure = "slot-group-disclosure-\(group.id)"
            check(await click(disclosure) && frame("slot-group-toggle-\(documents.id)") == nil &&
                  live.libraryBrowser.entries.count == 6, "native disclosure hides child rows without filtering slots")
            check(await click(disclosure) && frame("slot-group-toggle-\(documents.id)") != nil &&
                  live.libraryBrowser.groupCounts[group.id] == 5 && live.libraryBrowser.groupCounts[documents.id] == 1,
                  "native disclosure reopens the child folder with actual slot counts")
            check(live.libraryRect == CGRect(x: 0, y: 0, width: 410, height: live.viewSize.height),
                  "first-open library is a flush full-height narrow sidebar")
            check(live.sidebarWidth == 410 && CanvasLibraryLayout.columns(width: live.libraryRect.width, previewSize: 234) == 1,
                  "first-open sidebar reserves exactly one image column")
            measurements["panel"] = [Double(live.libraryRect.minX), Double(live.libraryRect.minY), Double(live.libraryRect.width), Double(live.libraryRect.height)]
            check(frame("library-theme-toggle") == nil, "library header has no local appearance toggle")
            for window in NSApp.windows where window.isVisible {
                guard let content = window.contentView else { continue }
                for object in descendants(content) {
                    guard let surface = object as? CanvasLibraryNativeSurface, let view = object as? NSView else { continue }
                    NSLog("[ImageFill] surface %@ class=%@ bounds=%@ frame=%@ visible=%@ window=%d AX=%@",
                          surface.librarySurfaceIdentifier, NSStringFromClass(type(of: view)),
                          NSStringFromRect(view.bounds), NSStringFromRect(view.frame),
                          NSStringFromRect(view.visibleRect), view.window?.windowNumber ?? -1,
                          view.accessibilityIdentifier() ?? "")
                }
            }
            for theme in ["light", "dark"] {
                UserDefaults.standard.set(theme, forKey: AppearanceDefaults.key)
                NSApp.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
                await settle(500)
                capture("library-" + theme)
                capture("canvas-" + theme, panel: false)
                check(gridFillsViewport(dark: theme == "dark"),
                      "\(theme) canvas grid has matching dots in the top and bottom bands at 1512 x 982")
                if let search = frame("library-search-well") {
                    check(abs(search.width - 378) < 1 && abs(search.height - 36) < 1,
                          "\(theme) search has its own full-width 36pt row")
                    measurements["search-" + theme] = [Double(search.width), Double(search.height)]
                    if let panel = item("canvas-library-window").flatMap(nativeFrame),
                       let close = frame("canvas-library-collapse"),
                       let expand = frame("workspace-assets-maximize"),
                       let segment = frame("workspace-assets-source-canvas"),
                       let viewport = frame("library-scroll-extent"),
                       let field = frame("library-search-field") {
                        check(panel.contains(search) && abs(search.minX - panel.minX - 16) < 1
                              && close.minY > segment.maxY && segment.minY > search.maxY
                              && expand.maxX <= close.minX + 1 && search.contains(field),
                              "\(theme) heading, source, and search stay in separate rows with two working controls")
                        check(abs(viewport.minY - panel.minY) < 1, "\(theme) browse area reaches the panel bottom without a footer")
                    } else { check(false, "\(theme) compact sidebar has measured bounds") }
                } else { check(false, "\(theme) search has native measured frame") }
            }
            let dockedWidth = live.libraryRect.width
            let dockedSelection = live.libraryBrowser.groupID
            check(await click("workspace-assets-maximize") && canvas.isLibraryMaximized &&
                  abs(live.libraryRect.width - live.viewSize.width) < 1 &&
                  frame("canvas-library-resize") == nil,
                  "asset heading expands to the complete workspace width")
            capture("assets-expanded", panel: false)
            check(await click("workspace-assets-maximize") && !canvas.isLibraryMaximized &&
                  live.libraryRect.width == dockedWidth && live.libraryBrowser.groupID == dockedSelection,
                  "restore returns to the previous width and selected directory")
            let textID = CanvasNode.makeId(groupId: documents.id, slot: 1)
            live.libraryBrowser.navigate(page: page.id, group: documents.id)
            await settle(650)
            if let entry = live.libraryBrowser.entries.first(where: { $0.id == textID }),
               let card = frame("library-asset-\(textID)") {
                check(entry.summary.cover == nil && entry.summary.preview.hasPrefix("清晨的光线") &&
                      entry.summary.attachments.first?.canvasIsImageLike == true,
                      "text slot card previews its stored body instead of its image attachment")
                _ = await hover(textID, inside: false)
                check(frame("library-location-\(textID)") == nil && frame("library-title-\(textID)") == nil &&
                      frame("library-attachments-\(textID)") == nil,
                      "idle text card has no location, title, or attachment controls")
                capture("library-text-idle-dark")
                check(await hover(textID), "text card registers native hover tracking")
                if let location = frame("library-location-\(textID)"),
                   let title = frame("library-title-\(textID)"),
                   let attachment = frame("library-attachments-\(textID)") {
                    check(card.contains(location) && card.contains(title) && card.contains(attachment) &&
                          location.midY > card.midY && title.midY < card.midY && title.maxX <= attachment.minX,
                          "hover puts the path at top left and keeps title and attachments inside the card")
                } else { check(false, "hover mounts the path, title, and attachment controls") }
                capture("library-text-hover-dark")
                UserDefaults.standard.set("light", forKey: AppearanceDefaults.key)
                NSApp.appearance = NSAppearance(named: .aqua)
                await settle(450)
                capture("library-text-hover-light")
                _ = await hover(textID, inside: false)
                capture("library-text-idle-light")
                check(frame("library-location-\(textID)") == nil && frame("library-title-\(textID)") == nil &&
                      frame("library-asset-\(textID)") == card,
                      "pointer exit hides metadata without moving or resizing the preview")
                check(await click("library-asset-\(textID)", clicks: 2) &&
                      live.libraryBrowser.preview?.content.plainText == text.plainText &&
                      live.libraryBrowser.preview?.attachment == nil && live.libraryBrowser.preview?.fileURL == nil,
                      "native text slot preview opens the full body rather than the attached image")
                live.libraryBrowser.preview = nil
                UserDefaults.standard.set("dark", forKey: AppearanceDefaults.key)
                NSApp.appearance = NSAppearance(named: .darkAqua)
            } else { check(false, "text card with an image attachment is mounted") }
            live.libraryBrowser.navigate(page: page.id, group: nil)
            await settle(500)
            checkResizeCursor("canvas-library-resize")
            check(frame("library-page-\(page.id)") != nil && frame("library-group-all") != nil,
                  "pages and groups stay visible at single-column width")
            check(await click("library-page-\(otherPage.id)") && live.libraryBrowser.pageID == otherPage.id,
                  "single-column directory switches pages directly")
            check(await click("library-page-\(page.id)") && live.libraryBrowser.pageID == page.id,
                  "single-column directory returns to original page")
            if let owner = WorkspaceProjectSidebarProbeBridge.current {
                owner.sidebarCollapsed = false
                await settle()
                checkResizeCursor("workspace-project-sidebar-resize")
                let oldWidth = owner.sidebarWidth
                if let view = item("workspace-project-sidebar-resize") as? NSView, let window = view.window {
                    let from = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                    for (type, x) in [(NSEvent.EventType.leftMouseDown, from.x),
                                      (.leftMouseDragged, from.x + 40), (.leftMouseUp, from.x + 40)] {
                        if let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: from.y),
                            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
                            dispatch(event, to: window)
                            await settle(35)
                        }
                    }
                    check(abs(owner.sidebarWidth - min(420, oldWidth + 40)) < 1,
                          "native project sidebar drag applies window-coordinate delta")
                    owner.sidebarWidth = oldWidth
                } else { check(false, "project sidebar resize surface is mounted") }
                for _ in 0..<30 where !owner.regressionSidebarReady { await settle(100) }
                if let web = owner.regressionSidebarWebView, owner.regressionSidebarReady {
                    canvas.isLibraryExpanded = false
                    await settle()
                    do {
                        let clicked = try await web.evaluateJavaScript("""
                            (() => { const button = document.querySelector('[data-kind="assets"]');
                            if (!button) return false; button.click(); return true; })()
                            """) as? Bool
                        await settle(500)
                        let expanded = try await web.evaluateJavaScript(
                            "document.querySelector('[data-kind=\"assets\"]')?.getAttribute('aria-expanded')") as? String
                        check(clicked == true && owner.sidebarCollapsed && expanded == "true",
                              "actual asset-library navigation collapses the project sidebar and marks assets expanded")
                        check(canvas.isLibraryExpanded && !canvas.projectHomePresented,
                              "actual asset-library navigation opens library canvas")
                    } catch { check(false, "asset navigation JavaScript completed: \(error)") }
                } else { check(false, "project sidebar WebKit document is ready") }
            } else { check(false, "mounted project sidebar exposes its owner for native verification") }
            canvas.libraryPreferredWidth = 656
            await settle(500)
            guard live.libraryBrowser.entries.count >= 2 else {
                check(false, "mounted browser has image entries before interaction"); finish(); return
            }
            let first = live.libraryBrowser.entries[0], second = live.libraryBrowser.entries[1]
            let beforeNodes = canvas.nodes.count
            let panelBeforeSwitch = live.libraryRect
            let gridFirst = frame("library-asset-\(first.id)")
            let gridSecond = frame("library-asset-\(second.id)")
            capture("library-mode-grid")
            check(await click("library-mode-list") && live.libraryBrowser.presentation == .list,
                  "native list button immediately activates the compact view")
            if let rowA = frame("library-asset-\(first.id)"), let rowB = frame("library-asset-\(second.id)") {
                check(gridFirst?.midY == gridSecond?.midY && rowA.minX == rowB.minX && rowA.midY > rowB.midY &&
                      abs(rowA.height - 44) < 1 && abs(rowA.width - 480) < 1 &&
                      live.libraryRect == panelBeforeSwitch,
                      "list arranges the same assets in full-width rows without changing panel width")
            } else { check(false, "both compact rows are mounted") }
            check(CanvasLibraryBrowser().presentation == .list, "the last mode is restored for a new browser")
            capture("library-mode-list")
            _ = await click("library-asset-\(first.id)")
            await key(125)
            check(live.libraryBrowser.selection == [second.id], "down arrow advances by one asset in list view")
            check(await click("library-asset-\(second.id)", clicks: 2) && live.libraryBrowser.preview?.entry.id == second.id,
                  "double-clicking a list row opens the same full preview")
            live.libraryBrowser.preview = nil
            await settle(500)
            if let row = frame("library-asset-\(second.id)"), let anchor = live.inputRouter.anchorView, let window = anchor.window {
                let start = anchor.convert(window.convertPoint(fromScreen: .init(x: row.midX, y: row.midY)), from: nil)
                let point = CGPoint(x: live.libraryRect.maxX + 200, y: 322)
                await drag(start, point)
                check(canvas.nodes.count == beforeNodes + 1 && canvas.node(id: second.id)?.frame.size ==
                      CanvasNodeSizing.initialSize(for: .slot),
                      "a drag from a list row creates the same full-size slot reference")
                await key(6, flags: [.command])
                check(canvas.nodes.count == beforeNodes, "undo removes the reference created from list view")
            } else { check(false, "the list row has a native drag surface") }
            live.libraryBrowser.select(second)
            check(await click("library-mode-grid") && live.libraryBrowser.presentation == .grid &&
                  live.libraryBrowser.selection == [second.id] && frame("library-asset-\(second.id)")?.size == gridSecond?.size,
                  "grid restores original card geometry and keeps the selected asset")
            live.libraryBrowser.clear()
            await settle()
            check(await click("library-asset-\(first.id)") && live.libraryBrowser.selection == [first.id],
                  "native click selects an image without selecting canvas behind it")
            capture("library-selected")
            // The modifier is read from the current event, not global hardware state.
            check(await click("library-asset-\(second.id)", flags: [.command]) && live.libraryBrowser.selection.count == 2,
                  "native command click retains two library identities")
            capture("library-multi")
            check(await click("library-reference-center") && canvas.nodes.count == beforeNodes + 2,
                  "native multi-reference action creates both nodes")
            let ids = Set([first.id, second.id])
            check(canvas.selectedNodeIds == ids, "multi-reference selects the exact referenced slots")
            let posterSize = CanvasNodeSizing.initialSize(for: .video)
            check(ids.allSatisfy { canvas.node(id: $0)?.frame.size == posterSize },
                  "multi-reference uses the full 16:9 slot poster for each new node")
            check(canvas.nodes.filter { ids.contains($0.id) }.allSatisfy {
                !live.libraryRect.contains(CanvasGeometry.screenPoint(canvas: .init(x: $0.x + $0.width / 2, y: $0.y + $0.height / 2), pan: live.pan, zoom: live.zoom))
             }, "references are visible beside library sidebar")
            await key(6, flags: [.command])
            check(canvas.nodes.count == beforeNodes, "one undo removes the entire multi-reference operation")
            if live.libraryBrowser.entries.count >= 4 {
                let third = live.libraryBrowser.entries[2]
                _ = await click("library-asset-\(first.id)")
                check(await click("library-asset-\(third.id)", flags: [.shift])
                    && live.libraryBrowser.selection.count == 3, "native shift click selects the contiguous range")
                await key(124)
                check(live.libraryBrowser.selection.count == 1
                    && live.libraryBrowser.selection.contains(live.libraryBrowser.entries[3].id),
                    "right arrow navigates according to grid order")
                live.libraryBrowser.select(first)
                await settle(500)
                check(await click("library-asset-\(first.id)", clicks: 2)
                    && live.libraryBrowser.preview?.entry.id == first.id, "native double click opens full image preview")
                live.libraryBrowser.preview = nil
                await settle(500)
            }
            live.libraryBrowser.select(first)
            _ = await hover(first.id)
            capture("library-image-hover")
            check(await click("library-attachments-\(first.id)") && live.libraryBrowser.attachmentEntryID == first.id,
                  "attachment capsule opens only on click")
            capture("library-attachments")
            if let document = first.summary.attachments.first(where: { $0.name.hasSuffix(".md") }) {
                check(await click("library-attachment-open-\(document.id)")
                    && live.libraryBrowser.preview?.attachment?.id == document.id
                    && live.libraryBrowser.preview?.text?.contains("保留金属纹理") == true,
                    "native attachment click previews full stored Markdown text")
                capture("library-document-preview", panel: false)
                live.libraryBrowser.preview = nil
                await settle(500)
                _ = await hover(first.id)
                _ = await click("library-attachments-\(first.id)")
                check(await click("library-attachment-reference-\(document.id)"), "native attachment reference button receives click")
                await settle(900)
                check(canvas.nodes.count == beforeNodes + 1
                    && store.specialStorage.get(1, in: group.id).attachments.count == 2,
                    "independent attachment reference creates a node and preserves its original slot")
                await key(6, flags: [.command])
                check(canvas.nodes.count == beforeNodes, "one undo removes the independent attachment reference")
            }
            _ = await hover(first.id, inside: false)
            live.libraryBrowser.attachmentEntryID = nil
            live.libraryBrowser.select(first)
            await settle()
            await key(49)
            check(live.libraryBrowser.preview?.entry.id == first.id && !live.inputRouter.regressionSpaceHeld,
                  "space opens library preview without enabling canvas hand")
            capture("library-preview", panel: false)
            live.libraryBrowser.preview = nil
            await settle()
            live.libraryBrowser.query = "相机"
            await settle(500)
            check(live.libraryBrowser.entries.count == 2 && Set(live.libraryBrowser.entries.map(\.pageID)).count == 2,
                  "global search finds matching slots across pages")
            capture("library-global-search")
            let searchedIDs = live.libraryBrowser.entries.map(\.id)
            check(await click("library-mode-list") && live.libraryBrowser.query == "相机" &&
                  live.libraryBrowser.entries.map(\.id) == searchedIDs,
                  "switching presentations preserves the global query and its results")
            _ = await click("library-mode-grid")
            live.libraryBrowser.navigate(page: page.id, group: live.libraryBrowser.privateGroup)
            live.libraryBrowser.query = "相机"
            await settle(500)
            check(live.libraryBrowser.entries.count == 2, "global search from unfiled still searches every page")
            live.libraryBrowser.scope = .currentGroup
            live.libraryBrowser.groupID = group.id; live.libraryBrowser.refresh()
            await settle(500)
            check(live.libraryBrowser.entries.count == 1 && live.libraryBrowser.entries.first?.groupID == group.id,
                  "group search excludes another page")
            live.libraryBrowser.query = "不存在的关键词"
            await settle(500)
            check(live.libraryBrowser.entries.isEmpty, "empty search shows no stale cards")
            capture("library-empty")
            live.libraryBrowser.navigate(page: page.id, group: group.id)
            canvas.clearSelection()
            await settle(500)
            let oldFrame = live.libraryRect
            await drag(CGPoint(x: oldFrame.minX + 90, y: oldFrame.minY + CinemapDesktopChrome.headerHeight + 22),
                       CGPoint(x: oldFrame.minX + 180, y: oldFrame.minY + CinemapDesktopChrome.headerHeight + 66))
            check(live.libraryRect == oldFrame, "header drag keeps library docked to the window edge")
            check(!live.isCanvasSurface(at: CGPoint(x: live.libraryRect.midX, y: live.libraryRect.midY)), "library sidebar owns its pointer bounds")
            let moved = live.libraryRect
            await drag(CGPoint(x: moved.maxX - 4, y: moved.midY),
                       CGPoint(x: moved.maxX + 130, y: moved.midY - 40))
            check(live.libraryRect.width > moved.width + 100 && live.libraryRect.height == moved.height,
                  "native right-edge drag changes width while keeping full height")
            let divider = live.libraryRect
            // The empty canvas centers its starter tiles beside the library.
            // Sample the same resize edge above those tiles.
            let edgeY = divider.minY + divider.height / 4
            let outside = CGPoint(x: divider.maxX + 13, y: edgeY)
            let exposed = CGPoint(x: divider.maxX + 22, y: edgeY)
            let midpoint = CGPoint(x: exposed.x, y: divider.midY)
            let midpointControls = live.activeControlRegions.filter { $0.value.contains(midpoint) }.keys.sorted()
            NSLog("[ImageFill] resize edge sample=%@ midpoint controls=%@",
                  NSStringFromPoint(exposed), midpointControls.joined(separator: ","))
            check(!live.isCanvasSurface(at: outside), "canvas yields the resize strip outside the panel")
            check(live.isCanvasSurface(at: exposed),
                  "canvas stays interactive just beyond the resize strip")
            await drag(outside, CGPoint(x: outside.x + 42, y: outside.y))
            check(abs(live.libraryRect.width - divider.width - 42) < 1, "resize starts 13pt outside the visible edge")
            let inner = CGPoint(x: live.libraryRect.maxX - 9, y: live.libraryRect.midY)
            let innerWidth = live.libraryRect.width
            await drag(inner, CGPoint(x: inner.x - 30, y: inner.y))
            check(abs(live.libraryRect.width - innerWidth + 30) < 1, "resize starts 9pt inside the visible edge")
            let vertical = CGPoint(x: live.libraryRect.maxX + 6, y: live.libraryRect.midY)
            let verticalWidth = live.libraryRect.width
            await drag(vertical, CGPoint(x: vertical.x, y: vertical.y + 64))
            check(live.libraryRect.width == verticalWidth, "vertical motion in the strip does not resize the panel")
            let keyboardWidth = live.libraryRect.width
            _ = await click("canvas-library-resize")
            await key(124)
            check(abs(live.libraryRect.width - keyboardWidth - 16) < 1, "focused native resize handle supports 16pt keyboard adjustment")
            canvas.libraryPreferredWidth = CanvasLibraryLayout.defaultWidth; await settle()
            check(CanvasLibraryLayout.columns(width: live.libraryRect.width, previewSize: 234) == 1, "compact width renders one fixed column")
            capture("library-compact")
            var previewSizes: [CGSize] = []
            for width: CGFloat in [410, 656, 928] {
                canvas.libraryPreferredWidth = width
                await settle()
                check(frame("library-group-all") != nil, "group directory stays mounted at \(width)pt")
                if let card = frame("library-asset-\(first.id)") {
                    previewSizes.append(card.size)
                    check(abs(card.width - 234) < 1, "native card stays 234pt at \(width)pt")
                    measurements["card-\(Int(width))"] = [Double(card.width), Double(card.height)]
                    if width == CanvasLibraryLayout.defaultWidth, let panel = frame("canvas-library-window") {
                        let trailing = panel.maxX - card.maxX
                        check(abs(trailing - 12) < 1, "default sidebar leaves only 12pt after the preview")
                        measurements["right-padding-default"] = [Double(trailing)]
                    }
                } else { check(false, "native card is measured at \(width)pt") }
            }
            check(previewSizes.count == 3 && previewSizes.allSatisfy { $0 == previewSizes.first },
                  "single double and triple columns retain identical native card dimensions")
            canvas.libraryPreferredWidth = 928; await settle()
            check(CanvasLibraryLayout.columns(width: live.libraryRect.width, previewSize: 234) == 3, "wide width renders three fixed columns")
            capture("library-wide")
            canvas.libraryPreferredWidth = 656
            await settle(500)
            if let anchor = live.inputRouter.anchorView, let window = anchor.window,
               let a = frame("library-asset-\(first.id)"),
               let b = frame("library-asset-\(second.id)") {
                func point(_ rect: CGRect) -> CGPoint {
                    anchor.convert(window.convertPoint(fromScreen: .init(x: rect.midX, y: rect.midY)), from: nil)
                }
                live.libraryBrowser.select(first)
                let ap = point(a), bp = point(b)
                measurements["reorder-source"] = [Double(ap.x), Double(ap.y)]
                measurements["reorder-destination"] = [Double(bp.x), Double(bp.y)]
                NSLog("[ImageFill] native reorder source=%@ destination=%@ first=%@ second=%@",
                      NSStringFromPoint(ap), NSStringFromPoint(bp), first.id, second.id)
                await drag(ap, bp)
                check(store.specialStorage.get(1, in: group.id).label == second.summary.label
                    && store.specialStorage.get(2, in: group.id).attachments.count == 2,
                    "native same-group drag swaps complete slot contents")
                await settle(500)
                await drag(point(a), point(b))
                check(store.specialStorage.get(1, in: group.id).label == first.summary.label
                    && store.specialStorage.get(1, in: group.id).attachments.count == 2,
                    "reverse reorder restores body identity and attachments")
                await settle(500)
            } else { check(false, "reorder has measured native image frames") }
            guard let anchor = live.inputRouter.anchorView, let window = anchor.window,
                  let assetFrame = frame("library-asset-\(first.id)") else {
                check(false, "image drag has measured native card frame"); finish(); return
            }
            let from = anchor.convert(window.convertPoint(fromScreen: .init(x: assetFrame.midX, y: assetFrame.maxY - 80)), from: nil)
            let destination = CGPoint(x: live.libraryRect.maxX + 220, y: 340)
            live.libraryBrowser.select(first)
            await drag(from, destination)
            check(canvas.node(id: first.id) != nil && canvas.nodes.count == beforeNodes + 1,
                  "native image drag creates one referenced node at canvas drop")
            check(store.specialStorage.get(1, in: group.id).attachments.count == 2,
                  "reference drag preserves original slot and attachments")
            await settle(500)
            if let node = canvas.node(id: first.id) {
                check(node.frame.size == posterSize &&
                      live.contentSnapshots.entry(node)?.posterBodyFiles.first?.canvasIsImageLike == true &&
                      live.renderAttachments(for: node).count == 2 &&
                      frame("slot-gallery-cover-\(node.id)") != nil,
                      "native image drop shows the body image and keeps the stored input attachments separate")
            } else { check(false, "image poster is mounted after drag") }
            if let groupFrame = frame("slot-group-toggle-\(group.id)") {
                let groupPoint = anchor.convert(window.convertPoint(fromScreen: .init(x: groupFrame.midX, y: groupFrame.midY)), from: nil)
                await drag(groupPoint, destination)
                await settle(900)
                let expected = Set((1...5).map { CanvasNode.makeId(groupId: group.id, slot: $0) })
                check(expected.isSubset(of: Set(canvas.nodes.map(\.id)))
                    && canvas.groups.contains(where: { expected.isSubset(of: Set($0.nodeIDs)) }),
                    "native directory drag references and groups every occupied slot")
                check(expected.allSatisfy { canvas.node(id: $0)?.frame.size == posterSize },
                      "whole-group drag lays out the full video-size slot posters immediately")
                await key(6, flags: [.command])
                check(canvas.nodes.count == beforeNodes + 1 && canvas.node(id: first.id) != nil,
                    "one undo restores the canvas state before whole-group drag")
            } else { check(false, "whole-group drag has mounted native directory bounds") }
            let blankCandidates = stride(from: 120.0, to: Double(live.viewSize.height - 120), by: 80).flatMap { y in
                stride(from: Double(live.libraryRect.maxX + 40), to: Double(live.viewSize.width - 40), by: 80)
                    .map { x in CGPoint(x: x, y: y) }
            }
            guard let blank = blankCandidates.first(where: {
                live.isCanvasSurface(at: $0) && !live.canvasOverlayContains($0) && live.nodeBody(at: $0) == nil
            }) else {
                check(false, "canvas has an actual uncovered blank point"); finish(); return
            }
            NSLog("[ImageFill] blank point=%@ surface=%d overlay=%d controlHits=%@ collapse=%@",
                  NSStringFromPoint(blank), live.isCanvasSurface(at: blank) ? 1 : 0,
                  live.canvasOverlayContains(blank) ? 1 : 0,
                  live.activeControlRegions.filter { $0.value.contains(blank) }.keys.sorted().joined(separator: ","),
                  frame("canvas-library-collapse").map { NSStringFromRect($0) } ?? "nil")
            capture("canvas-before-clear", panel: false)
            mouse(.leftMouseDown, at: blank); mouse(.leftMouseUp, at: blank); await settle()
            check(live.libraryBrowser.selection.isEmpty && canvas.selectedNodeIds.isEmpty,
                  "canvas blank click clears library and canvas selections")
            check(await click("canvas-library-collapse") && !canvas.isLibraryExpanded, "close button collapses library sidebar")
            check(WorkspaceProjectSidebarProbeBridge.current?.sidebarCollapsed == false,
                  "closing assets expands the project sidebar again")
            check(frame("canvas-library-expand") == nil, "closed library has no canvas shortcut")
            canvas.projectNavigationRequest = .init(action: "assets", projectID: "", name: "")
            await settle()
            check(canvas.isLibraryExpanded, "sidebar navigation reopens the docked library")
            await key(3, flags: [.command])
            check(live.libraryBrowser.ownsKeyboard, "command F restores library search focus")
            live.libraryBrowser.navigate(page: page.id, group: group.id)
            canvas.libraryPreferredWidth = 928
            await settle(750)
            let videoID = CanvasNode.makeId(groupId: group.id, slot: 5)
            if let entry = live.libraryBrowser.entries.first(where: { $0.id == videoID }),
               let target = frame("library-asset-\(videoID)") {
                live.libraryBrowser.select(entry)
                let p = anchor.convert(window.convertPoint(fromScreen: .init(x: target.midX, y: target.midY)), from: nil)
                let drop = CGPoint(x: live.libraryRect.maxX + 195, y: 300)
                await drag(p, drop)
                await settle(650)
                if let node = canvas.node(id: videoID),
                   let cover = live.contentSnapshots.entry(node)?.posterBodyFiles.first {
                    check(node.kind == .slot && node.frame.size == posterSize && cover.canvasIsVideoLike &&
                          live.renderAttachments(for: node).isEmpty &&
                          frame("slot-gallery-cover-\(videoID)") != nil &&
                          frame("slot-add-media-\(videoID)") == nil,
                          "video stored only in the slot body mounts the new 16:9 gallery instead of an empty plus card")
                    canvas.isLibraryExpanded = false
                    await settle(600)
                    _ = live.handleKeyAction(.fitSelection)
                    await settle(700)
                    let clickedCover = await click("slot-gallery-cover-\(videoID)")
                    check(clickedCover && live.debugPreviewAttachmentID == cover.id &&
                          store.specialStorage.get(5, in: group.id).attachments.isEmpty,
                          "native cover click opens the original video without copying it into the input list")
                    _ = live.handleKeyAction(.cancel)
                    canvas.clearSelection()
                    await settle(500)
                    capture("library-video-slot-drop", panel: false)
                } else { check(false, "native video drag reads the stored body file") }
            } else { check(false, "video-only library row is mounted for drag") }
            let sharedAssets = live.workspaceAssets
            let assetRoot = canvas.projectHomeInput().root
            sharedAssets.connect(root: assetRoot)
            let screenshot = assets.appendingPathComponent("camera-detail_2240x1680.jpg")
            let added = try sharedAssets.register([screenshot], exported: true)
            let duplicate = try sharedAssets.register([screenshot], exported: true)
            let mirror = WorkspaceAssets()
            mirror.connect(root: assetRoot)
            check(added == 1 && duplicate == 0 && mirror.localFiles.first?.file == screenshot &&
                  mirror.localFiles.first?.category == .screenshot,
                  "Cinemap export registers a recoverable original file link and skips duplicates")
            canvas.isLibraryExpanded = true
            canvas.libraryPreferredWidth = CanvasLibraryLayout.defaultWidth
            live.libraryBrowser.navigate(page: page.id, group: documents.id)
            await settle()
            let beforeSwitchProject = canvas.activeProjectId
            let beforeSwitchNodes = Set(canvas.nodes.map(\.id))
            check(await click("workspace-assets-source-cinemap") && sharedAssets.source == .cinemap &&
                  canvas.activeProjectId == beforeSwitchProject && Set(canvas.nodes.map(\.id)) == beforeSwitchNodes &&
                  frame("cinemap-asset-search") != nil,
                  "switching to Cinemap assets keeps the exact Canvas workspace and project")
            for _ in 0..<25 where sharedAssets.catalogue.isEmpty { await settle(240) }
            check(sharedAssets.catalogue.contains { $0.category == .templates && $0.starter != nil },
                  "Cinemap source lists actual bundled whitebox templates")
            if let error = sharedAssets.loadError { NSLog("[ImageFill] Cinemap catalogue %@", error) }
            await checkCinemapScrollbar()
            check(await click("cinemap-asset-category-screenshot") && sharedAssets.items.count == 1,
                  "Cinemap screenshot filter isolates the real exported file")
            capture("workspace-assets-cinemap-dark", panel: false)
            if let fileItem = sharedAssets.items.first {
                let beforeImport = Set(canvas.nodes.map(\.id))
                let clicked = await click("cinemap-asset-add-\(fileItem.id)")
                await settle(650)
                let newNodes = canvas.nodes.filter { !beforeImport.contains($0.id) }
                check(clicked && newNodes.count == 1 && newNodes.first?.kind == .image &&
                      newNodes.first.map { !live.renderAttachments(for: $0).isEmpty } == true,
                      "adding a Cinemap screenshot creates a real Canvas image node with media")
            }
            check(await click("workspace-assets-source-canvas") && live.libraryBrowser.groupID == documents.id,
                  "switching back to Canvas source restores its folder without moving the workspace")
            if let generated = canvas.nodes.last(where: { $0.kind == .image }),
               let attachment = live.renderAttachments(for: generated).first {
                let materialsTab = frame("canvas-assets-tab-library"), templatesTab = frame("canvas-assets-tab-templates")
                let historyTab = frame("canvas-assets-tab-history")
                check(materialsTab != nil && templatesTab != nil && historyTab != nil &&
                      materialsTab!.midX < templatesTab!.midX && templatesTab!.midX < historyTab!.midX,
                      "asset tabs order Materials, Workflows, then Generation History")
                let records = GenerationRunStore(root: assetRoot)
                let snapshot = CanvasWorkflowSnapshot(projectID: canvas.activeProjectId, facts: [], edges: [],
                    selectionIDs: [], models: [])
                let run = GenerationRunContext(snapshot: snapshot, node: generated, resourceIDs: [:])
                let request = GenerationRequestRecord(CrateImageRequest(model: "seedream45",
                    prompt: "本地历史校验"), resourceIDs: [:])
                let attempt = try records.beginAttempt(context: run, requested: request, effective: request)
                try records.finishAttempt(context: run, attemptID: attempt, status: .accepted, taskID: "fixture-history-239")
                try records.updateTask(project: canvas.activeProjectId, taskID: "fixture-history-239",
                    outcome: "succeeded", outputIDs: [attachment.id.uuidString])
                func fixtureHistory(_ label: String, task: String) throws -> GenerationRunStore.HistoryOutput {
                    let receipt = GenerationRunContext(snapshot: snapshot, node: generated, resourceIDs: [:])
                    let value = GenerationRequestRecord(CrateImageRequest(model: "seedream45", prompt: label), resourceIDs: [:])
                    let ticket = try records.beginAttempt(context: receipt, requested: value, effective: value)
                    try records.finishAttempt(context: receipt, attemptID: ticket, status: .accepted, taskID: task)
                    try records.updateTask(project: receipt.projectID, taskID: task, outcome: "succeeded",
                                           outputIDs: [attachment.id.uuidString])
                    return .init(projectID: receipt.projectID, runID: receipt.runID, attachmentID: attachment.id)
                }
                let second = try fixtureHistory("本地历史 · 第二项", task: "fixture-history-second-240")
                let outside = try fixtureHistory("其他素材 · 保留", task: "fixture-history-keep-240")
                check(await click("canvas-assets-tab-history") && frame("canvas-history-search") != nil &&
                      frame("canvas-history-item") != nil, "generation history displays a real stored output")
                check(await click("canvas-history-filter-video") && frame("canvas-history-item") == nil,
                      "history filters media by type")
                check(await click("canvas-history-filter-image") && frame("canvas-history-item") != nil &&
                      frame("canvas-history-view-list") != nil, "image filter restores the output and list layout is available")
                _ = await click("canvas-history-view-list")
                sharedAssets.historyQuery = "本地历史"
                await settle()
                check(frame("canvas-history-item") != nil, "history search uses the saved request's prompt")
                capture("canvas-history-local", panel: false)
                let beforeReuse = Set(canvas.nodes.map(\.id))
                _ = await click("canvas-history-select")
                _ = await click("canvas-history-item")
                _ = await click("canvas-history-use-selection")
                if let reused = canvas.nodes.first(where: { !beforeReuse.contains($0.id) }) {
                    let stored = store.canvasStorage(groupId: reused.groupId).get(reused.slot, in: reused.groupId)
                    check(reused.kind == .image && stored.attachments.first?.name == attachment.name,
                          "history reuses the actual managed binary as an image with its original name")
                } else { check(false, "selected history output can be added back to the current canvas") }
                canvas.updateNode(id: generated.id) {
                    $0.mediaRole = .generation
                    $0.outputAttachmentIds = [attachment.id.uuidString]
                }
                if let textNode = live.createNode(kind: .text, at: CGPoint(x: 420, y: 280),
                    parentNodeId: nil, beginEditing: false, quiet: true),
                   let group = canvas.groupNodes([textNode.id, generated.id], name: "双节点工作流"),
                   canvas.connect(from: textNode.id, to: generated.id) == nil {
                    var template = try live.groupWorkflow(group)
                    let image = template.graph.nodes.first { $0.configuration.kind == .image }!
                    // 2.17.239 allowed a saved prompt edge to target an upload-only image.
                    if let index = template.graph.nodes.firstIndex(where: { $0.id == image.id }) {
                        template.graph.nodes[index].configuration.mediaRole = .source
                    }
                    template.graph.variables = [.init(name: "待补参考图", kind: .images,
                                                      bindings: [.init(nodeID: image.id, field: .images)])]
                    let pending = try template.instantiate(values: [:]).issues
                    check(!pending.isEmpty, "saved workflow includes a required reference without a default")
                    _ = try WorkflowSkillStore(root: assetRoot).save(template)
                    let before = canvas.nodes.count, oldEdges = Set(canvas.edges.map(\.id))
                    let ordinaryWindows = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
                    if let web = WorkspaceProjectSidebarProbeBridge.current?.regressionSidebarWebView {
                        let label = try await web.evaluateJavaScript("""
                            (() => { const row = document.querySelector('button[data-kind="templates"]');
                            const label = row?.querySelector('[data-copy="templates"]')?.textContent.trim();
                            row?.click(); return label; })()
                            """) as? String
                        for _ in 0..<20 where frame("canvas-template-item") == nil { await settle(100) }
                        check((label == "工作流" || label == "Workflows") && sharedAssets.canvasTab == .templates &&
                              frame("canvas-template-item") != nil,
                              "the sidebar Workflows entry opens the same asset pane and shows the saved group")
                    } else { check(false, "sidebar Workflows entry is mounted") }
                    check(await click("canvas-template-item") && frame("canvas-template-use") != nil &&
                          frame("canvas-workflow-graph-preview") != nil,
                          "choosing a workflow shows its graph and Add to Canvas in the asset pane")
                    capture("canvas-workflow-preview", panel: false)
                    _ = await click("canvas-template-use")
                    for _ in 0..<16 where canvas.nodes.count == before { await settle(120) }
                    let newEdge = canvas.edges.first { !oldEdges.contains($0.id) }
                    check(canvas.activeProjectId == beforeSwitchProject && canvas.nodes.count == before + 2 &&
                          canvas.node(id: newEdge?.fromNodeId ?? "")?.kind == .text &&
                          canvas.node(id: newEdge?.toNodeId ?? "")?.canGenerate == true &&
                          canvas.groups.first(where: { $0.id == canvas.selectedGroupID })?.workflowSkillID == template.id &&
                          Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber)).isSubset(of: ordinaryWindows),
                          "one press adds the editable workflow with its required reference pending and no intermediate window")
                    let firstGroupID = canvas.selectedGroupID
                    let firstBounds = canvas.groups.first { $0.id == firstGroupID }.flatMap {
                        CanvasGroupGeometry.frame($0, nodes: canvas.nodes)
                    }
                    _ = await click("canvas-template-use")
                    for _ in 0..<16 where canvas.nodes.count < before + 4 { await settle(120) }
                    let secondGroup = canvas.groups.first { $0.id == canvas.selectedGroupID }
                    let secondBounds = secondGroup.flatMap { CanvasGroupGeometry.frame($0, nodes: canvas.nodes) }
                    check(canvas.nodes.count == before + 4 && secondGroup?.workflowSkillID == template.id &&
                          secondGroup?.id != firstGroupID && firstBounds != nil && secondBounds != nil &&
                          firstBounds!.origin != secondBounds!.origin,
                          "the same legacy workflow adds twice, with a different group and placement")
                    if let itemFrame = frame("canvas-template-item"),
                       let workflowAnchor = live.inputRouter.anchorView, let workflowWindow = workflowAnchor.window {
                        let start = workflowAnchor.convert(workflowWindow.convertPoint(fromScreen:
                            CGPoint(x: itemFrame.midX, y: itemFrame.midY)), from: nil)
                        let drop = CGPoint(x: live.libraryRect.maxX + 230, y: 350)
                        let expected = CanvasGeometry.canvasPoint(screen: drop, pan: live.effectivePan, zoom: live.zoom)
                        let beforeDrag = Set(canvas.nodes.map(\.id))
                        let beforeEdges = Set(canvas.edges.map(\.id))
                        await drag(start, drop)
                        for _ in 0..<16 where canvas.nodes.count == beforeDrag.count { await settle(120) }
                        let added = canvas.nodes.filter { !beforeDrag.contains($0.id) }
                        let bounds = added.reduce(CGRect.null) { $0.union($1.frame) }
                        let dropEdge = canvas.edges.first { !beforeEdges.contains($0.id) }
                        check(added.count == 2 && abs(bounds.midX - expected.x) < 2 && abs(bounds.midY - expected.y) < 2 &&
                              Set(added.map(\.id)).contains(dropEdge?.fromNodeId ?? "") &&
                              Set(added.map(\.id)).contains(dropEdge?.toNodeId ?? "") &&
                              Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber)).isSubset(of: ordinaryWindows),
                              "native drag adds the connected workflow centred on the actual drop with no intermediate window")
                        capture("canvas-workflow-drop", panel: false)
                    } else { check(false, "workflow card exposes a native drag surface") }
                    if let selected = canvas.selectedGroupID {
                        let beforeCopy = canvas.nodes.count
                        _ = live.copyCanvasStructure(duplicate: true)
                        await settle(350)
                        check(canvas.nodes.count == beforeCopy + 2 && canvas.selectedGroupID != selected &&
                              canvas.groups.first { $0.id == canvas.selectedGroupID }?.workflowSkillID == template.id,
                              "a workflow inserted from a legacy template can itself be duplicated")
                    }
                } else { check(false, "two connected nodes can be saved as a local template fixture") }
                _ = await click("canvas-assets-tab-history")
                _ = await click("canvas-history-select")
                check(await click("canvas-history-select-all") && frame("canvas-history-reveal-selection") != nil,
                      "history selection includes Select All and Show in Finder")
                capture("history-batch-actions", panel: false)
                check(await click("canvas-history-delete-selection"), "trash control asks before changing history")
                check((try records.hiddenHistoryOutputs()).isEmpty, "confirmation has not mutated history")
                let confirmation = NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
                    .flatMap { descendants($0) }.compactMap { $0 as? NSButton }
                    .first { $0.title == "删除" || $0.title == "Delete" }
                if let confirmation {
                    confirmation.performClick(nil)
                } else {
                    _ = await click("canvas-history-confirm-delete")
                }
                for _ in 0..<20 where (try? records.hiddenHistoryOutputs().isEmpty) != false { await settle(120) }
                let first = GenerationRunStore.HistoryOutput(projectID: run.projectID, runID: run.runID, attachmentID: attachment.id)
                let remaining = CanvasGenerationAsset.load(root: assetRoot, projectIDs: [run.projectID])
                check(try GenerationRunStore(root: assetRoot).hiddenHistoryOutputs() == [first, second] &&
                      remaining.map(\.id) == [outside],
                      "bulk removal persists only the search matches and keeps the nonmatching item")
                check(attachment.canvasLocalURL != nil && records.load(project: run.projectID, id: run.runID)?
                    .outputAttachmentIDs == [attachment.id.uuidString] &&
                    canvas.node(id: generated.id)?.outputAttachmentIds == [attachment.id.uuidString],
                      "history deletion keeps the real attachment, run receipt, and canvas reference")
                check(await click("canvas-assets-tab-library") && live.libraryBrowser.groupID == documents.id,
                      "returning to the materials tab retains the previously selected directory")
            } else { check(false, "stored image available as a generation history fixture") }
            capture("workspace-assets-tree-dark", panel: false)
            UserDefaults.standard.set("light", forKey: AppearanceDefaults.key)
            NSApp.appearance = NSAppearance(named: .aqua)
            await settle(450)
            capture("workspace-assets-tree-light")
            UserDefaults.standard.set("dark", forKey: AppearanceDefaults.key)
            NSApp.appearance = NSAppearance(named: .darkAqua)
            NotificationCenter.default.post(name: .setWorkspaceMode, object: nil,
                                            userInfo: ["mode": WorkspaceMode.cinemap.rawValue])
            for _ in 0..<32 where frame("cinemap-workspace") == nil { await settle(250) }
            check(frame("cinemap-workspace") != nil && canvas.isLibraryExpanded &&
                  sharedAssets.source == .canvas && frame("workspace-assets-source-canvas") != nil,
                  "Cinemap workspace mounts beside the already-open Canvas source pane")
            let referenceKey = CanvasSlotLibraryPanel.rowKey(groupId: documents.id, slot: 1)
            let selected = await click("library-asset-\(referenceKey)")
            let sent = await click("library-reference-center")
            await settle(600)
            check(selected && sent && sharedAssets.references.first?.text == text.plainText &&
                  sharedAssets.references.first?.files.count == 1 && frame("cinemap-reference-toggle") != nil,
                  "Canvas slot adds real body and attachment as a visible Cinemap reference")
            check(await click("workspace-assets-source-cinemap") && frame("cinemap-workspace") != nil &&
                  sharedAssets.category == .screenshot && sharedAssets.items.first?.file == screenshot,
                  "switching sources on Cinemap keeps its workspace and remembers source filters")
            if let owner = WorkspaceProjectSidebarProbeBridge.current, let web = owner.regressionSidebarWebView {
                check(await click("canvas-library-collapse") && !canvas.isLibraryExpanded && !owner.sidebarCollapsed,
                      "closing assets on Cinemap expands the same project sidebar")
                _ = try await web.evaluateJavaScript("document.querySelector('[data-kind=\"assets\"]').click()")
                await settle(500)
                check(canvas.isLibraryExpanded && owner.sidebarCollapsed && frame("cinemap-workspace") != nil,
                      "opening assets on Cinemap collapses the sidebar and keeps the workspace")
            } else { check(false, "Cinemap exposes the shared project sidebar") }
        } catch { check(false, "native fixture or UI error: \(error)") }
        finish()
    }
}
#endif
