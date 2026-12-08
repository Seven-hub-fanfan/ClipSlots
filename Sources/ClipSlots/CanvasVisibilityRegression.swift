#if DEBUG || CINEMAP_INSPECTION
import AppKit
import SwiftUI
import WebKit
import ClipSlotsKit

/// Mounted checks for credential admission and the actual WebKit busy surface.
@MainActor enum CanvasVisibilityRegression {
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard env["CLIPSLOTS_CANVAS_VISIBILITY_REGRESSION"] == "1",
              let root = env["CLIPSLOTS_DATA_DIR"],
              (root.hasPrefix("/private/tmp/clipslots-delete-20261123/ui/canvas-fixes-144/") ||
               root.hasPrefix("/private/tmp/clipslots-delete-20261123/ui/generation-original-145/")),
              let output = env["CLIPSLOTS_CANVAS_VISIBILITY_REPORT"] else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in await run(output: URL(fileURLWithPath: output)) }
        Timer.scheduledTimer(withTimeInterval: 90, repeats: false) { _ in exit(1) }
        NSApplication.shared.run()
        exit(1)
    }

    private static func run(output: URL) async {
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let previousAppearance = NSApp.appearance
        var checks: [[String: Any]] = []
        func check(_ success: Bool, _ name: String) {
            checks.append(["name": name, "passed": success])
            print("\(success ? "PASS" : "FAIL") \(name)")
        }
        func elements(_ root: AnyObject) -> [AnyObject] {
            var seen = Set<ObjectIdentifier>()
            func visit(_ value: AnyObject, _ depth: Int) -> [AnyObject] {
                guard depth < 40, seen.insert(ObjectIdentifier(value)).inserted else { return [] }
                return [value] + ((value.accessibilityChildren?() ?? []) + ((value as? NSView)?.subviews ?? []))
                    .flatMap { visit($0 as AnyObject, depth + 1) }
            }
            return visit(root, 0)
        }
        func find(_ root: AnyObject, _ id: String) -> AnyObject? {
            elements(root).first { $0.accessibilityIdentifier?() == id }
        }
        func settle(_ milliseconds: Int = 120) async {
            try? await Task.sleep(for: .milliseconds(milliseconds))
        }
        func capture(_ view: NSView, _ name: String) {
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: output.deletingLastPathComponent().appendingPathComponent(name + ".png"))
        }
        let window = NSWindow(contentRect: CGRect(x: 160, y: 120, width: 520, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let theme = dark ? "dark" : "light"
            for (name, hasKey, error) in [
                ("ready", true, nil as AgentKeychainError?),
                ("missing", false, nil),
                ("blocked", false, AgentKeychainError.osStatus(-128))
            ] {
                let service = AgentService(secretStore: AgentInMemorySecretStore())
                let model = AgentChatModel(displayName: "Fixture", service: service)
                for mount in 0..<(hasKey ? 2 : 1) {
                    let host = NSHostingView(rootView: AgentSidebarView(model: model, isVisible: .constant(true),
                        credentialStateProvider: {
                            try? await Task.sleep(for: .milliseconds(650))
                            return (hasKey, error)
                        }).environment(\.colorScheme, dark ? .dark : .light))
                    window.contentView = host
                    window.makeKeyAndOrderFront(nil)
                    await settle(80)
                    check(find(host, "agent-api-brands") == nil,
                          "\(theme) \(name) mount \(mount): no provider cards while checking")
                    for _ in 0..<40 {
                        let admitted = hasKey
                            ? find(host, "agent-composer-add")?.isAccessibilityEnabled?() == true
                            : find(host, "agent-api-brands") != nil
                        if admitted { break }
                        await settle(100)
                    }
                    check((find(host, "agent-api-brands") != nil) == !hasKey,
                          "\(theme) \(name) mount \(mount): confirmed credential admits correct page")
                    if hasKey {
                        check(find(host, "agent-composer-add")?.isAccessibilityEnabled?() == true,
                              "\(theme) ready mount \(mount): composer enabled after confirmed credential")
                    }
                    capture(host, "\(theme)-credential-\(name)-\(mount)")
                }
                model.stop()
            }
            let host = NSHostingView(rootView: HStack(spacing: 24) {
                CanvasGenerationMotion(worldSize: CGSize(width: 220, height: 220),
                    renderScale: 1, hasMedia: false, reducedMotion: true)
                    .frame(width: 220, height: 220)
                CanvasGenerationMotion(worldSize: CGSize(width: 220, height: 220),
                    renderScale: 1, hasMedia: true, reducedMotion: true)
                    .frame(width: 220, height: 220).background(Color.gray)
            }.environment(\.colorScheme, dark ? .dark : .light))
            window.contentView = host
            await settle(900)
            let webviews = elements(host).compactMap { $0 as? CanvasGenerationMotion.MotionView }
            check(webviews.count == 2, "\(theme): both production generation paths mounted")
            var shades: [String] = []
            for (index, webview) in webviews.enumerated() {
                do {
                    // Locked desktops can suspend CSS timelines. Inspect the
                    // actual final entrance frame rather than a frozen opacity 0.
                    _ = try await webview.evaluateJavaScript("""
                    document.querySelector('.motion').getAnimations().forEach(animation => animation.finish())
                    """)
                    let value = try await webview.evaluateJavaScript("""
                    JSON.stringify({shade:getComputedStyle(document.querySelector('.shade')).backgroundColor,
                      root:getComputedStyle(document.querySelector('.root')).backgroundColor,
                      stars:getComputedStyle(document.querySelector('.node-loading-grid-stars')).opacity})
                    """)
                    if let text = value as? String, let data = text.data(using: .utf8),
                       let fields = try JSONSerialization.jsonObject(with: data) as? [String: String] {
                        shades.append(fields["shade"] ?? "")
                        check(fields["shade"] == "rgba(0, 0, 0, 0.62)",
                              "\(theme) path \(index): original image-to-image shade")
                        check(fields["root"] == "rgba(0, 0, 0, 0)",
                              "\(theme) path \(index): original transparent root")
                        check(fields["stars"] == "0.35", "\(theme) path \(index): static reduced-motion dots remain visible")
                    }
                    let image = try await webview.takeSnapshot(configuration: nil)
                    if let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) {
                        try bitmap.representation(using: .png, properties: [:])?.write(to:
                            output.deletingLastPathComponent().appendingPathComponent("\(theme)-generation-\(index).png"))
                    }
                } catch { check(false, "\(theme) path \(index): \(error)") }
            }
            check(shades.count == 2 && Set(shades).count == 1, "\(theme): text and image generation share one shade")
            if let fixture = ProcessInfo.processInfo.environment["CLIPSLOTS_GENERATION_ORIGINAL_HTML"] {
                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = .nonPersistent()
                let original = WKWebView(frame: CGRect(x: 0, y: 0, width: 220, height: 220),
                                         configuration: configuration)
                original.setValue(false, forKey: "drawsBackground")
                let motionHost = NSHostingView(rootView: HStack(spacing: 24) {
                    CanvasGenerationMotion(worldSize: CGSize(width: 220, height: 220),
                        renderScale: 1, hasMedia: false, reducedMotion: false)
                        .frame(width: 220, height: 220)
                    CanvasGenerationMotion(worldSize: CGSize(width: 220, height: 220),
                        renderScale: 1, hasMedia: true, reducedMotion: false)
                        .frame(width: 220, height: 220)
                }.environment(\.colorScheme, dark ? .dark : .light))
                window.contentView = motionHost
                // The baseline is a separate WebKit renderer of the pre-change
                // image-to-image HTML, extracted from Git HEAD by the runner.
                motionHost.addSubview(original)
                do {
                    original.loadHTMLString(try String(contentsOfFile: fixture, encoding: .utf8), baseURL: nil)
                    await settle(900)
                    let paths = elements(motionHost).compactMap { $0 as? CanvasGenerationMotion.MotionView }
                    check(paths.count == 2, "\(theme): animated production paths mounted")
                    let originalDOM = try await original.evaluateJavaScript("document.documentElement.outerHTML") as? String
                    for (index, path) in paths.enumerated() {
                        let dom = try await path.evaluateJavaScript("document.documentElement.outerHTML") as? String
                        check(originalDOM != nil && dom == originalDOM,
                              "\(theme) animated path \(index): HTML exactly matches original image-to-image")
                    }
                    for milliseconds in [500, 1000, 2000] {
                        let renderers: [WKWebView] = [original] + paths
                        for renderer in renderers {
                            _ = try await renderer.evaluateJavaScript("""
                            document.getAnimations().forEach(animation => {
                              animation.pause(); animation.currentTime = \(milliseconds);
                            }); document.body.offsetHeight;
                            """)
                        }
                        await settle(80)
                        var frames: [Data] = []
                        var styles: [String] = []
                        for (index, renderer) in renderers.enumerated() {
                            let state = try await renderer.evaluateJavaScript("""
                            JSON.stringify(Array.from(document.querySelectorAll('.root,.shade,.motion,.motion>div')).map(element => {
                              const style = getComputedStyle(element);
                              return [element.className,style.opacity,style.transform,style.backgroundColor,
                                style.backgroundPosition,style.webkitMaskPosition,style.filter];
                            }))
                            """)
                            styles.append(state as? String ?? "")
                            let image = try await renderer.takeSnapshot(configuration: nil)
                            if let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                               let bytes = bitmap.representation(using: .png, properties: [:]) {
                                frames.append(bytes)
                                let name = index == 0 ? "original" : "path-\(index - 1)"
                                try bytes.write(to: output.deletingLastPathComponent()
                                    .appendingPathComponent("\(theme)-motion-\(milliseconds)-\(name).png"))
                            }
                        }
                        check(styles.count == 3 && !styles[0].isEmpty && Set(styles).count == 1,
                              "\(theme) \(milliseconds)ms: dots, sweep and opacity match original")
                        check(frames.count == 3 && Set(frames).count == 1,
                              "\(theme) \(milliseconds)ms: both paths match original pixels")
                    }
                } catch { check(false, "\(theme): original motion comparison \(error)") }
                original.stopLoading()
                original.removeFromSuperview()
            } else {
                check(false, "\(theme): original image-to-image baseline provided")
            }
            let card = NSHostingView(rootView: SlotCardView(slot: 2, content: SlotContent(), specialSlotId: "fixture",
                label: "上次粘贴位置", onPaste: {}, onCopy: {}, onSave: {}, onClear: {}, onSetLabel: { _ in },
                isLastPasted: true).frame(width: 280).padding(24)
                .environment(\.colorScheme, dark ? .dark : .light))
            window.contentView = card
            await settle()
            let badge = find(card, "slot-last-paste-badge")
            check(badge != nil, "\(theme): persistent paste badge mounted")
            if let frame = badge?.accessibilityFrame?() {
                check(frame.midX > window.frame.midX && frame.midY > window.frame.midY,
                      "\(theme): paste badge is in upper-right of card")
            }
            capture(card, "\(theme)-paste-badge")
            var map = SlotConnectionMap()
            try? map.connect(fromSlot: 1, fromPort: .bottom, toSlot: 6, toPort: .top)
            try? map.connect(fromSlot: 2, fromPort: .bottom, toSlot: 7, toPort: .top)
            let frames: [Int: CGRect] = [
                1: CGRect(x: 24, y: 30, width: 190, height: 120),
                2: CGRect(x: 270, y: 30, width: 190, height: 120),
                6: CGRect(x: 24, y: 240, width: 190, height: 120),
                7: CGRect(x: 270, y: 240, width: 190, height: 120)
            ]
            let connections = NSHostingView(rootView: ZStack {
                CanvasSkin.chromeFill
                NodeConnectionCanvas(map: map, nodeFrames: frames, activeDrag: nil, hoveredTarget: nil)
                ForEach([1, 2, 6, 7], id: \.self) { slot in
                    SlotNodeView(slot: slot, content: nil, colorId: map.colorId(for: slot), isHovered: false)
                        .frame(width: 190, height: 120)
                        .position(x: frames[slot]!.midX, y: frames[slot]!.midY)
                }
                NodePortOverlay(nodeFrames: frames, visibleSlots: [],
                    connectedPortsProvider: { map.connectedPorts(for: $0) },
                    colorProvider: { SlotConnectionColor.color(for: map.colorId(for: $0)) },
                    highlightedTarget: nil, onBeginDrag: { _, _, _ in },
                    onUpdateDrag: { _ in }, onEndDrag: {})
            }.frame(width: 500, height: 400).environment(\.colorScheme, dark ? .dark : .light))
            window.contentView = connections
            await settle()
            capture(connections, "\(theme)-connections")
        }
        for id in [-1, 0, 1, 7, 8, Int.min, Int.max] {
            let palette = SlotConnectionColor.allCases
            let index = ((id % palette.count) + palette.count) % palette.count
            check(NSColor(SlotConnectionColor.color(for: id)) == NSColor(palette[index].swiftUIColor),
                  "connection palette safely maps \(id)")
        }
        NSApp.appearance = previousAppearance
        window.close()
        let failed = checks.filter { $0["passed"] as? Bool != true }.count
        try? JSONSerialization.data(withJSONObject: ["checks": checks, "failed": failed],
                                   options: [.prettyPrinted, .sortedKeys]).write(to: output)
        exit(failed == 0 ? 0 : 1)
    }
}
#endif
