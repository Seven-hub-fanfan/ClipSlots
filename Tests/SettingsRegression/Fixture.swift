import AppKit
import SwiftUI
import ClipSlotsKit

/// Linked against the production sources in an isolated bundle and data directory.
@MainActor enum SettingsRegression {
    static func run(root: URL) async {
        var passes: [String] = [], failures: [String] = []
        func check(_ value: Bool, _ name: String) {
            (value ? print("PASS: \(name)") : print("FAIL: \(name)"))
            if value { passes.append(name) } else { failures.append(name) }
        }
        func settle() async { try? await Task.sleep(nanoseconds: 160_000_000) }
        func elements(_ root: AnyObject) -> [AnyObject] {
            var visited = Set<ObjectIdentifier>()
            func walk(_ node: AnyObject, _ depth: Int) -> [AnyObject] {
                guard depth < 40, visited.insert(ObjectIdentifier(node)).inserted else { return [] }
                let children = (node.accessibilityChildren?() ?? []) + ((node as? NSView)?.subviews ?? [])
                return [node] + children.flatMap { walk($0 as AnyObject, depth + 1) }
            }
            return walk(root, 0)
        }
        func find(_ host: NSView, _ id: String) -> AnyObject? {
            elements(host).first { $0.accessibilityIdentifier?() == id }
        }
        func press(_ host: NSView, _ id: String) -> Bool {
            find(host, id)?.accessibilityPerformPress?() == true
        }
        func visible(_ node: AnyObject?, _ host: NSView) -> Bool {
            guard let window = host.window, let rect = node?.accessibilityFrame?(),
                  rect.width > 2, rect.height > 2 else { return false }
            return window.convertToScreen(host.convert(host.bounds, to: nil)).insetBy(dx: -2, dy: -2).contains(rect)
        }
        func event(_ code: UInt16, _ chars: String, _ modifiers: NSEvent.ModifierFlags = [.command]) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                isARepeat: false, keyCode: code)!
        }
        func click(_ point: NSPoint, in window: NSWindow) {
            let location = window.convertPoint(fromScreen: point)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }
        let helpTitles: [SettingsCategory: [String]] = [
            .shortcut: ["快捷键使用帮助"], .permission: ["授权帮助与修复", "关于系统授权"],
            .connection: ["连接如何工作"], .advanced: ["历史保留规则"],
            .cli: ["安装详情", "连接详情", "已连接的 Agent"]
        ]
        let isolated = ProcessInfo.processInfo.environment["CLIPSLOTS_DATA_DIR"] ?? ""
        guard isolated.hasPrefix(root.path + "/") else { fatalError("Settings tests require isolated data") }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: UserPreferenceKeys.skipOverwriteConfirmation)
        defaults.set(false, forKey: UserPreferenceKeys.skipBatchSaveConfirmation)
        defaults.set(true, forKey: UserPreferenceKeys.showSaveToast)
        defaults.set(true, forKey: UserPreferenceKeys.showCopyToast)
        defaults.set(true, forKey: UserPreferenceKeys.enableSlotConnection)
        defaults.removeObject(forKey: SlotNumberStyle.preferenceKey)

        for (raw, expected) in [("option+2", "option+{n}"), ("⌘+a", "cmd+{n}"),
                                ("ctrl+space", "ctrl+space"), ("cmd+left", "cmd+left"),
                                ("option+f1", "option+f1"), ("shift+cmd+cmd+2", "cmd+shift+{n}")] {
            check(HotkeyTemplateNormalizer.normalizedShortcut(raw, allowsSlotPlaceholder: true) == expected,
                  "normalize \(raw)")
        }
        check(HotkeyTemplateNormalizer.normalizedShortcut("cmd+a", allowsSlotPlaceholder: false) == "cmd+a",
              "radial shortcut keeps literal letter")
        check(ShortcutCaptureTextField.shortcutString(from: event(18, "1"), allowsSlotPlaceholder: true) == "cmd+{n}",
              "recorder creates slot template")
        check(ShortcutCaptureTextField.shortcutString(from: event(49, " ", [.control]), allowsSlotPlaceholder: true) == "ctrl+space",
              "recorder preserves named space key")
        check(ShortcutCaptureTextField.shortcutString(from: event(122, ""), allowsSlotPlaceholder: true) == "cmd+f1",
              "recorder preserves function key")
        check(ShortcutCaptureTextField.shortcutString(from: event(0, "a", []), allowsSlotPlaceholder: false).isEmpty,
              "recorder rejects unmodified typing")
        let shortcutResult = await ShortcutRegression.run()
        passes += shortcutResult.passes
        failures += shortcutResult.failures

        let window = NSWindow(contentRect: NSRect(x: 50, y: 60, width: 880, height: 660),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "ClipFlow Settings Regression"
        window.makeKeyAndOrderFront(nil)
        for language in [AppInterfaceLanguage.chinese, .english] {
            for dark in [false, true] {
                for width in [720, 880] {
                    for category in SettingsCategory.allCases {
                        window.contentView = NSView()
                        await settle()
                        defaults.set(language.rawValue, forKey: AppInterfaceLanguage.preferenceKey)
                        defaults.set(dark ? "dark" : "light", forKey: "appearanceMode")
                        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                        let host = NSHostingView(rootView: SettingsView(config: AppConfig(),
                            onSave: { _ in }, onClose: {}, initialCategory: category))
                        window.contentView = host
                        window.setContentSize(NSSize(width: width, height: 660))
                        await settle()
                        let tag = "\(language.rawValue)-\(dark ? "dark" : "light")-\(width)-\(category.rawValue)"
                        check(visible(find(host, "settings-save"), host) && visible(find(host, "settings-cancel"), host),
                              "\(tag) footer visible")
                        check(visible(find(host, "settings-category-\(category.rawValue)"), host), "\(tag) navigation visible")
                        if category == .shortcut {
                            let fields = elements(host).compactMap { $0 as? ShortcutCaptureTextField }
                            check(fields.count == 3 && fields.allSatisfy { $0.bounds.width >= 200 && $0.bounds.height >= 32 },
                                  "\(tag) three readable shortcut controls")
                        }
                        if category == .appearance {
                            for style in SlotNumberStyle.allCases {
                                let choice = find(host, "settings-slot-number-\(style.rawValue)")
                                check(visible(choice, host) && (choice?.accessibilityFrame?().height ?? 0) >= 44,
                                      "\(tag) \(style.rawValue) number choice visible with full hit area")
                                check(choice?.accessibilityLabel?() == AppInterfaceStrings.text(style.title, language: language),
                                      "\(tag) \(style.rawValue) number choice localized")
                            }
                        }
                        for title in helpTitles[category] ?? [] {
                            let header = find(host, "settings-disclosure-\(title)")?.accessibilityFrame?() ?? .zero
                            check(header.width > 400 && header.height >= 44,
                                  "\(tag) \(title) full row target")
                        }
                        if category == .cli {
                            check(visible(find(host, "settings-mcp-copy"), host), "\(tag) MCP configuration action visible")
                            let header = find(host, "settings-disclosure-安装详情")?.accessibilityFrame?() ?? .zero
                            check(header.width > 400 && header.height >= 44, "\(tag) disclosure full row hit area")
                        }
                        host.layoutSubtreeIfNeeded()
                        if width == 880, let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                            host.cacheDisplay(in: host.bounds, to: bitmap)
                            try? bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent(tag + ".png"))
                        }
                    }
                }
            }
        }
        window.contentView = NSView()
        await settle()
        defaults.set("zh-Hans", forKey: AppInterfaceLanguage.preferenceKey)
        defaults.set("light", forKey: "appearanceMode")
        NSApp.appearance = NSAppearance(named: .aqua)
        for category in SettingsCategory.allCases {
            for title in helpTitles[category] ?? [] {
                window.contentView = NSView()
                await settle()
                let helpHost = NSHostingView(rootView: SettingsView(config: AppConfig(), onSave: { _ in },
                    onClose: {}, initialCategory: category))
                window.contentView = helpHost
                await settle()
                guard let rect = find(helpHost, "settings-disclosure-\(title)")?.accessibilityFrame?() else {
                    check(false, "\(title) accessible"); continue
                }
                // Above and below the text, at the far right: these points
                // exercise transparent hit regions rather than the label.
                click(NSPoint(x: rect.maxX - 12, y: rect.maxY - 3), in: window)
                await settle()
                check(find(helpHost, "settings-disclosure-body-\(title)") != nil,
                      "\(title) upper blank edge expands")
                _ = press(helpHost, "settings-disclosure-\(title)")
                await settle()
                if let collapsed = find(helpHost, "settings-disclosure-\(title)")?.accessibilityFrame?() {
                    click(NSPoint(x: collapsed.maxX - 12, y: collapsed.minY + 3), in: window)
                }
                await settle()
                check(find(helpHost, "settings-disclosure-body-\(title)") != nil,
                      "\(title) lower blank edge expands")
                _ = press(helpHost, "settings-disclosure-\(title)")
                await settle()
                check(find(helpHost, "settings-disclosure-body-\(title)") == nil,
                      "\(title) collapses independently of content")
            }
        }
        final class NavigationSelection: ObservableObject { @Published var mode = WorkspaceMode.edit }
        struct NavigationFixture: View {
            @ObservedObject var state: NavigationSelection
            var body: some View {
                WorkspaceModeSwitcher(selection: $state.mode)
                    .padding(20).background(AppTheme.windowBackground(.light))
            }
        }
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let state = NavigationSelection()
            let navHost = NSHostingView(rootView: NavigationFixture(state: state))
            window.contentView = navHost
            window.setContentSize(NSSize(width: 300, height: 90))
            await settle()
            for mode in WorkspaceMode.editorModes {
                let identifier = mode == .agent ? "workspace-models" : "workspace-\(mode.rawValue)"
                check(press(navHost, identifier), "\(dark ? "dark" : "light") navigation \(mode.rawValue) responds")
                try? await Task.sleep(nanoseconds: 500_000_000)
                check(state.mode == mode, "\(dark ? "dark" : "light") navigation \(mode.rawValue) selected")
                func animationEvidence(_ layer: CALayer) -> [[String: Any]] {
                    let own = (layer.animationKeys() ?? []).compactMap { key -> [String: Any]? in
                        guard let animation = layer.animation(forKey: key) else { return nil }
                        return ["key": key, "duration": animation.duration,
                                "repeatCount": animation.repeatCount, "repeatDuration": animation.repeatDuration]
                    }
                    return own + (layer.sublayers ?? []).flatMap(animationEvidence)
                        + (layer.mask.map(animationEvidence) ?? [])
                }
                let surfaces = elements(navHost).compactMap { $0 as? WorkspaceContourSurface.Host }
                let animations = surfaces.flatMap { $0.layer.map(animationEvidence) ?? [] }
                print("Navigation animation evidence \(dark ? "dark" : "light") \(mode.rawValue): \(animations)")
                let finiteSelectionOnly = animations.allSatisfy {
                    ($0["duration"] as? Double ?? .infinity) <= 0.5
                        && ($0["repeatCount"] as? Float ?? .infinity) == 0
                        && ($0["repeatDuration"] as? Double ?? .infinity) == 0
                }
                check(surfaces.count == 1 && finiteSelectionOnly
                      && !elements(navHost).contains { $0 is WorkspaceOuterRim.Host || $0 is WorkspaceMetalArtwork.Host },
                      "\(dark ? "dark" : "light") navigation \(mode.rawValue) has no continuing light animation")
                if let bitmap = navHost.bitmapImageRepForCachingDisplay(in: navHost.bounds) {
                    navHost.cacheDisplay(in: navHost.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(
                        to: root.appendingPathComponent("navigation-\(dark ? "dark" : "light")-\(mode.rawValue).png"))
                }
            }
        }
        window.contentView = NSView()
        window.setContentSize(NSSize(width: 880, height: 660))
        NSApp.appearance = NSAppearance(named: .aqua)
        await settle()
        // Preserve every clipboard representation, including Figma node data.
        let pasteboard = NSPasteboard.general
        let originalClipboard = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        let mcpHost = NSHostingView(rootView: SettingsView(config: AppConfig(), onSave: { _ in },
            onClose: {}, initialCategory: .cli))
        window.contentView = mcpHost
        await settle()
        if let rect = find(mcpHost, "settings-disclosure-安装详情")?.accessibilityFrame?() {
            let point = window.convertPoint(fromScreen: NSPoint(x: rect.maxX - 12, y: rect.maxY - 8))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let click = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    window.sendEvent(click)
                }
            }
            await settle()
            check(find(mcpHost, "settings-disclosure-body-安装详情") != nil,
                  "clicking blank space at disclosure row edge expands details")
            _ = press(mcpHost, "settings-disclosure-安装详情")
            await settle()
            check(find(mcpHost, "settings-disclosure-body-安装详情") == nil,
                  "disclosure row collapses without activating content")
        } else { check(false, "disclosure hit area accessible") }
        check(press(mcpHost, "settings-mcp-copy"), "MCP copy action responds")
        if let text = pasteboard.string(forType: .string), let data = text.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let servers = json["mcpServers"] as? [String: [String: Any]],
           let server = servers["clipflow-slots"] {
            check(server["command"] as? String == ClipSlotsMCPConfiguration.executableURL().path
                  && server["args"] as? [String] == ["--slots"], "copied MCP configuration uses bundled executable and global slots")
            try? data.write(to: root.appendingPathComponent("copied-mcp-config.json"))
        } else { check(false, "copied MCP configuration is valid JSON") }
        pasteboard.clearContents()
        let restoredItems = originalClipboard.map { representations -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in representations { item.setData(data, forType: type) }
            return item
        }
        if !restoredItems.isEmpty { pasteboard.writeObjects(restoredItems) }
        window.contentView = NSView()
        await settle()
        var savedConfig: AppConfig?
        var closeCount = 0
        var host = NSHostingView(rootView: SettingsView(config: AppConfig(), onSave: { savedConfig = $0 },
            onClose: { closeCount += 1 }, initialCategory: .slot))
        window.contentView = host
        await settle()
        check(press(host, "settings-slot-count-6"), "slot count draft responds")
        await settle()
        check(savedConfig == nil, "draft does not call save")
        check(press(host, "settings-cancel") && closeCount == 1 && savedConfig == nil, "cancel discards configuration draft")

        window.contentView = NSView()
        await settle()
        host = NSHostingView(rootView: SettingsView(config: AppConfig(), onSave: { savedConfig = $0 },
            onClose: {}, initialCategory: .slot))
        window.contentView = host
        await settle()
        _ = press(host, "settings-slot-count-7")
        await settle()
        check(press(host, "settings-save"), "save action responds")
        check(savedConfig?.slots == 7, "save persists chosen slot count")

        window.contentView = NSView()
        await settle()
        host = NSHostingView(rootView: SettingsView(config: AppConfig(), onSave: { _ in },
            onClose: {}, initialCategory: .appearance))
        window.contentView = host
        await settle()
        check(press(host, "settings-appearance-dark"), "dark preview responds")
        await settle()
        check(defaults.string(forKey: "appearanceMode") == "dark", "appearance previews live")
        _ = press(host, "settings-cancel")
        await settle()
        check(defaults.string(forKey: "appearanceMode") == "light", "cancel restores appearance preview")
        _ = press(host, "settings-appearance-dark")
        await settle()
        window.contentView = NSView()
        await settle()
        check(defaults.string(forKey: "appearanceMode") == "light", "external dismissal restores appearance preview")

        host = NSHostingView(rootView: SettingsView(config: AppConfig(), onSave: { _ in },
            onClose: {}, initialCategory: .appearance))
        window.contentView = host
        await settle()
        check(SlotNumberStyle.resolve(defaults.string(forKey: SlotNumberStyle.preferenceKey)) == .classic,
              "fresh installation defaults to classic numbers")
        check(press(host, "settings-slot-number-dotMatrix"), "dot matrix preview responds")
        await settle()
        check(defaults.string(forKey: SlotNumberStyle.preferenceKey) == "dotMatrix",
              "number style previews live")
        check(find(host, "settings-save")?.isAccessibilityEnabled?() == true,
              "number style alone enables save")
        _ = press(host, "settings-cancel")
        await settle()
        check(defaults.string(forKey: SlotNumberStyle.preferenceKey) == "classic",
              "cancel restores classic numbers")
        _ = press(host, "settings-slot-number-dotMatrix")
        await settle()
        window.contentView = NSView()
        await settle()
        check(defaults.string(forKey: SlotNumberStyle.preferenceKey) == "classic",
              "external dismissal restores number preview")

        host = NSHostingView(rootView: SettingsView(config: AppConfig(), onSave: { _ in },
            onClose: {}, initialCategory: .appearance))
        window.contentView = host
        await settle()
        _ = press(host, "settings-slot-number-dotMatrix")
        await settle()
        check(press(host, "settings-save"), "number style save responds")
        window.contentView = NSView()
        await settle()
        check(defaults.string(forKey: SlotNumberStyle.preferenceKey) == "dotMatrix",
              "saved number style survives view dismissal")

        host = NSHostingView(rootView: SettingsView(config: AppConfig(), onSave: { _ in },
            onClose: {}, initialCategory: .appearance))
        window.contentView = host
        await settle()
        check(find(host, "settings-save")?.isAccessibilityEnabled?() == false,
              "reopened settings retain saved number style without a dirty draft")
        _ = press(host, "settings-reset")
        await settle()
        check(defaults.string(forKey: SlotNumberStyle.preferenceKey) == "classic",
              "appearance reset previews classic numbers")
        _ = press(host, "settings-cancel")
        await settle()
        check(defaults.string(forKey: SlotNumberStyle.preferenceKey) == "dotMatrix",
              "cancel after reset restores saved number style")
        _ = press(host, "settings-reset")
        await settle()
        _ = press(host, "settings-save")
        window.contentView = NSView()
        await settle()
        check(defaults.string(forKey: SlotNumberStyle.preferenceKey) == "classic",
              "saving reset persists classic numbers")

        // Update the preference while actual production cards remain mounted.
        struct NumberCardsFixture: View {
            var body: some View {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 5), spacing: 16) {
                    ForEach(1...10, id: \.self) { slot in
                        SlotCardView(slot: slot, content: SlotContent(), specialSlotId: "number-style",
                            label: "槽位 \(slot)", onPaste: {}, onCopy: {}, onSave: {}, onClear: {},
                            onSetLabel: { _ in })
                    }
                }
                .padding(24).frame(width: 1450, height: 600, alignment: .top)
                .background(AppTheme.windowBackground)
            }
        }
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let cards = NSHostingView(rootView: NumberCardsFixture())
            window.contentView = cards
            window.setContentSize(NSSize(width: 1450, height: 600))
            await settle()
            var titleOffsets: [Int: CGFloat] = [:]
            for style in SlotNumberStyle.allCases {
                defaults.set(style.rawValue, forKey: SlotNumberStyle.preferenceKey)
                await settle()
                for slot in 1...10 {
                    let badge = find(cards, "slot-number-\(style.rawValue)-\(slot)")
                    let title = find(cards, "slot-title-number-style-\(slot)")
                    check(visible(badge, cards) && visible(title, cards),
                          "\(dark ? "dark" : "light") \(style.rawValue) actual card \(slot) updates live")
                    if let badgeFrame = badge?.accessibilityFrame?(), let titleFrame = title?.accessibilityFrame?() {
                        let offset = titleFrame.minX
                        check(badgeFrame.maxX <= titleFrame.minX,
                              "\(dark ? "dark" : "light") \(style.rawValue) card \(slot) number does not overlap title")
                        if style == .classic { titleOffsets[slot] = offset }
                        else {
                            check(abs(offset - (titleOffsets[slot] ?? .infinity)) < 0.5,
                                  "\(dark ? "dark" : "light") card \(slot) title stays put across number styles")
                        }
                    } else { check(false, "card \(slot) number geometry accessible") }
                }
                if let bitmap = cards.bitmapImageRepForCachingDisplay(in: cards.bounds) {
                    cards.cacheDisplay(in: cards.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(
                        to: root.appendingPathComponent("slot-numbers-\(style.rawValue)-\(dark ? "dark" : "light").png"))
                }
            }
            window.contentView = NSView()
            await settle()
        }
        defaults.set("classic", forKey: SlotNumberStyle.preferenceKey)
        NSApp.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 880, height: 660))

        defaults.set(true, forKey: UserPreferenceKeys.skipOverwriteConfirmation)
        defaults.set(false, forKey: UserPreferenceKeys.showSaveToast)
        host = NSHostingView(rootView: SettingsView(config: AppConfig(), onSave: { _ in },
            onClose: {}, initialCategory: .notification))
        window.contentView = host
        await settle()
        check(press(host, "settings-reset"), "notification reset changes current page draft")
        await settle()
        check(defaults.skipOverwriteConfirmation && !defaults.showSaveToast,
              "reset only changes draft preferences")
        _ = press(host, "settings-cancel")
        check(defaults.skipOverwriteConfirmation && !defaults.showSaveToast,
              "cancel after reset preserves persisted preferences")
        window.contentView = NSView()
        await settle()
        host = NSHostingView(rootView: SettingsView(config: AppConfig(), onSave: { _ in },
            onClose: {}, initialCategory: .notification))
        window.contentView = host
        await settle()
        _ = press(host, "settings-reset")
        await settle()
        check(press(host, "settings-save"), "save after notification reset responds")
        check(!defaults.skipOverwriteConfirmation && defaults.showSaveToast,
              "save commits restored notification defaults")
        window.contentView = NSView()
        await settle()

        host = NSHostingView(rootView: SettingsView(config: AppConfig(), onSave: { _ in },
            onClose: {}, initialCategory: .shortcut))
        window.contentView = host
        await settle()
        if let field = elements(host).compactMap({ $0 as? ShortcutCaptureTextField }).first(where: { $0.allowsSlotPlaceholder }) {
            let original = field.committedShortcut
            window.makeFirstResponder(field)
            field.flagsChanged(with: event(59, "", [.control]))
            check(field.committedShortcut == original, "modifier feedback does not change draft")
            field.keyDown(with: event(53, "", []))
            check(!field.isRecording && field.committedShortcut == original, "escape cancels recording")
            check(!field.stringValue.contains("…") || field.stringValue.contains("1…0"),
                  "escape removes partial modifier prompt")
            window.makeFirstResponder(field)
            field.keyDown(with: event(19, "2", [.control, .option]))
            await settle()
            check(field.committedShortcut == "ctrl+option+{n}" && !field.isRecording,
                  "capture commits to draft and ends recording")
            window.makeFirstResponder(field)
            field.keyDown(with: event(48, "\t", []))
            check(!field.isRecording && field.committedShortcut == "ctrl+option+{n}", "tab exits without replacing shortcut")
        } else { check(false, "native recorder accessible") }
        window.contentView = NSView()
        await settle()
        savedConfig = nil
        host = NSHostingView(rootView: SettingsView(config: AppConfig(), onSave: { savedConfig = $0 },
            onClose: {}, initialCategory: .shortcut))
        window.contentView = host
        await settle()
        let recorders = elements(host).compactMap { $0 as? ShortcutCaptureTextField }
        if let saveField = recorders.first(where: { $0.committedShortcut == "option+{n}" }),
           let pasteField = recorders.first(where: { $0.committedShortcut == "cmd+{n}" }) {
            window.makeFirstResponder(saveField)
            saveField.keyDown(with: event(18, "1"))
            await settle()
            check(find(host, "settings-shortcut-conflict") != nil, "duplicate shortcut draft shows conflict")
            _ = press(host, "settings-save")
            check(savedConfig == nil, "conflicting draft cannot be saved")
            window.makeFirstResponder(pasteField)
            pasteField.keyDown(with: event(18, "¡", .option))
            await settle()
            check(find(host, "settings-shortcut-conflict") == nil, "Option+1 completes manual swap")
            check(press(host, "settings-save"), "valid swapped draft saves")
            check(savedConfig?.saveKey == "cmd+{n}" && savedConfig?.pasteKey == "option+{n}",
                  "manual swap persists both shortcut families")
        } else { check(false, "both shortcut recorders accessible for swapping") }
        window.contentView = NSView()
        await settle()
        savedConfig = nil
        host = NSHostingView(rootView: SettingsView(config: AppConfig(), onSave: { savedConfig = $0 },
            onClose: {}, initialCategory: .shortcut))
        window.contentView = host
        await settle()
        check(press(host, "settings-shortcut-swap"), "swap button updates both fields")
        await settle()
        _ = press(host, "settings-save")
        check(savedConfig?.saveKey == "cmd+{n}" && savedConfig?.pasteKey == "option+{n}",
              "swap button saves opposite bindings atomically")
        window.contentView = NSView()
        window.close()
        let report: [String: Any] = ["passed": failures.isEmpty, "passes": passes, "failures": failures,
            "screenshots": 36, "matrix": "8 pages × 2 languages × 2 themes × 2 widths; 10 cards × 2 number styles × 2 themes",
            "isolated": true]
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: root.appendingPathComponent("settings-regression.json"))
        exit(failures.isEmpty ? 0 : 1)
    }
}

@main enum SettingsRegressionMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            await SettingsRegression.run(root: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        app.run()
    }
}
