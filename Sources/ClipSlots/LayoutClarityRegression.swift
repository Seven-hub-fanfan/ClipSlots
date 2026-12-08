#if DEBUG
import AppKit
import SwiftUI
import Vision
import ClipSlotsKit

@MainActor enum LayoutClarityRegression {
    static func run(store: SlotStoreObservable, root: URL) async {
        var passed = [String](), failures = [String]()
        func check(_ value: Bool, _ name: String) {
            if value { passed.append(name) } else { failures.append(name) }
        }
        func settle() async { try? await Task.sleep(for: .milliseconds(250)) }
        func find(_ root: AnyObject, _ id: String) -> AnyObject? {
            NativeAccessibilityProbe.elements(root).first { $0.accessibilityIdentifier?() == id }
        }
        func visible(_ node: AnyObject?, in host: NSView) -> Bool {
            guard let window = host.window, let rect = node?.accessibilityFrame?(),
                  rect.width > 4, rect.height > 4 else { return false }
            return window.convertToScreen(host.convert(host.bounds, to: nil))
                .insetBy(dx: -2, dy: -2).contains(rect)
        }
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, in window: NSWindow) {
            guard let event = NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: point),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { return }
            NSApp.postEvent(event, atStart: false)
        }
        func click(_ rect: CGRect, in window: NSWindow) {
            let point = CGPoint(x: rect.maxX - 6, y: rect.midY)
            mouse(.leftMouseDown, point, in: window)
            mouse(.leftMouseUp, point, in: window)
        }
        func capture(_ host: NSView, _ name: String) throws -> String {
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw ModelWorkspaceError.response
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent(name + ".png"))
            guard let cg = bitmap.cgImage else { throw ModelWorkspaceError.response }
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["zh-Hans", "en-US"]; request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: cg).perform([request])
            return (request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []).joined()
        }
        let originalAppearance = NSApp.appearance
        let originalMode = UserDefaults.standard.object(forKey: AppearanceDefaults.key)
        defer {
            NSApp.appearance = originalAppearance
            if let originalMode { UserDefaults.standard.set(originalMode, forKey: AppearanceDefaults.key) }
            else { UserDefaults.standard.removeObject(forKey: AppearanceDefaults.key) }
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            NativeAccessibilityProbe.enable()
            let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 900, height: 700),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            var saves = 0, cancellations = 0, pluginOpens = 0
            for dark in [false, true] {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                UserDefaults.standard.set(dark ? "dark" : "light", forKey: AppearanceDefaults.key)
                for width in [760, 1080] {
                    let suffix = "\(dark ? "dark" : "light")-\(width)"
                    let host = NSHostingView(rootView: SettingsView(config: AppConfig(),
                        onSave: { _ in saves += 1 }, onClose: { cancellations += 1 },
                        onOpenPlugins: { pluginOpens += 1 }))
                    window.contentView = host; window.setContentSize(NSSize(width: width, height: 700))
                    window.makeKeyAndOrderFront(nil)
                    await settle()
                    let rows = SettingsCategory.allCases.compactMap {
                        find(host, "settings-category-\($0.rawValue)")?.accessibilityFrame?()
                    }
                    check(rows.count == 8 && rows.allSatisfy { abs($0.width - 168) < 1 && abs($0.height - 32) < 1 },
                          "\(suffix) eight full-width navigation rows in the original 188-point sidebar")
                    if let target = find(host, "settings-category-slot")?.accessibilityFrame?() {
                        mouse(.leftMouseDown, CGPoint(x: target.maxX - 6, y: target.midY), in: window)
                        await settle()
                        check(find(host, "settings-slot-count-6") == nil,
                              "\(suffix) mouse-down gives feedback without selecting before release")
                        mouse(.leftMouseUp, CGPoint(x: target.maxX + 24, y: target.midY), in: window)
                        await settle()
                        check(find(host, "settings-slot-count-6") == nil, "\(suffix) release outside cancels navigation")
                        click(target, in: window)
                        await settle()
                        check(visible(find(host, "settings-slot-count-6"), in: host),
                              "\(suffix) blank trailing area activates the slot category")
                    }
                    for category in SettingsCategory.allCases {
                        check(find(host, "settings-category-\(category.rawValue)")?.accessibilityPerformPress?() == true,
                              "\(suffix)/\(category.rawValue) category opens")
                        await settle()
                        let text = try capture(host, "settings-\(category.rawValue)-\(suffix)")
                        check(text.contains(category.title), "\(suffix)/\(category.rawValue) native category rendered")
                        check(visible(find(host, "settings-save"), in: host) && visible(find(host, "settings-cancel"), in: host),
                              "\(suffix)/\(category.rawValue) footer actions remain inside window")
                        if category == .appearance {
                            check(["浅色", "深色", "跟随系统"].allSatisfy { text.contains($0) },
                                  "\(suffix) three appearance choices readable")
                        }
                        if category == .notification {
                            check(text.contains("保存成功后显示提示") && text.contains("复制成功后显示提示"),
                                  "\(suffix) toast toggles retain distinct actions")
                        }
                    }
                    check(find(host, "settings-open-plugins")?.accessibilityPerformPress?() == true,
                          "\(suffix) plugins remains an action and does not replace the selected category")
                    check(find(host, "settings-cancel")?.accessibilityPerformPress?() == true,
                          "\(suffix) cancel remains actionable")
                }
            }
            check(saves == 0 && cancellations == 4 && pluginOpens == 4, "browsing settings never writes configuration")
            let canvasRoot = root.appendingPathComponent("canvas-fixture")
            let storage = CanvasStorage(rootOverride: canvasRoot)
            let projects = CanvasProjectStorage(rootOverride: canvasRoot)
            let initial = CanvasStore(storage: storage, projectStorage: projects)
            let nodes = [CanvasNodeKind.audio, .threeD, .timeline, .stage].enumerated().map {
                CanvasNode(pageId: "fixture", groupId: "fixture", slot: $0.offset + 1,
                           kind: $0.element, x: 100, y: 100)
            }
            check(storage.save(CanvasDocument(nodes: nodes), projectId: initial.activeProjectId), "isolated tool fixtures saved")
            let canvas = CanvasStore(storage: storage, projectStorage: projects)
            let archive = try store.specialStorage.createPage(name: "镜头资料", defaultGroupName: "素材与参考")
            store.reloadAll()
            if let group = archive.defaultGroup {
                for dark in [false, true] {
                    let suffix = dark ? "dark" : "light"
                    NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    var target: (String, String, Int)?
                    let host = NSHostingView(rootView: CanvasArchivePicker(store: store, canvas: canvas,
                        request: .init(projectID: canvas.activeProjectId, nodes: nodes),
                        archive: { _, pageID, groupID, slot in target = (pageID, groupID, slot) }, close: {}))
                    window.contentView = host
                    window.setContentSize(.init(width: 660, height: 460))
                    window.makeKeyAndOrderFront(nil)
                    await settle()
                    let pageID = "archive-page-\(archive.page.id)"
                    let groupID = "archive-group-\(group.id)"
                    guard let pageRow = find(host, pageID)?.accessibilityFrame?() else {
                        check(false, "\(suffix) archive page is visible"); continue
                    }
                    click(pageRow, in: window)
                    await settle()
                    check(find(host, groupID)?.accessibilityPerformPress?() == true,
                          "\(suffix) page opens from the row edge and group responds to accessible press")
                    await settle()
                    click(pageRow, in: window)
                    await settle()
                    _ = try capture(host, "archive-sidebar-\(suffix)")
                    if let slotRow = find(host, "archive-slot-1")?.accessibilityFrame?() {
                        click(slotRow, in: window)
                        await settle()
                        check(target?.0 == archive.page.id && target?.1 == group.id && target?.2 == 1,
                              "\(suffix) clicking the already selected page preserves the chosen group and destination")
                    } else {
                        check(false, "\(suffix) selected archive group stays open")
                    }
                }
            } else { check(false, "archive group created") }
            for dark in [false, true] {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                for width in [800, 1080] {
                    window.setContentSize(NSSize(width: width, height: 660))
                    for node in nodes {
                        let session = CanvasToolSession(canvas: canvas, store: store, node: node, attachments: [])
                        let before = session.configuration
                        let host = NSHostingView(rootView: CanvasToolEditor(session: session, canvas: canvas))
                        window.contentView = host; window.makeKeyAndOrderFront(nil)
                        await settle()
                        let suffix = "\(node.kind.rawValue)-\(dark ? "dark" : "light")-\(width)"
                        if node.kind.isRetired {
                            check(visible(find(host, "tool-export"), in: host) && find(host, "tool-apply") == nil,
                                  "\(suffix) retired tool keeps export but has no editing action")
                        } else {
                            check(visible(find(host, "tool-export"), in: host) && visible(find(host, "tool-apply"), in: host),
                                  "\(suffix) tool actions stay visible")
                        }
                        check(visible(find(host, "tool-editor-help"), in: host), "\(suffix) contextual help stays visible")
                        _ = try capture(host, "tool-\(suffix)")
                        check(find(host, "tool-editor-help")?.accessibilityPerformPress?() == true,
                              "\(suffix) help opens")
                        await settle()
                        let close = NSApp.windows.flatMap { NativeAccessibilityProbe.elements($0) }
                            .first { $0.accessibilityLabel?() == "关闭说明" }
                        check(close?.accessibilityPerformPress?() == true, "\(suffix) help closes accessibly")
                        check(session.configuration == before && !session.busy,
                              "\(suffix) inspecting help never mutates or generates")
                    }
                }
            }
            for width in [140, 240] {
                let host = NSHostingView(rootView: EmptySlotThumbnailView())
                window.contentView = host; window.setContentSize(NSSize(width: width, height: 100))
                window.makeKeyAndOrderFront(nil); await settle()
                check(NativeAccessibilityProbe.elements(host).contains { $0.accessibilityLabel?() == "空槽位" },
                      "\(width) empty preview has accessible state")
                // 空槽保存与提示文案恢复计划 P1：提示文案须原生渲染可见（OCR 读得到「复制」「保存」）。
                let text = try capture(host, "empty-\(width)")
                check(text.contains("复制") && text.contains("保存"), "\(width) empty preview shows save hint")
            }
            // 空槽保存计划 P2：空白文本是「已占用」状态，且预览展示编辑引导而非空槽提示。
            let blank = SlotContent.blankText()
            check(!blank.isEmpty && blank.isBlankText, "blank text slot counts as occupied")
            check(SlotContent().isEmpty && !SlotContent().isBlankText, "untouched slot stays empty")
            check(!SlotContent(text: "hi").isBlankText, "non-empty text is not blank")
            for width in [140, 240] {
                let host = NSHostingView(rootView: BlankTextSlotThumbnailView())
                window.contentView = host; window.setContentSize(NSSize(width: width, height: 100))
                window.makeKeyAndOrderFront(nil); await settle()
                check(NativeAccessibilityProbe.elements(host).contains { $0.accessibilityLabel?() == "空白文本槽位，可编辑" },
                      "\(width) blank preview has accessible state")
                let text = try capture(host, "blank-\(width)")
                check(text.contains("编辑"), "\(width) blank preview shows edit hint")
            }
        } catch { failures.append(error.localizedDescription) }
        let report: [String: Any] = ["complete": true, "passed": passed, "failures": failures,
                                    "paid_generation_requests": 0]
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: root.appendingPathComponent("report.json"))
        NSApp.terminate(nil)
    }
}
#endif
