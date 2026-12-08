#if DEBUG
import AppKit
import Security
import SwiftUI
import WebKit
import ClipSlotsKit

/// Exercises the production model-center transaction with disposable credentials
/// and an injected local verification transport. Never reads an installed profile.
@MainActor enum AgentModelConnectionRegression {
    static func run(root: URL) async {
        var passed: [String] = [], failed: [String] = []
        var ownedReferences: [ModelCredentialReference] = []
        func check(_ value: Bool, _ name: String) {
            if value { passed.append(name) } else { failed.append(name) }
        }
        func wait(_ condition: () -> Bool) async {
            for _ in 0..<150 {
                if condition() { return }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        func settle() async { try? await Task.sleep(for: .milliseconds(180)) }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let repository = ModelWorkspaceRepository(root: root.appendingPathComponent("repository"))
            var empty = ModelWorkspaceDocument()
            empty.legacyImported = true; empty.credentialBindings = [:]
            let previous = try await repository.load()
            let existed = FileManager.default.fileExists(atPath: root.appendingPathComponent("repository/workspace.json").path)
            _ = try await repository.save(empty, expectedRevision: existed ? previous.revision : nil)
            let models = ModelWorkspaceStore(repository: repository)
            await models.load()
            let prefs = UserDefaults(suiteName: "model-card-fixture-\(UUID().uuidString)")!
            var verifications = 0, connected = 0
            let controller = AgentConnectionController(scope: .sidebar, purpose: .agent,
                defaults: prefs, models: models, verify: { _, _ in verifications += 1 })
            for provider in [AgentAPIProvider.claude, .gemini, .gpt, .deepseek, .grok, .kimi] {
                controller.select(provider)
                controller.modelID = "fixture-" + provider.rawValue
                controller.keyDraft = "card-fixture-" + provider.rawValue
                controller.connect { connected += 1 }
                await wait { !controller.busy }
                let profile = models.defaultProfile(.agent)
                check(controller.error == nil && profile?.model == "fixture-" + provider.rawValue,
                      "\(provider.name): connection saves centrally and selects Agent default")
                check(profile.map(AgentConnectionController.brand) == provider,
                      "\(provider.name): provider identity survives central resolution")
                check(ModelConfigurationBridge.profile(.agent)?.id == profile?.id,
                      "\(provider.name): runtime receives central selection")
                check(controller.keyDraft.isEmpty, "\(provider.name): transient key clears after save")
                ownedReferences += models.document.credentialBindings?.values.map(\.reference) ?? []
            }
            check(connected == 6 && verifications == 6, "six connections invoke verification and completion once each")
            check(prefs.data(forKey: AgentConnectionPreferences.key(scope: "sidebar")) == nil,
                  "onboarding never writes legacy independent profile preferences")
            controller.select(.gpt)
            let gptID = controller.selectedProfileID!
            let canvas = AgentConnectionController(scope: .sidebar, purpose: .canvasAgent,
                defaults: prefs, models: models, verify: { _, _ in verifications += 1 })
            canvas.select(.gpt)
            check(canvas.selectedProfileID == gptID && canvas.keyDraft.isEmpty,
                  "canvas onboarding reuses model metadata without filling a secret")
            let beforeMissing = verifications
            canvas.connect { connected += 1 }
            await wait { !canvas.busy }
            check(canvas.error != nil && verifications == beforeMissing && models.defaultProfile(.canvasAgent) == nil,
                  "missing canvas key cannot borrow Agent credentials or verify")
            canvas.keyDraft = "card-fixture-canvas"
            canvas.connect { connected += 1 }
            await wait { !canvas.busy }
            let agentID = ModelCredentialBinding.id(profileID: gptID, scope: .agent)
            let canvasID = ModelCredentialBinding.id(profileID: gptID, scope: .canvasAgent)
            let a = models.document.credentialBindings?[agentID]?.reference
            let c = models.document.credentialBindings?[canvasID]?.reference
            check(canvas.error == nil && a != nil && c != nil && a != c,
                  "Agent and canvas Agent use separate keychain identities for the same model")
            check(models.document.profiles.filter { $0.managedRuntime == nil }.count == 6,
                  "connecting another purpose creates no duplicate brand model")
            ownedReferences += models.document.credentialBindings?.values.map(\.reference) ?? []

            let beforeCentralSave = verifications
            let sidebarProfile = models.document.profiles.first { $0.id == gptID }!
            check(await models.saveAPIConfigurations([
                .init(profile: sidebarProfile, scope: .canvasAgent, key: "card-fixture-forge-sidebar")
            ], defaults: [.canvasAgent: gptID]), "Forge saves the sidebar key without invoking onboarding")
            ownedReferences += models.document.credentialBindings?.values.map(\.reference) ?? []
            let spaceModel = AgentChatModel(displayName: "Fixture Space")
            let projectModel = AgentChatModel(displayName: "Fixture Canvas", canvasProjectID: "fixture-project")
            let workspaceModel = AgentChatModel(displayName: "Fixture Agent", backendScope: .workspace)
            let spaceProfile = ModelConfigurationBridge.profile(spaceModel.modelPurpose)
            let projectProfile = ModelConfigurationBridge.profile(projectModel.modelPurpose)
            let workspaceProfile = ModelConfigurationBridge.profile(workspaceModel.modelPurpose)
            if let spaceProfile, let projectProfile, let workspaceProfile {
                check(spaceProfile.keyAccount == projectProfile.keyAccount && spaceProfile.keyAccount != workspaceProfile.keyAccount,
                      "Space and Canvas reuse the saved sidebar key; the dedicated Agent keeps its own key")
                for profile in [spaceProfile, projectProfile, spaceProfile] {
                    let state = await ModelCredentialVault.keyState(for: profile)
                    check(state.hasKey && state.error == nil, "opening/reopening the sidebar can use the Forge key")
                }
                check(await models.authorizeCredential(profileID: gptID, scope: .canvasAgent),
                      "authorizing a saved key in Forge needs no provider verification")
            } else { check(false, "all three entry points resolve their configured model") }
            check(verifications == beforeCentralSave, "Forge save, reopen and local authorization send no verification request")

            var central = models.document.profiles.first { $0.id == gptID }!
            central.name = "中心修改名称"; central.model = "center-updated-model"
            var pricing = ModelPricing()
            pricing.currency = "USD"; pricing.inputPerMillion = 2; pricing.outputPerMillion = 3
            central.pricing = pricing
            check(await models.saveProfile(central, key: ""), "center editor metadata transaction succeeds")
            controller.synchronize()
            check(controller.modelName == central.name && controller.modelID == central.model && controller.keyDraft.isEmpty,
                  "center changes refresh untouched onboarding fields with no secret refill")
            controller.modelName = "卡片修改名称"
            central.name = "中心再次修改"
            _ = await models.saveProfile(central, key: "")
            controller.synchronize()
            check(controller.modelName == "卡片修改名称", "center updates do not overwrite an in-progress form")
            controller.back(); controller.select(.gpt)
            check(controller.modelName == central.name, "returning to the brand reloads current central metadata")
            controller.modelName = "从卡片同步"
            let referenceBefore = models.document.credentialBindings?[agentID]?.reference
            controller.connect { connected += 1 }
            await wait { !controller.busy }
            check(controller.error == nil && models.document.profiles.first { $0.id == gptID }?.name == "从卡片同步",
                  "blank-key onboarding edits update the same central model")
            check(models.document.credentialBindings?[agentID]?.reference == referenceBefore &&
                  models.document.profiles.first { $0.id == gptID }?.pricing == central.pricing,
                  "blank-key edits preserve existing scoped credential and pricing")

            let rejected = AgentConnectionController(scope: .sidebar, defaults: prefs, models: models,
                verify: { _, key in throw ModelWorkspaceError.invalid("rejected: " + key) })
            rejected.select(.kimi); rejected.keyDraft = "card-fixture-rejected"
            let beforeReject = models.document
            rejected.connect {}
            await wait { !rejected.busy }
            check(rejected.error != nil && rejected.error?.contains("card-fixture-rejected") == false &&
                  rejected.keyDraft.isEmpty && models.document == beforeReject,
                  "verification failures redact secrets and preserve central configuration")

            let secretMetadata = AgentConnectionController(scope: .sidebar, defaults: prefs, models: models,
                verify: { _, _ in check(false, "secret-bearing metadata must not reach verification") })
            secretMetadata.select(.grok); secretMetadata.modelID = "card-fixture-metadata"
            secretMetadata.keyDraft = secretMetadata.modelID
            secretMetadata.connect {}
            await wait { !secretMetadata.busy }
            check(secretMetadata.error != nil && models.document == beforeReject,
                  "metadata containing a key is rejected before URL construction and transport")

            let stale = AgentConnectionController(scope: .sidebar, defaults: prefs, models: models,
                verify: { profile, _ in
                    var newer = models.document.profiles.first { $0.id == profile.id }!
                    newer.name = "并发中心编辑"
                    _ = await models.saveProfile(newer, key: "")
                })
            stale.select(.grok); stale.modelName = "过期表单"
            stale.connect {}
            await wait { !stale.busy }
            check(stale.error != nil && models.document.profiles.first { $0.id == stale.selectedProfileID }?.name == "并发中心编辑",
                  "concurrent center edits are preserved across connection verification")

            let cancelled = AgentConnectionController(scope: .sidebar, defaults: prefs, models: models,
                verify: { _, _ in try await Task.sleep(for: .seconds(1)) })
            cancelled.select(.claude); cancelled.keyDraft = "card-fixture-cancelled"
            let beforeCancel = models.document
            cancelled.connect { check(false, "cancelled verification must not complete") }
            cancelled.cancel()
            await wait { !cancelled.busy }
            check(models.document == beforeCancel && cancelled.keyDraft.isEmpty,
                  "dismissing verification preserves central configuration and clears input")

            let json = String(data: try JSONEncoder().encode(models.document), encoding: .utf8)!
            check(!json.contains("card-fixture-"), "persisted model document contains no fixture secret values")
            controller.back()
            NativeAccessibilityProbe.enable()
            let host = NSHostingView(rootView: ScrollView {
                AgentConnectionPanel(connection: controller, onConnected: {})
            })
            let window = NSWindow(contentRect: .init(x: 80, y: 50, width: 440, height: 840),
                styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            window.title = "ClipSlots · 六卡与模型中心同步"
            window.makeKeyAndOrderFront(nil)
            func web() -> WKWebView? {
                NativeAccessibilityProbe.elements(host).compactMap { $0 as? WKWebView }.first
            }
            func picker() async -> WKWebView? {
                for _ in 0..<150 {
                    if let view = web(), !view.isLoading,
                       (try? await view.evaluateJavaScript("""
                        typeof window.lineDiagnostics === 'function' &&
                        window.lineDiagnostics().mode === 'picker' &&
                        document.querySelectorAll('#picker [data-brand]').length === 6
                        """)) as? Bool == true { return view }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                return nil
            }
            func press(_ id: String) -> Bool {
                NativeAccessibilityProbe.elements(host).first {
                    ($0.accessibilityIdentifier?() ?? "") == id
                }?.accessibilityPerformPress?() == true
            }
            await wait { web() != nil }
            for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: appearance)
                await settle()
                let ready = await picker() != nil
                check(ready, "\(label): original six-card renderer is ready")
                host.layoutSubtreeIfNeeded()
                if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent("six-cards-\(label).png"))
                }
                for provider in [AgentAPIProvider.claude, .gemini, .gpt, .deepseek, .grok, .kimi] {
                    guard let view = await picker() else {
                        check(false, "\(label)/\(provider.name): picker document becomes ready")
                        continue
                    }
                    _ = try? await view.evaluateJavaScript("document.querySelector('#picker [data-brand=\"\(provider.rawValue)\"]').click()")
                    await wait { controller.provider == provider }
                    check(controller.provider == provider && controller.selectedProfileID != nil && controller.keyDraft.isEmpty,
                          "\(label)/\(provider.name): brand opens synchronized native form")
                    await settle()
                    check(press("agent-api-back"), "\(label)/\(provider.name): native back control returns to picker")
                    await wait { controller.provider == nil }
                    await settle()
                }
            }
            window.close()
            await checkSidebarRecovery(root: root, models: models, defaults: prefs, mode: .edit, check: check)
            await checkSidebarRecovery(root: root, models: models, defaults: prefs, mode: .canvas, check: check)
        } catch { failed.append(error.localizedDescription) }
        // Remove only identities created by this fixture, without inspecting any
        // existing keychain item or changing installed application credentials.
        for reference in Dictionary(ownedReferences.map { ($0.account, $0) }, uniquingKeysWith: { a, _ in a }).values {
            if reference.service == ModelCredentialReference.managedService {
                try? await ModelCredentialVault.delete(reference)
            }
        }
        let result: [String: Any] = ["ok": failed.isEmpty, "passed": passed, "failed": failed,
            "remoteRequests": 0, "realCredentialsUsed": false, "systemMouseVerified": false,
            "scope": "production centralized configuration, scoped keychain, native six-card forms"]
        try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: root.appendingPathComponent("report.json"))
        print("Model card connection: \(passed.count) passed; \(failed.count) failed")
        NSApp.terminate(nil)
    }

    private static func checkSidebarRecovery(root: URL, models: ModelWorkspaceStore, defaults: UserDefaults,
                                             mode: WorkspaceMode, check: (Bool, String) -> Void) async {
        let surface = mode == .edit ? "Space" : "Canvas"
        let status = mode == .edit ? errSecInteractionNotAllowed : errSecUserCanceled
        let model = AgentChatModel(displayName: "Fixture \(surface) sidebar")
        model.draft = "保留这条未发送的消息"
        let configuration = models.document
        let connection = AgentConnectionController(scope: .sidebar, purpose: .canvasAgent,
            defaults: defaults, models: models)
        var probes = 0
        let sidebar = AgentSidebarView(model: model, isVisible: .constant(true), workspaceMode: mode,
            credentialStateProvider: {
                probes += 1
                if probes == 3 { return (true, nil) }
                return (false, .osStatus(probes == 1 ? errSecInteractionNotAllowed : status))
            }, connectionController: connection)
        let host = NSHostingView(rootView: sidebar)
        let window = NSWindow(contentRect: .init(x: 80, y: 50, width: 440, height: 880),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func element(_ id: String) -> AnyObject? {
            NativeAccessibilityProbe.elements(host).first { $0.accessibilityIdentifier?() == id }
        }
        func wait(_ test: () -> Bool) async -> Bool {
            for _ in 0..<100 {
                if test() { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return false
        }
        func sixCardsRendered() async -> Bool {
            for _ in 0..<100 {
                if let web = NativeAccessibilityProbe.elements(host).compactMap({ $0 as? WKWebView }).first,
                   (try? await web.evaluateJavaScript("document.querySelectorAll('#picker [data-brand]').length === 6")) as? Bool == true {
                    return true
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return false
        }
        check(await wait { element("agent-api-custom") != nil } && probes == 1,
              "\(surface) opens directly to API selection on a passive Keychain denial")
        check(await sixCardsRendered(), "\(surface) renders all six cards before any recovery button is pressed")
        if mode == .edit {
            try? await Task.sleep(for: .milliseconds(380))
            host.layoutSubtreeIfNeeded()
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?
                    .write(to: root.appendingPathComponent("侧栏直接打开六张API卡片.png"))
            }
        }
        check(element("agent-sidebar-return-to-chat")?.accessibilityPerformPress?() == true,
              "\(surface) can return to the conversation with its key still locked")
        check(await wait { element("agent-sidebar-choose-api") != nil } && probes == 1,
              "\(surface) returning does not reopen or read the key again")
        check(element("agent-sidebar-reauthorize")?.accessibilityPerformPress?() == true,
              "\(surface) retains the option to authorize the same key")
        check(await wait { element("agent-api-custom") != nil } && probes == 2,
              "\(surface) returns to the picker when explicit authorization is denied")
        check(element("agent-sidebar-return-to-chat")?.accessibilityPerformPress?() == true,
              "\(surface) can return after a renewed denial")
        _ = await wait { element("agent-sidebar-reauthorize") != nil }
        check(element("agent-sidebar-reauthorize")?.accessibilityPerformPress?() == true,
              "\(surface) can retry the original key")
        check(await wait { probes == 3 && element("agent-sidebar-reauthorize") == nil }
              && element("agent-api-custom") == nil,
              "\(surface) stays in the conversation after authorizing the saved key")
        check(model.draft == "保留这条未发送的消息" && models.document == configuration,
              "\(surface) recovery preserves the draft, default model and credential bindings")
    }
}
#endif
