#if DEBUG
import SwiftUI
import AppKit
import ClipSlotsKit
import Vision

private actor ModelWorkspaceFixtureHTTP: ModelHTTPTransport {
    var count = 0
    var active = 0
    var peak = 0
    func resetPeak() { peak = 0 }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        count += 1; active += 1; peak = max(peak, active)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(30))
        return (Data(#"{"choices":[{"message":{"content":"本地 fixture 测评结果"}}]}"#.utf8), 200)
    }
}

@MainActor enum ModelWorkspaceRegression {
    private static var started = false
    static func schedule(store: SlotStoreObservable) {
        if let path = ProcessInfo.processInfo.environment["CLIPSLOTS_MODEL_CARD_REGRESSION"], !started {
            let root = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            let prefix = URL(fileURLWithPath: "/private/tmp").resolvingSymlinksInPath().path + "/clipslots-model-center-"
            let data = ProcessInfo.processInfo.environment["CLIPSLOTS_DATA_DIR"].map {
                URL(fileURLWithPath: $0).resolvingSymlinksInPath().path
            }
            let config = ProcessInfo.processInfo.environment["CLIPSLOTS_CONFIG_PATH"].map {
                let url = URL(fileURLWithPath: $0)
                // The config need not exist yet. Resolve its existing parent;
                // Foundation otherwise retains /private only for this leaf.
                return url.deletingLastPathComponent().resolvingSymlinksInPath()
                    .appendingPathComponent(url.lastPathComponent).path
            }
            let configIsSymlink = ProcessInfo.processInfo.environment["CLIPSLOTS_CONFIG_PATH"].map {
                (try? FileManager.default.destinationOfSymbolicLink(atPath: $0)) != nil
            } ?? true
            let isolated = Bundle.main.object(forInfoDictionaryKey: "ClipSlotsIsolatedCandidate") as? Bool == true
            guard root.hasPrefix(prefix), data == root + "/data", config == root + "/config.toml",
                  !configIsSymlink, isolated else {
                NSLog("[ClipSlots] Card fixture isolation rejected: root=\(root.hasPrefix(prefix)) data=\(data == root + "/data") config=\(config == root + "/config.toml") marker=\(isolated)")
                exit(2)
            }
            started = true
            Task { await AgentModelConnectionRegression.run(root: URL(fileURLWithPath: root)) }
            return
        }
        if let path = ProcessInfo.processInfo.environment["CLIPSLOTS_AGENT_ORB_REGRESSION"], !started {
            started = true
            Task { await AgentOrbRegression.run(root: URL(fileURLWithPath: path)) }
            return
        }
        if let path = ProcessInfo.processInfo.environment["CLIPSLOTS_INTERACTIVE_DECISION"], !started {
            started = true
            Task { await DecisionForegroundFixture.open(root: URL(fileURLWithPath: path)) }
            return
        }
        if let path = ProcessInfo.processInfo.environment["CLIPSLOTS_INTERACTIVE_STEER"], !started {
            started = true
            Task { await SteerForegroundFixture.open(root: URL(fileURLWithPath: path)) }
            return
        }
        if let path = ProcessInfo.processInfo.environment["CLIPSLOTS_INTERACTIVE_CANDIDATE"], !started {
            started = true
            Task { await InteractiveCandidateFixture.open(store: store, root: URL(fileURLWithPath: path)) }
            return
        }
        if let path = ProcessInfo.processInfo.environment["CLIPSLOTS_NATIVE_MCP_REGRESSION"], !started {
            started = true
            Task { await runAgentNativeMCPRegression(store: store, directory: URL(fileURLWithPath: path)) }
            return
        }
        if let path = ProcessInfo.processInfo.environment["CLIPSLOTS_MARKET_UX_REGRESSION"], !started {
            started = true
            Task { await AgentMarketUXRegression.run(root: URL(fileURLWithPath: path)) }
            return
        }
        if let path = ProcessInfo.processInfo.environment["CLIPSLOTS_MARKET_SYNC_REGRESSION"], !started {
            started = true
            Task { await AgentMarketSyncRegression.run(store: store, root: URL(fileURLWithPath: path)) }
            return
        }
        if let path = ProcessInfo.processInfo.environment["CLIPSLOTS_LAYOUT_REGRESSION"], !started {
            started = true
            Task { await LayoutClarityRegression.run(store: store, root: URL(fileURLWithPath: path)) }
            return
        }
        if let path = ProcessInfo.processInfo.environment["CLIPSLOTS_MARKET_REGRESSION"], !started {
            started = true
            Task { await runAgentAppMarketRegression(store: store, root: URL(fileURLWithPath: path)) }
            return
        }
        guard !started, let path = ProcessInfo.processInfo.environment["CLIPSLOTS_MODEL_REGRESSION"] else { return }
        started = true
        Task { await run(store: store, root: URL(fileURLWithPath: path)) }
    }
    private static func run(store: SlotStoreObservable, root: URL) async {
        var passed: [String] = [], failed: [String] = []
        func check(_ value: Bool, _ name: String) { if value { passed.append(name) } else { failed.append(name) } }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if ProcessInfo.processInfo.environment["CLIPSLOTS_FORGE_DASHBOARD_ONLY"] == "1" {
                let data = root.deletingLastPathComponent().appendingPathComponent("data").resolvingSymlinksInPath().path
                let isolatedData = ProcessInfo.processInfo.environment["CLIPSLOTS_DATA_DIR"].map {
                    URL(fileURLWithPath: $0).resolvingSymlinksInPath().path
                }
                guard Bundle.main.object(forInfoDictionaryKey: "ClipSlotsIsolatedCandidate") as? Bool == true,
                      isolatedData == data else { exit(2) }
                await ForgeDashboardRegression.run(store: store, root: root, check: check)
                let report: [String: Any] = ["ok": failed.isEmpty, "passed": passed,
                                             "failed": failed, "realPaidRequests": 0]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: root.appendingPathComponent("report.json"))
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["CLIPSLOTS_FORGE_TREND_ONLY"] == "1" {
                let data = root.deletingLastPathComponent().appendingPathComponent("data").resolvingSymlinksInPath().path
                let isolatedData = ProcessInfo.processInfo.environment["CLIPSLOTS_DATA_DIR"].map {
                    URL(fileURLWithPath: $0).resolvingSymlinksInPath().path
                }
                guard Bundle.main.object(forInfoDictionaryKey: "ClipSlotsIsolatedCandidate") as? Bool == true,
                      isolatedData == data else { exit(2) }
                await ForgeUsageTrendRegression.run(root: root, check: check)
                let report: [String: Any] = ["ok": failed.isEmpty, "passed": passed,
                                             "failed": failed, "realPaidRequests": 0]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: root.appendingPathComponent("report.json"))
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["CLIPSLOTS_MODEL_LIST_ONLY"] == "1" {
                let data = root.deletingLastPathComponent().appendingPathComponent("data").resolvingSymlinksInPath().path
                let isolatedData = ProcessInfo.processInfo.environment["CLIPSLOTS_DATA_DIR"].map {
                    URL(fileURLWithPath: $0).resolvingSymlinksInPath().path
                }
                guard Bundle.main.object(forInfoDictionaryKey: "ClipSlotsIsolatedCandidate") as? Bool == true,
                      isolatedData == data else { exit(2) }
                await ModelProfileListRegression.run(root: root, check: check)
                let report: [String: Any] = ["ok": failed.isEmpty, "passed": passed,
                                             "failed": failed, "realPaidRequests": 0]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: root.appendingPathComponent("report.json"))
                NSApp.terminate(nil)
                return
            }
            runIsolatedCrateBoundaryProbe(check: check)
            if ProcessInfo.processInfo.environment["CLIPSLOTS_WORKSPACE_LIGHT_ONLY"] == "1" {
                if ProcessInfo.processInfo.environment["CLIPSLOTS_WORKSPACE_COVER_ONLY"] != "1" {
                    await runWorkspaceBeatProbe(directory: root, includeWelcomeCards: false, check: check)
                }
                await runWorkspaceNavigationLoadingProbe(directory: root, check: check)
                let report: [String: Any] = ["ok": failed.isEmpty, "passed": passed, "failed": failed,
                    "realPaidRequests": 0, "systemInputValidated": false,
                    "scope": "native navigation compositor, selection, lifecycle and appearance"]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: root.appendingPathComponent("report.json"))
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["CLIPSLOTS_WORKSPACE_ARCH_ONLY"] == "1" {
                await runWorkspaceArchRasterProbe(directory: root, check: check)
                let report: [String: Any] = ["ok": failed.isEmpty, "passed": passed, "failed": failed,
                    "realPaidRequests": 0, "systemInputValidated": false,
                    "scope": "production Core Animation offscreen raster and Crate isolation boundary"]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: root.appendingPathComponent("report.json"))
                NSApp.terminate(nil)
                return
            }
            let fixture = ModelWorkspaceFixtureHTTP()
            let models = ModelWorkspaceStore(repository: .init(root: root.appendingPathComponent("repository")),
                service: .init(transport: fixture), runHistoricalEvaluations: true)
            await models.load()
            var question = ModelQuestion(); question.title = "遵循指令"; question.prompt = "只回答本地测试"
            var bank = ModelQuestionBank(); bank.name = "隔离测评题库"; bank.questions = [question]
            models.document.banks = [bank]
            let profiles = (0..<14).map { index -> ModelProfile in
                var p = ModelProfile(); p.id = "fixture-\(index)"; p.name = "测试模型 \(index + 1)"
                p.model = p.id; p.endpoint = "http://127.0.0.1:1/chat"; p.requiresKey = false; return p
            }
            models.document.profiles += profiles
            await models.persist()
            await models.start(bankID: bank.id, selectedIDs: Set(profiles.map(\.id)))
            for _ in 0..<100 {
                if models.document.runs.last?.cells.allSatisfy({ $0.state == .succeeded }) == true { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            check(models.document.runs.last?.cells.count == 14 && models.document.runs.last?.cells.allSatisfy({ $0.state == .succeeded }) == true,
                "14 models complete a real scheduled result matrix")
            check(models.catalog?.entries.count == 119, "full bundled catalog loaded into native workspace")
            // Put the sensitive catalog entry on screen in every theme and width.
            models.catalog?.entries.sort {
                let left = $0.displayName.localizedCaseInsensitiveContains("tapnow")
                let right = $1.displayName.localizedCaseInsensitiveContains("tapnow")
                return left && !right
            }
            let peak = await fixture.peak
            check(peak <= 4 && peak > 1, "global concurrency bounded at four with parallel dispatch")
            let requests = await fixture.count
            if let cell = models.document.runs.last?.cells.first {
                await models.retry(cell.id)
                check(await fixture.count == requests, "successful cell cannot resubmit")
                await models.score(cell.id, scores: ["response": 86])
            }
            check(models.document.runs.last.map { ModelRanking.entries(run: $0, kind: .llm).first?.total == 86 } == true,
                "manual scores produce actual ranking")
            await models.start(bankID: bank.id, selectedIDs: [profiles[0].id], questionIDs: [])
            check(models.document.runs.count == 1, "empty subset rejected without a request")
            let storedFile = root.appendingPathComponent("repository/workspace.json")
            let storedBytes = try Data(contentsOf: storedFile)
            let reloaded = ModelWorkspaceStore(repository: .init(root: root.appendingPathComponent("repository")))
            await reloaded.load()
            check(reloaded.document.runs == models.document.runs, "completed results restore byte-equivalent values")
            check(try Data(contentsOf: storedFile) == storedBytes, "unchanged launch preserves exact model workspace bytes")
            await models.setDefault(.agent, id: profiles[0].id)
            let preferences = UserDefaults(suiteName: "com.clipslots.model-fixture-\(UUID().uuidString)")!
            for scope in [AgentBackendScope.sidebar, .workspace] {
                preferences.set(AgentBackendKind.deepseek.rawValue, forKey: scope.preferenceKey)
                let selection = AgentBackendCoordinator.selection(for: scope, defaults: preferences)
                check(!selection.requiresAPIKey && selection.normalized(AgentConfig()).model == profiles[0].model,
                    "\(scope.rawValue) uses the selected unauthenticated LLM without legacy key requirements")
            }
            var disabled = profiles[0]; disabled.enabled = false
            let disabledSaved = await models.saveProfile(disabled, key: "")
            check(!disabledSaved && models.document.profiles.first(where: { $0.id == disabled.id })?.enabled == true,
                  "a default model cannot be disabled silently")
            models.document.defaults[ModelPurpose.agent.rawValue] = "missing-profile"
            ModelConfigurationBridge.update(models.document)
            let missing = AgentBackendCoordinator.selection(for: .sidebar, defaults: preferences)
            check(!(missing.backend is AgentService),
                "missing configured LLM never falls back to legacy provider or credentials")
            AgentBackendCoordinator.setKind(.tika, purpose: .canvasAgent, defaults: preferences)
            AgentBackendCoordinator.setKind(.deepseek, purpose: .agent, defaults: preferences)
            check(AgentBackendCoordinator.kind(for: .sidebar, defaults: preferences, purpose: .canvasAgent) == .tika &&
                  AgentBackendCoordinator.kind(for: .sidebar, defaults: preferences, purpose: .agent) == .deepseek,
                  "Agent and canvas Agent transport choices remain independent")
            await models.setDefault(.agent, id: "")
            var shared = ModelServiceConnection(); shared.name = "本地共享服务"; shared.baseURL = "http://127.0.0.1:1/v1"
            shared.requiresKey = false; shared.concurrency = 1; shared.discoveryURL = "models"
            _ = await models.saveService(shared, key: "")
            for index in 0..<3 {
                var profile = profiles[index]; profile.serviceID = shared.id; profile.endpoint = "chat/completions"
                _ = await models.saveProfile(profile, key: "")
            }
            let beforeShared = await fixture.count
            await fixture.resetPeak()
            await models.start(bankID: bank.id, selectedIDs: Set(profiles.prefix(3).map(\.id)))
            for _ in 0..<100 {
                if models.document.runs.last?.cells.allSatisfy({ $0.state == .succeeded }) == true { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            check(await fixture.count == beforeShared + 3 && models.document.runs.last?.cells.allSatisfy({ $0.state == .succeeded }) == true,
                "three bound models dispatch via shared connection")
            check(await fixture.peak == 1, "shared service concurrency accumulates across three different models")
            if let snapshot = models.document.runs.last?.models.first {
                shared.baseURL = "http://127.0.0.1:2/v1"
                _ = await models.saveService(shared, key: "")
                check(snapshot.endpoint.hasPrefix("http://127.0.0.1:1/") &&
                      models.profiles.first(where: { $0.id == snapshot.id })?.endpoint.hasPrefix("http://127.0.0.1:2/") == true,
                    "native service switch preserves previous run and updates next request")
            }
            if let group = SpecialSlotStorage.shared.loadIndex().specialSlots.first,
               let content = SpecialSlotStorage.shared.getOrUnknown(1, in: group.id) {
                let revision = BatchGenerationSource.revision(of: content)
                let saved = try store.writeModelQuestion(groupID: group.id, slot: 1, expectedRevision: revision, text: "同步正文")
                check(saved.plainText == "同步正文", "question write reaches authoritative slot")
                do {
                    _ = try store.writeModelQuestion(groupID: group.id, slot: 1, expectedRevision: revision, text: "过期正文")
                    check(false, "stale slot edit is rejected")
                } catch { check(SpecialSlotStorage.shared.getOrUnknown(1, in: group.id)?.plainText == "同步正文", "stale slot edit is rejected") }
            } else { check(false, "isolated fixture slot is available") }
            let datasetPage = try SpecialSlotStorage.shared.createPage(name: "Forge 实验数据", withDefaultGroup: false)
            let datasetIDs = try (1...4).map { index -> String in
                let group = try SpecialSlotStorage.shared.createSpecialSlot(name: "数据集 \(index)", pageId: datasetPage.page.id)
                let snapshot = try store.captureSlotEditor(slot: 1, groupID: group.id)
                try store.saveSlotEditor(snapshot, body: AgentSlotBody(text: "Forge 样本 \(index)"), attachments: [])
                return group.id
            }
            let data = try await models.prepareForgeDataset(groupIDs: datasetIDs, kind: .llm, slotCount: 10)
            check(data.bank.questions.map(\.groupID) == datasetIDs.map(Optional.some), "four selected groups become distinct ordered samples")
            do {
                _ = try await models.prepareForgeDataset(groupIDs: datasetIDs + ["fifth"], kind: .llm, slotCount: 10)
                check(false, "five groups rejected")
            } catch { check(true, "five groups rejected") }
            let gsbModels = Set(profiles.prefix(2).map(\.id))
            check(await models.startForge(data, selectedIDs: gsbModels, baselineID: profiles[0].id), "GSB starts a real fixture run")
            for _ in 0..<120 {
                if models.document.runs.last?.cells.allSatisfy({ $0.state == .succeeded }) == true { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            if let run = models.document.runs.last, run.gsbBaselineID == profiles[0].id {
                check(run.cells.count == 8 && run.cells.allSatisfy { $0.state == .succeeded }, "GSB executes four datasets against both models")
                for (index, cell) in run.cells.filter({ $0.modelID == profiles[1].id }).enumerated() {
                    await models.voteGSB(cell.id, verdict: index == 0 ? .good : index == 1 ? .bad : .same)
                }
                if let baseline = run.cells.first(where: { $0.modelID == profiles[0].id }) {
                    await models.voteGSB(baseline.id, verdict: .good)
                    check(models.evaluationCell(baseline.id)?.gsbVerdict == nil, "GSB cannot score the baseline")
                }
                if let saved = models.document.runs.last {
                    let entry = ModelGSB.entries(run: saved).first
                    check(entry?.good == 1 && entry?.same == 2 && entry?.bad == 1, "GSB aggregates actual win/tie/loss votes")
                    check(ModelGSB.entries(run: saved, groupID: datasetIDs[0]).first?.good == 1, "GSB results filter by group")
                    let decoded = try JSONDecoder().decode(ModelEvaluationRun.self, from: JSONEncoder().encode(saved))
                    check(decoded == saved, "GSB baseline, datasets and votes survive serialization")
                }
            } else { check(false, "GSB run snapshot exists") }
            let footprint = ForgeFootprint.read()
            check(footprint.resident ?? 0 > 0 && footprint.disk.count == 3, "overview has real process memory and three disk measurements")
            let sliceInputs: [ForgeFootprint.Area: Int64] = [.slots: 56, .canvas: 29, .cinemap: 15]
            let slices = ForgeDiskPie.slices(for: sliceInputs)
            check(slices.map(\.id) == [.slots, .canvas, .cinemap] &&
                  slices.map { ForgeDiskPie.label($0.share) } == ["56%", "29%", "15%"], "disk slices represent actual proportions")
            let partial = ForgeDiskPie.slices(for: [.slots: 995, .canvas: 5])
            check(partial.count == 2 && ForgeDiskPie.label(partial[1].share) == "<1%" &&
                  ForgeDiskPie.slices(for: [.slots: 0]).isEmpty &&
                  ForgeDiskPie.slices(for: [.cinemap: 1]).first?.share == 1, "disk pie handles tiny, unavailable and single categories")
            func centeredHit(_ slice: ForgeDiskPie.Slice, in all: [ForgeDiskPie.Slice]) -> Bool {
                let point = CGPoint(x: slice.region.center.x * 200, y: slice.region.center.y * 200)
                return ForgeDiskPie.area(at: point, side: 200, slices: all) == slice.id
            }
            check(slices.allSatisfy { centeredHit($0, in: slices) } &&
                  ForgeDiskPie.area(at: .zero, side: 200, slices: slices) == nil,
                  "partition hover follows each rounded block and excludes outside bounds")
            let skewedDisk: [ForgeFootprint.Area: Int64] = [.slots: 9_836_756_256, .canvas: 224_568_507, .cinemap: 90_210_018]
            let skewed = ForgeDiskPie.slices(for: skewedDisk)
            check(skewed.map { ForgeDiskPie.label($0.share) } == ["97%", "2%", "<1%"] &&
                  skewed.allSatisfy { centeredHit($0, in: skewed) },
                  "97 percent disk retains both small rounded blocks and exact percentages")
            let scenarios: [[ForgeFootprint.Area: Int64]] = [
                [.slots: 34, .canvas: 33, .cinemap: 33], sliceInputs,
                [.slots: 85, .canvas: 12, .cinemap: 3], skewedDisk,
                [.slots: 5, .canvas: 995], [.cinemap: 100],
                [.slots: 1_000_000_000, .canvas: 1, .cinemap: 1]
            ]
            for (index, scenario) in scenarios.enumerated() {
                let regions = ForgeDiskPie.slices(for: scenario)
                check(regions.allSatisfy { abs($0.region.fraction - $0.share) < 0.00002 &&
                    $0.region.outline.allSatisfy { $0.x.isFinite && $0.y.isFinite &&
                        $0.x >= -0.0001 && $0.x <= 1.0001 && $0.y >= -0.0001 && $0.y <= 1.0001 }
                }, "partition case \(index) preserves measured areas and finite disk bounds")
                let paths = regions.map { $0.path(side: 200) }
                var nonoverlap = true
                for y in stride(from: 2, through: 198, by: 4) {
                    for x in stride(from: 2, through: 198, by: 4) {
                        let point = CGPoint(x: x, y: y)
                        if paths.filter({ $0.contains(point) }).count > 1 { nonoverlap = false }
                    }
                }
                check(nonoverlap, "partition case \(index) never overlaps adjacent hit regions")
            }
            let gutterPair = slices[0].region.outline.flatMap { a in
                slices[1].region.outline.map { b in (a, b, hypot(a.x - b.x, a.y - b.y)) }
            }.min { $0.2 < $1.2 }
            if let (a, b, _) = gutterPair {
                check(ForgeDiskPie.area(at: CGPoint(x: (a.x + b.x) * 100, y: (a.y + b.y) * 100),
                                        side: 200, slices: slices) == nil,
                      "the visible gutter between the two largest blocks is not interactive")
            } else { check(false, "the visible gutter between the two largest blocks is not interactive") }
            for (name, dark, width, disk) in [
                ("reference-light", false, 700.0, sliceInputs.mapValues { $0 * 100_000_000 }),
                ("current-light", false, 700.0, skewedDisk),
                ("current-dark", true, 700.0, skewedDisk),
                ("compact-dark", true, 280.0, skewedDisk),
                ("empty-light", false, 400.0, [.slots: 0, .canvas: 0, .cinemap: 0]),
                ("single-dark", true, 400.0, [.canvas: 1_048_576])
            ] {
                let card = ForgeDiskCard(footprint: .init(resident: 322 * 1_048_576, disk: disk),
                                         width: width, refreshing: false, highlighted: .constant(nil), onRefresh: {})
                    .frame(width: width)
                    .padding(2)
                let host = NSHostingView(rootView: card)
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.frame.size = host.fittingSize
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                    throw ModelWorkspaceError.response
                }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent("forge-disk-\(name).png"))
            }
            for (area, bytes) in [("imported_attachments", 56), ("canvas", 29), ("cinemap-original", 15)] {
                let folder = ClipSlotsPaths.dataRoot.appendingPathComponent(area)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(count: bytes * 16384).write(to: folder.appendingPathComponent("forge-disk-fixture.bin"))
            }
            let refreshedFootprint = ForgeFootprint.read()
            check(refreshedFootprint.disk != footprint.disk &&
                  refreshedFootprint.slices.count == 3 &&
                  refreshedFootprint.slices.allSatisfy { slice in
                      let total = refreshedFootprint.disk.values.reduce(0, +)
                      return abs(slice.share - Double(refreshedFootprint.disk[slice.id] ?? 0) / Double(total)) < 0.0000001
                  }, "refresh rebuilds the cached regions from newly measured disk bytes")
            await models.setDefault(.canvasText, id: profiles[1].id)
            check(models.defaultProfile(.canvasText)?.id == profiles[1].id, "quick switch resolves next Canvas API request")
            if let entry = models.catalog?.entries.first(where: { $0.model == "tapnow-image-turbo" }) {
                for dark in [false, true] {
                    // Sheet content is transparent; supply its native window background
                    // when capturing the hosting view without the surrounding panel.
                    let host = NSHostingView(rootView: ModelProfileEditor(profile: entry.draft(), models: models)
                        .environment(\.colorScheme, dark ? .dark : .light)
                        .background(dark ? Color(red: 0.14, green: 0.15, blue: 0.17) : Color.white))
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 740),
                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    window.makeKeyAndOrderFront(nil)
                    try await Task.sleep(for: .milliseconds(240))
                    host.layoutSubtreeIfNeeded()
                    if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: bitmap)
                        guard let cg = bitmap.cgImage else { throw ModelWorkspaceError.response }
                        let request = VNRecognizeTextRequest()
                        request.recognitionLevel = .accurate; request.recognitionLanguages = ["zh-Hans", "en-US"]
                        try VNImageRequestHandler(cgImage: cg).perform([request])
                        let text = (request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []).joined()
                        check(text.contains("目录关联") && text.contains("图像极速模型"),
                            "editor/\(dark) bound catalog model and association visibly rendered")
                        check(!text.localizedCaseInsensitiveContains("tapnow"),
                            "editor/\(dark) has no source brand in visible binding label")
                        try bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent(
                            "editor-\(dark ? "dark" : "light").png"))
                    } else { check(false, "editor bitmap unavailable") }
                    window.close()
                }
            } else { check(false, "editor catalog fixture unavailable") }
        } catch { failed.append(error.localizedDescription) }
        let report: [String: Any] = ["ok": failed.isEmpty, "passed": passed, "failed": failed, "realPaidRequests": 0]
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: root.appendingPathComponent("report.json"))
        NSApp.terminate(nil)
    }
}
#endif
