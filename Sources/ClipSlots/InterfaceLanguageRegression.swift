#if DEBUG || CINEMAP_INSPECTION
import AppKit
import SwiftUI
import WebKit
import ClipSlotsKit

/// Mounted production views: language changes must preserve editor and WebKit
/// identity, user content, focus, undo and the selected project.
@MainActor enum InterfaceLanguageRegression {
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard env["CLIPSLOTS_INTERFACE_LANGUAGE_REGRESSION"] == "1",
              let root = env["CLIPSLOTS_DATA_DIR"],
              root.hasPrefix("/private/tmp/clipslots-ui-147/fixtures/language/"),
              let output = env["CLIPSLOTS_INTERFACE_LANGUAGE_REPORT"] else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in await run(root: URL(fileURLWithPath: root), output: URL(fileURLWithPath: output)) }
        Timer.scheduledTimer(withTimeInterval: 120, repeats: false) { _ in exit(1) }
        NSApplication.shared.run()
        exit(1)
    }

    private static func run(root: URL, output: URL) async {
        let defaults = UserDefaults.standard
        let oldLanguage = defaults.object(forKey: AppInterfaceLanguage.preferenceKey)
        let oldAppearance = NSApp.appearance
        func restorePreferences() {
            if let oldLanguage { defaults.set(oldLanguage, forKey: AppInterfaceLanguage.preferenceKey) }
            else { defaults.removeObject(forKey: AppInterfaceLanguage.preferenceKey) }
            NSApp.appearance = oldAppearance
        }
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        var checks: [[String: Any]] = []
        var evidence: [[String: Any]] = []
        func check(_ passed: Bool, _ name: String) {
            checks.append(["name": name, "passed": passed])
            print("\(passed ? "PASS" : "FAIL") \(name)", terminator: "\n")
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
        func labels(_ root: AnyObject) -> [String] {
            elements(root).flatMap {
                [$0.accessibilityLabel?(), ($0 as? NSAccessibilityProtocol)?.accessibilityValue() as? String].compactMap { $0 }
            }
        }
        func find(_ root: AnyObject, _ id: String) -> AnyObject? {
            elements(root).first { $0.accessibilityIdentifier?() == id }
        }
        func capture(_ view: NSView, _ name: String) {
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: output.deletingLastPathComponent().appendingPathComponent(name + ".png"))
        }
        func switchTo(_ language: AppInterfaceLanguage) async {
            defaults.set(language.rawValue, forKey: AppInterfaceLanguage.preferenceKey)
            await settle()
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1280, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let store = SlotStoreObservable()
        let model = AgentChatModel(displayName: "Locale fixture", service: AgentService(secretStore: AgentInMemorySecretStore()))
        let agent = NSHostingView(rootView: AgentSidebarView(model: model, isVisible: .constant(true),
            workspaceMode: .edit, credentialStateProvider: { (true, nil) }))
        for dark in [false, true] {
            let theme = dark ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = agent
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            await settle(900)
            for language in [AppInterfaceLanguage.chinese, .english, .chinese] {
                await switchTo(language)
                let current = labels(agent)
                let title = language == .english ? "Polish slot content" : "润色槽位内容"
                check(current.contains { $0.contains(title) }, "\(theme) \(language.rawValue): suggestion titles refresh")
                let editor = elements(agent).compactMap { $0 as? AgentDraftEditor.Editor }.first
                check(editor?.placeholder == (language == .english ? "Type anything" : "随心输入"),
                      "\(theme) \(language.rawValue): native placeholder refreshes")
                if language == .english { capture(agent, "\(theme)-agent-en") }
            }
            model.draft = "中文草稿 — user content"
            await settle()
            let editor = elements(agent).compactMap { $0 as? AgentDraftEditor.Editor }.first
            window.makeFirstResponder(editor)
            editor?.insertText(" + edit", replacementRange: NSRange(location: editor?.string.utf16.count ?? 0, length: 0))
            let draft = model.draft, nativeText = editor?.string
            let canUndo = editor?.undoManager?.canUndo
            await switchTo(.english)
            check(elements(agent).compactMap { $0 as? AgentDraftEditor.Editor }.first === editor,
                  "\(theme): language switch preserves native editor identity")
            check(model.draft == draft && editor?.string == nativeText && editor?.undoManager?.canUndo == canUndo,
                  "\(theme): language switch preserves user draft and undo")
            check(window.firstResponder === editor, "\(theme): language switch preserves keyboard focus")
            model.draft = ""

            let controls = NSHostingView(rootView: LocaleControlsFixture(store: store))
            window.contentView = controls
            await switchTo(.chinese)
            let english = find(controls, "settings-language-en")
            check(english?.accessibilityPerformPress?() == true, "\(theme): English selector supports native press")
            await settle()
            check(defaults.string(forKey: AppInterfaceLanguage.preferenceKey) == "en",
                  "\(theme): English selector updates stored preference")
            check(labels(controls).contains("Auto save") && labels(controls).contains("Auto paste"),
                  "\(theme): both header controls localize")
            capture(controls, "\(theme)-controls-en")
            window.setContentSize(CGSize(width: 840, height: 320))
            await settle()
            check(find(controls, "editor-auto-store") != nil && find(controls, "editor-auto-paste") != nil,
                  "\(theme): narrow English window retains both switches")
            capture(controls, "\(theme)-controls-en-840")
            window.setContentSize(CGSize(width: 1280, height: 800))

            let plugins = NSHostingView(rootView: PluginsView(onClose: {}, refreshOnAppear: false))
            window.contentView = plugins
            for language in [AppInterfaceLanguage.chinese, .english, .chinese] {
                await switchTo(language)
                let values = labels(plugins)
                check(values.contains(language == .english ? "Official skills" : "官方 Skill"),
                      "\(theme) \(language.rawValue): marketplace tabs refresh in place")
                check(values.contains(language == .english ? "Check environment" : "环境检测"),
                      "\(theme) \(language.rawValue): marketplace toolbar refreshes")
                if language == .english {
                    let tabs = PluginMarketCategory.allCases.compactMap {
                        find(plugins, "plugins-category-\($0.rawValue)")?.accessibilityFrame?()
                    }
                    let heights = tabs.map(\.height)
                    check(tabs.count == 4 && (heights.max() ?? 0) - (heights.min() ?? 0) < 1
                          && tabs.allSatisfy { window.frame.contains($0) },
                          "\(theme): all English marketplace tabs fit with equal height")
                    evidence.append(["view": "\(theme)-marketplace", "labels": values])
                    capture(plugins, "\(theme)-marketplace-en")
                }
            }
        }

        // A Chinese project name is deliberately preserved in English UI.
        let project = CanvasProject(id: "locale-project", name: "中文项目名称")
        let snapshot = CanvasHomeSnapshot.metadata([project])
        let homeHost = NSHostingView(rootView: LocaleHomeFixture(snapshot: snapshot))
        window.contentView = homeHost
        await settle(1500)
        let web = elements(homeHost).compactMap { $0 as? WKWebView }.first
        if let web {
            func read(_ script: String) async -> Any? { try? await web.evaluateJavaScript(script) }
            for language in [AppInterfaceLanguage.chinese, .english, .chinese] {
                await switchTo(language)
                let state = await read("window.projectHome.inspect()") as? [String: Any]
                check(state?["language"] as? String == language.rawValue,
                      "Canvas \(language.rawValue): language bridge updates existing WebKit")
                check(state?["current"] as? String == project.id, "Canvas \(language.rawValue): selected project preserved")
                check((await read("document.querySelector('#say').textContent")) as? String == (language == .english ? "Continue 中文项目名称" : "接着做 中文项目名称"),
                      "Canvas \(language.rawValue): project name preserved verbatim")
                check((await read("document.querySelector('.ch-tag.l > span:not(.ch-arw)').textContent")) as? String ==
                      (language == .english ? "Recent projects" : "最近项目"),
                      "Canvas \(language.rawValue): recent-project caption refreshes")
                check((await read("!!document.querySelector('.ch-tag.l > .ch-arw svg')")) as? Bool == true,
                      "Canvas \(language.rawValue): language refresh preserves the original action arrow")
                if language == .english, let image = try? await web.takeSnapshot(configuration: nil),
                   let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) {
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: output.deletingLastPathComponent().appendingPathComponent("canvas-home-en.png"))
                }
            }
            _ = await read("window.projectHome.moveTo('__new__')")
            await settle(1200)
            _ = await read("document.querySelector('.home-empty-name').textContent='保留草稿';window.localeDraft=document.querySelector('.home-empty-name')")
            await switchTo(.english)
            check((await read("window.localeDraft===document.querySelector('.home-empty-name') && window.localeDraft.textContent==='保留草稿'")) as? Bool == true,
                  "Canvas: live switch preserves new-project draft and input identity")
        } else { check(false, "Canvas production WebKit mounted") }
        await switchTo(.english)
        let owner = CinemapWorkspaceOwner()
        owner.setLanguage(.english)
        let cinemap = owner.mount(root: root, dark: true)
        window.contentView = cinemap
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        owner.setActive(true)
        var cinemapReady = false
        for _ in 0..<200 {
            let mounted = try? await cinemap.evaluateJavaScript("""
                document.documentElement.dataset.homeReady !== undefined
                  && !document.getElementById('home')?.hidden
                """)
            if mounted as? Bool == true { cinemapReady = true; break }
            await settle(100)
        }
        let cinemapState = try? await cinemap.evaluateJavaScript("""
            ({url:location.href,language:document.documentElement.lang,
              ready:document.documentElement.dataset.homeReady ?? null,
              visibility:document.visibilityState,
              body:document.body?.innerText.slice(0,2000) ?? ""})
            """)
        evidence.append(["view": "cinemap-load", "host": owner.regressionHostEvidence,
                         "native_reveal_ready": owner.homeReady,
                         "failure": owner.loadFailure ?? "", "state": cinemapState ?? [:]])
        // Locale verification depends on the original DOM mount, not on an
        // occluded desktop producing animation frames. Record the native
        // reveal gate separately; do not claim it passed while WebKit is hidden.
        check(cinemapReady && owner.loadFailure == nil, "Cinemap: original home DOM loaded")
        if cinemapReady {
            _ = try? await cinemap.evaluateJavaScript("window.localeIdentity={};")
            for language in [AppInterfaceLanguage.english, .chinese, .english] {
                await switchTo(language)
                owner.setLanguage(language)
                var translated = false
                var localeState: [String: Any] = [:]
                for _ in 0..<50 {
                    let expected = language == .english ? "Tutorial" : "新手教程"
                    do {
                        localeState = try await cinemap.evaluateJavaScript("""
                            ({language:document.documentElement.lang,
                              body:document.body.innerText.slice(0,2000)})
                            """) as? [String: Any] ?? [:]
                    } catch {
                        localeState = ["error": error.localizedDescription]
                    }
                    if (localeState["language"] as? String)?.hasPrefix(language == .english ? "en" : "zh") == true,
                       (localeState["body"] as? String)?.contains(expected) == true {
                        translated = true
                        break
                    }
                    await settle(100)
                }
                evidence.append(["view": "cinemap-locale-\(language.rawValue)", "state": localeState])
                check(translated, "Cinemap \(language.rawValue): original home labels and language update")
                check((try? await cinemap.evaluateJavaScript("!!window.localeIdentity")) as? Bool == true,
                      "Cinemap \(language.rawValue): language switch preserves WebKit document identity")
            }
            if let image = try? await cinemap.takeSnapshot(configuration: nil),
               let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) {
                try? bitmap.representation(using: .png, properties: [:])?.write(to: output.deletingLastPathComponent().appendingPathComponent("cinemap-home-en.png"))
            }
        }
        owner.setActive(false)
        await switchTo(.english)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let fullWindow = NSHostingView(rootView: ContentView(store: store))
        window.contentView = fullWindow
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        await settle(1200)
        for width in [1280, 840] {
            window.setContentSize(CGSize(width: width, height: 800))
            await settle(500)
            let controls = ["editor-automation", "clipflow-account-open", "editor-files", "slot-group-dot-usage"]
            let frames = controls.compactMap { id -> CGRect? in
                find(fullWindow, id)?.accessibilityFrame?()
            }
            let controlsVisible = frames.count == controls.count && frames.allSatisfy {
                $0.width > 0 && $0.height > 0 && window.frame.contains($0)
            }
            // The real root negotiates a minimum width. A requested size must
            // never be reported as an actual 840pt window if AppKit clamps it.
            evidence.append(["view": "full-window-en-\(width)", "requested_width": width,
                             "actual_width": fullWindow.bounds.width,
                             "window_frame": NSStringFromRect(window.frame),
                             "control_frames": frames.map(NSStringFromRect)])
            check(controlsVisible, "Full English window requested \(width)pt (actual \(Int(fullWindow.bounds.width))pt): header controls remain visible")
            capture(fullWindow, "full-window-en-\(width)")
        }
        model.stop()
        window.orderOut(nil)
        let failed = checks.filter { $0["passed"] as? Bool == false }.count
        try? JSONSerialization.data(withJSONObject: ["checks": checks, "failed": failed, "evidence": evidence],
            options: [.prettyPrinted, .sortedKeys]).write(to: output)
        restorePreferences()
        exit(failed == 0 ? 0 : 1)
    }
}

private struct LocaleHomeFixture: View {
    let snapshot: CanvasHomeSnapshot
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var language = "zh-Hans"
    var body: some View {
        CanvasHomeWebView(snapshot: snapshot, activeID: "locale-project", light: false,
            language: AppInterfaceLanguage.resolve(language), onAction: { _, _, _, _ in })
    }
}

private struct LocaleControlsFixture: View {
    let store: SlotStoreObservable
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var language = "zh-Hans"
    var body: some View {
        VStack(spacing: 30) {
            InterfaceLanguageSelector(selection: $language)
            SpaceAutomationPanel(store: store, ui: store.transientUI, autoMode: AutoModeState.shared,
                                 saveShortcut: "⌥ 1", pasteShortcut: "⌘ 1")
        }.padding(30)
    }
}
#endif
