#if DEBUG
import SwiftUI
import AppKit
import ClipSlotsKit
import Vision

@MainActor enum ForgeDashboardRegression {
    static func run(store: SlotStoreObservable, root: URL, check: (Bool, String) -> Void) async {
        do {
            // The normal app window and the test window use separate workspace
            // documents, so their first-launch migrations cannot race.
            let models = ModelWorkspaceStore(repository: ModelWorkspaceRepository(
                root: root.deletingLastPathComponent().appendingPathComponent("data/dashboard-test-models")))
            let usageRoot = await ModelUsageLedger.shared.root
            let isolated = root.deletingLastPathComponent().appendingPathComponent("data/models/usage")
            guard usageRoot.resolvingSymlinksInPath().path == isolated.resolvingSymlinksInPath().path else {
                throw ModelWorkspaceError.invalid("fixture ledger escaped isolation")
            }
            let fm = FileManager.default
            try fm.createDirectory(at: usageRoot, withIntermediateDirectories: true)
            let dataRoot = ClipSlotsPaths.dataRoot
            let folderSizes = [("imported_attachments", 56), ("canvas", 29), ("cinemap-original", 15)]
            for (folder, size) in folderSizes {
                let path = dataRoot.appendingPathComponent(folder, isDirectory: true)
                try fm.createDirectory(at: path, withIntermediateDirectories: true)
                try Data(count: size * 16384).write(to: path.appendingPathComponent("forge-fixture.bin"))
            }
            let now = Date()
            let calendar = Calendar.current
            let base = calendar.startOfDay(for: now)
            let names = ["DeepSeek Chat", "DeepSeek Reasoner", "Gemini Flash", "Vision API", "Speech API"]
            let profiles = names.enumerated().map { index, name -> ModelProfile in
                var profile = ModelProfile(); profile.id = "dashboard-fixture-\(index)"
                profile.name = name; profile.model = "sample-\(index)"
                profile.usageScope = index < 3 ? .canvasText : index == 3 ? .canvasImage : .canvasAudio
                var pricing = ModelPricing(); pricing.perRequest = 0.012
                profile.pricing = pricing; return profile
            }
            let pattern = [1, 2, 6, 21, 8, 3, 0, 5, 14, 22, 3, 2, 5, 7, 16, 29, 5, 1, 7, 3, 12, 5, 4, 16, 8, 9, 2, 17, 3, 1]
            var rows: [ModelUsageRecord] = []
            for day in 0..<29 {
                let start = calendar.date(byAdding: .day, value: day - 29, to: base)!
                for part in 0..<2 {
                    let count = pattern[(day + 17 * part) % pattern.count]
                    for index in 0..<count {
                        rows.append(.init(profile: profiles[(day + index) % profiles.count],
                            startedAt: start.addingTimeInterval(Double(part * 12 + 1) * 3600),
                            outcome: index.isMultiple(of: 5) ? .failed : .succeeded,
                            usage: .init(input: 220 + index, output: 120),
                            mediaOutputs: index.isMultiple(of: 4) ? 1 : 0))
                    }
                }
            }
            for index in 0..<8 {
                rows.append(.init(profile: profiles[index % profiles.count], startedAt: now.addingTimeInterval(Double(-index * 60)),
                                  outcome: index == 2 ? .unknown : index == 4 ? .failed : .succeeded,
                                  usage: .init(input: 170 + index, output: 90)))
            }
            try JSONEncoder().encode(rows).write(to: usageRoot.appendingPathComponent("ledger.json"), options: .atomic)
            await models.load()
            await models.refreshUsage()
            check(models.usageRecords.count == rows.count, "dashboard uses the real isolated ledger and all its outcomes")

            let key = "clipflow.forgeDashboard.chart"
            let defaults = UserDefaults.standard
            let previousSelection = defaults.object(forKey: key)
            let previousSidebar = defaults.object(forKey: "clipflow.forgeSidebar.collapsed")
            let previousAppearance = NSApp.appearance
            defer {
                defaults.set(previousSelection, forKey: key)
                defaults.set(previousSidebar, forKey: "clipflow.forgeSidebar.collapsed")
                NSApp.appearance = previousAppearance
            }
            let wide = ForgeDashboardLayout(width: 950)
            check(wide.sideBySide && wide.mainWidth > 2 * wide.sideWidth &&
                  wide.mainWidth + wide.sideWidth + ForgeDashboardLayout.gap == 950, "wide dashboard uses a left 69 percent and right 31 percent row")
            check(!ForgeDashboardLayout(width: 700).sideBySide &&
                  ForgeDashboardLayout(width: 700).mainWidth == 700, "narrow dashboard uses full-width cards in a single stack")

            func settle() async { try? await Task.sleep(for: .milliseconds(280)) }
            struct Caption {
                let text: String
                let frame: CGRect
            }
            NativeAccessibilityProbe.enable()
            for (mode, width, height, dark) in [("light", 1280.0, 846.0, false), ("dark", 1280.0, 846.0, true),
                                                ("narrow", 694.0, 1050.0, false)] {
                defaults.set("calls", forKey: key)
                defaults.set(false, forKey: "clipflow.forgeSidebar.collapsed")
                let host = NSHostingView(rootView: SettingsView(config: store.config, onSave: { _ in },
                    initialCategory: .usageOverview, models: models))
                let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                NSApp.appearance = appearance
                let window = NSWindow(contentRect: NSRect(x: 70, y: 50, width: width, height: height),
                    styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.appearance = appearance
                window.contentView = host
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                defer { window.close() }
                await settle()

                func snapshot(_ filename: String? = nil, view: NSView? = nil) throws -> [Caption] {
                    let target = view ?? host
                    target.layoutSubtreeIfNeeded()
                    guard let bitmap = target.bitmapImageRepForCachingDisplay(in: target.bounds) else { return [] }
                    target.cacheDisplay(in: target.bounds, to: bitmap)
                    if let filename {
                        try bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent(filename))
                    }
                    guard let image = bitmap.cgImage else { return [] }
                    let request = VNRecognizeTextRequest()
                    request.recognitionLanguages = ["zh-Hans", "en-US"]
                    try VNImageRequestHandler(cgImage: image).perform([request])
                    return (request.results ?? []).compactMap { item in
                        item.topCandidates(1).first.map { Caption(text: $0.string.filter { !$0.isWhitespace }, frame: item.boundingBox) }
                    }
                }
                func caption(_ title: String, in captions: [Caption]) -> Caption? {
                    captions.filter { $0.text.contains(title) }.max { $0.frame.midX < $1.frame.midX }
                }
                func click(_ caption: Caption) async {
                    let x = caption.frame.midX * host.bounds.width
                    let y = (host.isFlipped ? 1 - caption.frame.midY : caption.frame.midY) * host.bounds.height
                    let location = host.convert(CGPoint(x: x, y: y), to: nil)
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                            NSApp.postEvent(event, atStart: false)
                        }
                    }
                    await settle()
                }
                func option(_ id: String) -> AnyObject? {
                    NSApp.windows.filter(\.isVisible).compactMap(\.contentView).lazy
                        .flatMap { NativeAccessibilityProbe.elements($0) }
                        .first { $0.accessibilityIdentifier?() == "forge-dashboard-chart-\(id)" }
                }

                let result = try snapshot("dashboard-\(mode).png")
                check(!result.contains { $0.text.contains("数据已被另一窗口修改") },
                      "\(mode) fixture does not race the main window's workspace document")
                guard let trend = caption("调用趋势", in: result), let disk = caption("磁盘分布", in: result) else {
                    check(false, "\(mode) shows both trend and disk cards"); continue
                }
                if mode == "narrow" {
                    check(trend.frame.midY > disk.frame.midY && abs(trend.frame.minX - disk.frame.minX) < 0.08,
                          "narrow dashboard stacks full-width trend and disk cards")
                    continue
                }
                let stats = ["成功调用", "已报告Token", "媒体产物", "预估消费"].compactMap { title in
                    result.first { $0.text.contains(title) && $0.frame.midY > trend.frame.midY }
                }
                check(stats.count == 4 && (stats.map(\.frame.midY).max() ?? 0) - (stats.map(\.frame.midY).min() ?? 0) < 0.026,
                      "\(mode) four metrics share the top row")
                check(disk.frame.midX > trend.frame.midX && abs(disk.frame.midY - trend.frame.midY) < 0.025,
                      "\(mode) trend and compact disk share the middle row")
                let recent = caption("最近调用", in: result)
                check(recent.map { $0.frame.midY < trend.frame.midY && abs($0.frame.minX - trend.frame.minX) < 0.04 } == true,
                      "\(mode) the full-width call table sits below the middle row")
                if mode != "light" { continue }
                await click(trend)
                check(option("ranking") != nil && option("calls") != nil, "the native picker lists exactly the currently implemented charts")
                _ = option("ranking")?.accessibilityPerformPress?()
                await settle()
                let ranked = try snapshot("dashboard-rankings-light.png")
                check(defaults.string(forKey: key) == "ranking" && caption("模型排行榜", in: ranked) != nil,
                      "selecting rankings switches the real dashboard and persists the selection")
                check(recent.flatMap { previous in caption("最近调用", in: ranked).map {
                    abs($0.frame.midY - previous.frame.midY) < 0.008
                }} == true, "switching charts keeps the recent table at the same vertical position")
                let reopened = NSHostingView(rootView: SettingsView(config: store.config, onSave: { _ in },
                    initialCategory: .usageOverview, models: models))
                window.contentView = reopened
                await settle()
                let restored = try snapshot(view: reopened)
                check(defaults.string(forKey: key) == "ranking" && caption("调用趋势", in: restored) == nil
                      && (caption("模型排行榜", in: restored)?.frame.minX ?? 0) > 0.2,
                      "reopened dashboard renders the previously selected ranking in its main card")
                window.contentView = host
                await settle()
                if let label = caption("模型排行榜", in: ranked) {
                    await click(label)
                    _ = option("calls")?.accessibilityPerformPress?()
                    await settle()
                    check(defaults.string(forKey: key) == "calls", "the same picker switches back to the call trend")
                }
                let last = try snapshot()
                if let all = caption("查看全部", in: last) {
                    await click(all)
                    let detail = try snapshot("dashboard-call-log.png")
                    check(caption("导出CSV", in: detail) != nil && caption("最近调用", in: detail) == nil,
                          "View all opens the full call log rather than replacing the dashboard chart")
                } else { check(false, "View all is visible beside recent calls") }
            }
        } catch { check(false, "dashboard fixture: \(error.localizedDescription)") }
    }
}
#endif
