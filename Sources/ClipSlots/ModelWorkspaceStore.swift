import SwiftUI
import ClipSlotsKit
import AppKit

/// Owned independently; neither pointer movement nor Agent tokens publish here.
@MainActor
final class ModelWorkspaceStore: ObservableObject {
    static let shared = ModelWorkspaceStore()
    @Published var document = ModelWorkspaceDocument()
    @Published var loaded = false
    @Published var message: String?
    @Published var drafts: [ModelQuestion] = []
    @Published var generatingQuestions = false
    @Published var selectedRunID: String?
    @Published var cliCapabilities: [GenerationCapability] = []
    @Published var discoveringCLI = false
    @Published var catalog: TapNowModelCatalog?
    @Published var discoveredModels: [String: [DiscoveredModel]] = [:]
    @Published var discoveringServiceID: String?
    @Published var savingConfiguration = false
    @Published var usageRecords: [ModelUsageRecord] = []
    @Published var usageError: String?
    private let repository: ModelWorkspaceRepository
    private let service: ModelEvaluationService
    private let runHistoricalEvaluations: Bool
    private var expectedRevision: String?
    private var writeTask: Task<Void, Never>?
    private var tasks: [String: Task<Void, Never>] = [:]
    private var activeModels: [String: Int] = [:]
    private var writable = true
    private var loading = false
    init(repository: ModelWorkspaceRepository = ModelWorkspaceRepository(),
         service: ModelEvaluationService = ModelEvaluationService(),
         runHistoricalEvaluations: Bool = false) {
        self.repository = repository; self.service = service
        self.runHistoricalEvaluations = runHistoricalEvaluations
    }
    var profiles: [ModelProfile] {
        document.profiles.filter { $0.enabled && $0.managedRuntime == nil }.compactMap { try? ModelHubResolver.resolve($0, services: document.services ?? []) }
    }
    var canWrite: Bool { writable && loaded && !savingConfiguration }
    private var currentDefaults: [String: String] { document.defaults.filter { $0.key != ModelPurpose.questions.rawValue } }
    private func isRunnable(_ run: ModelEvaluationRun) -> Bool {
        runHistoricalEvaluations || run.models.contains { $0.usageScope != nil && $0.usageScope != .evaluation }
    }
    func supports(_ profile: ModelProfile, purpose: ModelPurpose) -> Bool {
        guard profile.kind == purpose.kind, !profile.isCLI, profile.managedRuntime == nil else { return false }
        if purpose.kind == .llm { return profile.contract.isText }
        let audioType = catalog?.entries.first(where: { $0.id == profile.catalogID })?.audioType
        switch purpose {
        case .canvasSpeech: return audioType == nil || audioType == "speech"
        case .canvasMusic: return profile.contract != .audioSpeech && (audioType == nil || audioType == "music")
        case .canvasSound: return profile.contract != .audioSpeech && (audioType == nil || audioType == "sound")
        default: return true
        }
    }
    func canvasProfile(for node: CanvasNode) -> ModelProfile? {
        guard !node.kind.isRetired, let id = node.modelProfileID else { return nil }
        let purpose = Self.purpose(for: node)
        let profile = id == "__default__" ? defaultProfile(purpose) : profiles.first { $0.id == id }.flatMap {
            try? ModelManagedResolver.resolve($0, document: document, scope: .init(purpose: purpose))
        }
        return profile.flatMap { supports($0, purpose: purpose) ? $0 : nil }
    }
    func canvasTextProfile(for node: CanvasNode) -> ModelProfile? {
        var textNode = node
        if node.kind == .slot {
            textNode.kind = .text
            textNode.modelProfileID = node.slotTextModelProfileID
        }
        return textNode.modelProfileID == nil ? defaultProfile(.canvasText) : canvasProfile(for: textNode)
    }
    static func purpose(for node: CanvasNode) -> ModelPurpose {
        switch node.kind {
        case .text: return .canvasText
        case .video: return .canvasVideo
        case .audio:
            switch node.tools?.audio.scene ?? .music {
            case .speech: return .canvasSpeech
            case .music: return .canvasMusic
            case .sound: return .canvasSound
            case .voiceDesign: return .canvasAudio
            }
        default: return .canvasImage
        }
    }
    func evaluationCell(_ id: String) -> ModelEvaluationCell? {
        guard let (r, c) = locate(id) else { return nil }
        return document.runs[r].cells[c]
    }
    func beginCanvas(question: ModelQuestion, profile: ModelProfile) async -> String? {
        do { try catalog?.entries.first(where: { $0.id == profile.catalogID })?.validate(question: question, profile: profile) }
        catch { message = error.localizedDescription; return nil }
        var bank = ModelQuestionBank(); bank.name = "画布 · \(profile.name)"; bank.questions = [question]
        guard let runID = await enqueue(bank: bank, profiles: [profile], scheduling: false),
              let cell = document.runs.first(where: { $0.id == runID })?.cells.first else { return nil }
        return cell.id
    }
    func resumeCanvas(_ id: String) async {
        guard let cell = evaluationCell(id) else { return }
        if cell.state == .queued { schedule() }
        else if cell.state == .polling || (cell.state == .unknown && cell.taskID != nil) {
            changeCell(id) { $0.state = .queued }
            await persist(); schedule()
        }
    }
    func defaultProfile(_ purpose: ModelPurpose) -> ModelProfile? {
        let id = document.defaults[purpose.rawValue] ?? (purpose.kind == .audio ? document.defaults[ModelPurpose.canvasAudio.rawValue] : nil)
        guard let id else { return nil }
        return profiles.first { $0.id == id && supports($0, purpose: purpose) }.flatMap {
            try? ModelManagedResolver.resolve($0, document: document, scope: .init(purpose: purpose))
        }
    }
    func load() async {
        guard !loaded, !loading else { return }
        loading = true; defer { loading = false }
        do {
            let saved = try await repository.load()
            document = saved
            let exists = FileManager.default.fileExists(atPath: await repository.root.appendingPathComponent("workspace.json").path)
            expectedRevision = exists ? saved.revision : nil
            // A terminated POST remains unknown. Confirmed task IDs remain resumable.
            for r in document.runs.indices {
                for c in document.runs[r].cells.indices where document.runs[r].cells[c].state == .running {
                    document.runs[r].cells[c].state = .unknown
                    document.runs[r].cells[c].detail = "上次运行中断，提交状态未知，请核对原服务。"
                }
            }
            loaded = true
            do { catalog = try TapNowModelCatalog.load() } catch { message = error.localizedDescription }
            if !document.legacyImported {
                var profile = ModelProfile()
                profile.id = "legacy-agent-deepseek"; profile.name = "已有 Agent API"
                profile.model = UserDefaults.standard.string(forKey: AgentPreferences.modelKey) ?? AgentConfig.defaultModel
                profile.endpoint = UserDefaults.standard.string(forKey: AgentPreferences.endpointKey) ?? AgentConfig.defaultEndpoint.absoluteString
                profile.legacyKeyAccount = AgentKeychain.account
                if (try? profile.validate()) != nil {
                    document.profiles.append(profile)
                    // Migration preserves existing Agent selection, including Tika.
                }
                document.legacyImported = true
            }
            if document.credentialBindings == nil {
                // Import only metadata. Keychain access is deferred until use.
                for scope in ["sidebar", "workspace"] {
                    if var legacy = AgentConnectionPreferences.profile(scope: scope) {
                        legacy.id += "-" + scope
                        if !document.profiles.contains(where: { $0.id == legacy.id }) { document.profiles.append(legacy) }
                        let purpose: ModelPurpose = scope == "sidebar" ? .canvasAgent : .agent
                        document.defaults[purpose.rawValue] = legacy.id
                    }
                }
                if document.defaults[ModelPurpose.agent.rawValue] == nil,
                   document.profiles.contains(where: { $0.id == "legacy-agent-deepseek" }) {
                    document.defaults[ModelPurpose.agent.rawValue] = "legacy-agent-deepseek"
                }
                for purpose in [ModelPurpose.canvasAgent, .canvasText] where document.defaults[purpose.rawValue] == nil {
                    document.defaults[purpose.rawValue] = document.defaults[ModelPurpose.agent.rawValue]
                }
                if let gateway = ModelSpecialProfiles.legacyGateway() {
                    document.profiles.append(gateway)
                    for purpose in [ModelPurpose.agent, .canvasAgent] {
                        document.defaults[ModelSpecialProfiles.gatewayDefault(purpose)] = gateway.id
                    }
                }
                ModelManagedResolver.prepareLegacyBindings(in: &document)
            }
            for provider in CanvasCloudConfiguration.Provider.available {
                let profile = ModelSpecialProfiles.cloud(provider)
                if !document.profiles.contains(where: { $0.id == profile.id }) { document.profiles.append(profile) }
            }
            if document != saved { await persist() }
            ModelConfigurationBridge.update(document)
            await refreshUsage()
        } catch { writable = false; message = error.localizedDescription }
    }
    /// Serialize writes but do not replace newer UI mutations with an older snapshot.
    func persist() async {
        guard writable, loaded else { return }
        let previous = writeTask
        let task = Task { @MainActor in
            await previous?.value
            guard writable else { return }
            let snapshot = document
            do {
                let saved = try await repository.save(snapshot, expectedRevision: expectedRevision)
                expectedRevision = saved.revision
                document.revision = saved.revision
            } catch { writable = false; message = error.localizedDescription }
        }
        writeTask = task; await task.value
    }
func refreshUsage() async {
        do {
            usageRecords = try await ModelUsageLedger.shared.load()
            usageError = await ModelUsageLedger.shared.lastWriteFailed ? "有调用未能写入本机用量记录，统计可能不完整。" : nil
        }
        catch { usageError = "用量记录暂时无法读取，请稍后重试。" }
    }
    /// A configuration transaction joins the same write queue as task updates.
    /// Only configuration fields are published, preserving edits during Keychain I/O.
    private func configure(_ operation: @escaping @MainActor () async throws -> ModelWorkspaceDocument) async -> Bool {
        guard canWrite, !savingConfiguration else { return false }
        savingConfiguration = true
        defer { savingConfiguration = false }
        let previous = writeTask
        var succeeded = false
        let task = Task { @MainActor in
            await previous?.value
            guard writable else { return }
            do {
                let saved = try await operation()
                document.profiles = saved.profiles; document.services = saved.services
                document.credentialBindings = saved.credentialBindings; document.defaults = saved.defaults
                document.revision = saved.revision; expectedRevision = saved.revision
                ModelConfigurationBridge.update(document)
                succeeded = true
            } catch { message = error.localizedDescription }
        }
        writeTask = task; await task.value
        return succeeded
    }
    private func saveConfigurationDocument(_ configuration: ModelWorkspaceDocument) async throws -> ModelWorkspaceDocument {
        var latest = document
        latest.profiles = configuration.profiles; latest.services = configuration.services
        latest.credentialBindings = configuration.credentialBindings; latest.defaults = configuration.defaults
        return try await repository.save(latest, expectedRevision: expectedRevision)
    }
    func saveAPIConfigurations(_ entries: [ModelAPIBatchEntry], defaults: [ModelPurpose: String] = [:]) async -> Bool {
        await configure { [self] in
            for entry in entries {
                let purposes = ModelPurpose.allCases.filter { currentDefaults[$0.rawValue] == entry.profile.id }
                guard purposes.allSatisfy({ entry.profile.enabled && supports(entry.profile, purpose: $0) }) else {
                    throw ModelWorkspaceError.invalid("请先调整关联用途，再停用模型或改变类型。")
                }
            }
            let plan = try ModelAPIConfigurationPlan(entries: entries, document: document, defaults: defaults)
            return try await plan.commit { [self] next in try await saveConfigurationDocument(next) }
        }
    }

    /// Run the local Keychain step where the user configures the model. This
    /// never tests an endpoint or reads a different model's key.
    func authorizeCredential(profileID: String, scope: ModelCredentialScope) async -> Bool {
        await configure { [self] in
            guard let profile = document.profiles.first(where: { $0.id == profileID }) else {
                throw ModelWorkspaceError.credential
            }
            let resolved = try ModelManagedResolver.resolve(profile, document: document, scope: scope)
            guard let _ = try await ModelCredentialVault.read(profile: resolved, retryAfterFailure: true) else {
                throw ModelWorkspaceError.invalid("钥匙串中没有这条密钥。请在此处输入密钥并保存。")
            }
            let id = ModelCredentialBinding.id(profileID: profileID, scope: scope)
            guard document.credentialBindings?[id]?.migrationSource != nil else { return document }
            var next = document
            next.credentialBindings?[id]?.migrationSource = nil
            return try await saveConfigurationDocument(next)
        }
    }
    func cloudProfile(_ config: CanvasCloudConfiguration, service: CanvasCloudServiceIdentity? = nil) throws -> ModelProfile {
        guard config.isAvailable else { throw ModelWorkspaceError.invalid("此云生成类型已停用。") }
        let id = ModelSpecialProfiles.cloud(config.provider).id
        guard let raw = document.profiles.first(where: { $0.id == id && $0.enabled }),
              ModelAPIEndpoint.origin(raw.endpoint) == ModelAPIEndpoint.origin((service ?? config.serviceIdentity).baseURL) else {
            throw ModelWorkspaceError.credential
        }
        var profile = try ModelManagedResolver.resolve(raw, document: document,
            scope: ModelSpecialProfiles.cloudScope(config.provider))
        profile.model = config.effectiveModel
        return profile
    }
    func setGatewayDefault(_ purpose: ModelPurpose, id: String) async {
        _ = await configure { [self] in
            guard let profile = document.profiles.first(where: { $0.id == id && $0.enabled && $0.managedRuntime == .gateway }) else {
                throw ModelWorkspaceError.invalid("请选择已启用的网关配置。")
            }
            _ = try ModelManagedResolver.resolve(profile, document: document, scope: .init(purpose: purpose))
            var next = document; next.defaults[ModelSpecialProfiles.gatewayDefault(purpose)] = id
            return try await saveConfigurationDocument(next)
        }
    }
    func saveProfile(_ profile: ModelProfile, key: String) async -> Bool {
        if !key.isEmpty {
            return await saveAPIConfigurations([.init(profile: profile, scope: .evaluation, key: key)])
        }
        return await configure { [self] in
            try profile.validate()
            let purposes = ModelPurpose.allCases.filter { currentDefaults[$0.rawValue] == profile.id }
            guard purposes.allSatisfy({ profile.enabled && supports(profile, purpose: $0) }) else {
                throw ModelWorkspaceError.invalid("此模型仍关联默认用途，请先调整默认用途再停用或改变类型。")
            }
            _ = try ModelHubResolver.resolve(profile, services: document.services ?? [])
            var value = profile; value.revision = UUID().uuidString
            var next = document
            if let index = next.profiles.firstIndex(where: { $0.id == profile.id }) { next.profiles[index] = value }
            else { next.profiles.append(value) }
            return try await saveConfigurationDocument(next)
        }
    }
    func setDefault(_ purpose: ModelPurpose, id: String) async {
        guard canWrite, id.isEmpty || profiles.contains(where: { $0.id == id && supports($0, purpose: purpose) }) else { return }
        _ = await configure { [self] in
            var next = document
            next.defaults[purpose.rawValue] = id.isEmpty ? nil : id
            return try await saveConfigurationDocument(next)
        }
    }
    func removeProfile(_ id: String) async {
        guard canWrite else { return }
        guard !currentDefaults.values.contains(id),
              !document.runs.contains(where: { run in isRunnable(run) && run.models.contains(where: { $0.id == id }) && run.cells.contains(where: { $0.state.active || $0.state == .unknown }) }) else {
            message = "此模型仍被默认用途或未完成任务引用，请先调整。"; return
        }
        document.profiles.removeAll { $0.id == id }; await persist()
        ModelConfigurationBridge.update(document)
    }
    func key(for profile: ModelProfile) async throws -> String? {
        guard profile.requiresKey, !profile.isCLI else { return nil }
        return try await ModelCredentialVault.read(profile: profile)
    }
    func saveService(_ service: ModelServiceConnection, key: String) async -> Bool {
        await configure { [self] in
            try service.validate()
            let ids = Set(document.profiles.filter { $0.serviceID == service.id }.map(\.id))
            if !service.enabled, currentDefaults.values.contains(where: { ids.contains($0) }) {
                throw ModelWorkspaceError.invalid("该连接关联默认用途，请先切换用途再停用。")
            }
            var value = service
            var created: ModelCredentialReference?
            if !key.isEmpty {
                value.keyAccount = UUID().uuidString
                let metadata = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
                guard !ModelSecretRedaction.contains(metadata, secret: key) else { throw ModelWorkspaceError.credential }
                created = .init(service: ModelServiceConnection.keyService, account: value.keyAccount)
            } else if let old = document.services?.first(where: { $0.id == value.id }),
                      ModelAPIEndpoint.origin(old.baseURL) != ModelAPIEndpoint.origin(value.baseURL) {
                value.keyAccount = UUID().uuidString
            }
            var services = document.services ?? []
            if let index = services.firstIndex(where: { $0.id == value.id }) { services[index] = value }
            else { services.append(value) }
            var next = document; next.services = services
            do {
                if let created { try await ModelCredentialVault.write(key, to: created) }
                return try await saveConfigurationDocument(next)
            } catch {
                if let created { try? await ModelCredentialVault.delete(created) }
                throw error
            }
        }
    }
    func removeService(_ id: String) async {
        guard canWrite else { return }
        guard !document.profiles.contains(where: { $0.serviceID == id }),
              !document.runs.contains(where: { run in isRunnable(run) && run.models.contains(where: { $0.serviceID == id }) && run.cells.contains(where: { $0.state.active || $0.state == .unknown }) }) else {
            message = "此连接仍被模型或未完成任务引用，请先调整。"; return
        }
        document.services?.removeAll { $0.id == id }; await persist(); ModelConfigurationBridge.update(document)
    }
    func discoverService(_ service: ModelServiceConnection) async {
        guard discoveringServiceID == nil else { return }
        discoveringServiceID = service.id; defer { discoveringServiceID = nil }
        do {
            let secret = service.requiresKey ? try await AgentCredentialAccess.readAPIKey(
                from: AgentKeychain(service: ModelServiceConnection.keyService, account: service.keyAccount)) : nil
            discoveredModels[service.id] = try await self.service.discover(service: service, key: secret)
            message = "只读发现成功，返回 \(discoveredModels[service.id]?.count ?? 0) 个模型。"
        } catch { message = "模型发现失败，可继续手动填写上游标识。\(error.localizedDescription)" }
    }

    func fetchModelList(_ lookup: ModelListLookup, profileID: String,
                        scope: ModelCredentialScope?, draftKey: String?) async throws -> [DiscoveredModel] {
        let key: String?
        if !lookup.requiresKey { key = nil }
        else if let scope {
            if let draftKey, !draftKey.isEmpty { key = draftKey }
            else if let binding = lookup.savedBinding(profileID: profileID, scope: scope, document: document) {
                let stored = try await ModelCredentialVault.read(reference: binding.reference, retryAfterFailure: true)
                // Querying never writes or migrates a Keychain item.
                if let stored { key = stored }
                else if let legacy = binding.migrationSource, legacy != binding.reference {
                    key = try await ModelCredentialVault.read(reference: legacy, retryAfterFailure: true)
                } else { key = nil }
            } else { key = nil }
        } else if let reference = lookup.sharedCredential {
            key = try await ModelCredentialVault.read(reference: reference, retryAfterFailure: true)
        } else { key = nil }
        try Task.checkCancellation()
        return try await service.discover(lookup, key: key)
    }

    func bindBank(name: String, groupIDs: [String], kind: ModelKind) async {
        guard canWrite else { return }
        guard !groupIDs.isEmpty else { message = "请选择槽位组。"; return }
        var bank = ModelQuestionBank(); bank.name = name.isEmpty ? "槽位题库" : name; bank.groupIDs = groupIDs
        document.banks.append(bank); await synchronizeBank(bank.id, kind: kind)
    }
    func synchronizeBank(_ id: String, kind: ModelKind? = nil) async {
        guard canWrite else { return }
        guard let index = document.banks.firstIndex(where: { $0.id == id }) else { return }
        let bank = document.banks[index]
        do {
            let snapshots = try await Task.detached { () -> [(String, Int, SlotContent)] in
                let storage = SpecialSlotStorage.shared
                let valid = Set(storage.loadIndex().specialSlots.map(\.id))
                var snapshots: [(String, Int, SlotContent)] = []
                for groupID in bank.groupIDs {
                    guard valid.contains(groupID) else { throw ModelWorkspaceError.invalid("题库绑定的槽位组已不存在。") }
                    for slot in 1...10 {
                        guard let content = storage.getOrUnknown(slot, in: groupID) else { throw ModelWorkspaceError.unreadable }
                        snapshots.append((groupID, slot, content))
                    }
                }
                return snapshots
            }.value
            guard let live = document.banks.firstIndex(where: { $0.id == id }) else { return }
            var questions = document.banks[live].questions
            for (group, slot, content) in snapshots {
                let revision = BatchGenerationSource.revision(of: content)
                if let q = questions.firstIndex(where: { $0.groupID == group && $0.slot == slot }) {
                    let dirty = questions[q].prompt != questions[q].syncedPrompt
                    if questions[q].slotRevision != revision {
                        if dirty { questions[q].conflict = true; continue }
                        if content.isEmpty { questions.remove(at: q); continue }
                        questions[q].prompt = content.plainText ?? ""
                        questions[q].syncedPrompt = questions[q].prompt
                        questions[q].slotRevision = revision
                        questions[q].references = Self.references(content)
                        questions[q].conflict = false
                    }
                } else if !content.isEmpty {
                    var q = ModelQuestion(); q.groupID = group; q.slot = slot
                    q.kind = kind ?? questions.first?.kind ?? .llm
                    q.prompt = content.plainText ?? ""
                    q.title = content.label ?? "槽位 \(slot)"
                    q.syncedPrompt = q.prompt; q.slotRevision = revision; q.references = Self.references(content)
                    q.dimensions = Self.defaultDimensions(q.kind)
                    questions.append(q)
                }
            }
            document.banks[live].questions = questions; touchBank(live); await persist()
        } catch { message = error.localizedDescription }
    }
    nonisolated static func defaultDimensions(_ kind: ModelKind) -> [ModelDimension] {
        switch kind { case .llm: return [.response]; case .image: return [.response, .beauty]
        case .video: return [.response, .beauty, .motion]; case .audio: return [.response, .audio] }
    }
    private nonisolated static func references(_ content: SlotContent) -> [ModelReference] {
        content.attachments.compactMap { attachment in
            (attachment.storageFileURL?.path ?? attachment.storagePath ?? attachment.path)
                .map { ModelReference(path: $0, name: attachment.name) }
        }
    }
    private func touchBank(_ index: Int) {
        document.banks[index].revision = UUID().uuidString; document.banks[index].updatedAt = Date()
    }
    func updateBank(_ bank: ModelQuestionBank) async {
        guard canWrite, let b = document.banks.firstIndex(where: { $0.id == bank.id }),
              bank.weights.values.allSatisfy({ $0.isFinite && $0 >= 0 }),
              bank.weights.values.contains(where: { $0 > 0 }) else { return }
        document.banks[b].name = bank.name
        document.banks[b].weights = bank.weights
        document.banks[b].groupIDs = bank.groupIDs
        document.banks[b].questions.removeAll { $0.groupID.map { !bank.groupIDs.contains($0) } ?? false }
        touchBank(b); await synchronizeBank(bank.id)
    }
    func editQuestion(_ question: ModelQuestion, bankID: String, store: SlotStoreObservable) async -> Bool {
        guard canWrite else { return false }
        guard let b = document.banks.firstIndex(where: { $0.id == bankID }) else { return false }
        var saved = question
        do {
            if let group = question.groupID, let slot = question.slot, let revision = question.slotRevision {
                let content = try store.writeModelQuestion(groupID: group, slot: slot, expectedRevision: revision, text: question.prompt)
                saved.slotRevision = BatchGenerationSource.revision(of: content)
                saved.syncedPrompt = question.prompt; saved.conflict = false
            }
            if let q = document.banks[b].questions.firstIndex(where: { $0.id == question.id }) { document.banks[b].questions[q] = saved }
            else { document.banks[b].questions.append(saved) }
            touchBank(b); await persist(); return writable
        } catch { message = error.localizedDescription; return false }
    }
    func generateQuestions(topic: String, kind: ModelKind, count: Int) async {
        guard !generatingQuestions, let profile = defaultProfile(.questions) else {
            message = "请在配置中心选择默认出题 LLM。"; return
        }
        generatingQuestions = true; defer { generatingQuestions = false }
        do {
            drafts = try await service.generateQuestions(profile: profile, key: key(for: profile),
                topic: topic, kind: kind, count: count, dimensions: Self.defaultDimensions(kind))
        } catch { message = error.localizedDescription }
    }
    func saveDrafts(bankID: String, store: SlotStoreObservable) async {
        guard canWrite else { return }
        guard let b = document.banks.firstIndex(where: { $0.id == bankID }) else { return }
        // Save reviewed drafts one by one; occupied targets are never overwritten.
        while let draft = drafts.first {
            do {
                let groups = document.banks[b].groupIDs
                let target = try await Task.detached { () -> (String, Int, String) in
                    for group in groups {
                        for slot in 1...10 {
                            guard let content = SpecialSlotStorage.shared.getOrUnknown(slot, in: group) else { throw ModelWorkspaceError.unreadable }
                            if content.isEmpty { return (group, slot, BatchGenerationSource.revision(of: content)) }
                        }
                    }
                    throw ModelWorkspaceError.invalid("绑定槽位已满，请添加槽位组后继续保存；剩余草稿已保留。")
                }.value
                var question = draft; question.groupID = target.0; question.slot = target.1; question.slotRevision = target.2
                guard await editQuestion(question, bankID: bankID, store: store) else { return }
                drafts.removeFirst()
            } catch { message = error.localizedDescription; return }
        }
    }
    #if DEBUG
    func start(bankID: String, selectedIDs: Set<String>, questionIDs: Set<String>? = nil) async {
        guard var bank = document.banks.first(where: { $0.id == bankID }) else { return }
        if let questionIDs { bank.questions.removeAll { !questionIDs.contains($0.id) } }
        _ = await enqueue(bank: bank, profiles: profiles.filter { selectedIDs.contains($0.id) }, scheduling: true)
    }

    struct Dataset: Sendable {
        var bank: ModelQuestionBank
        var names: [String: String]
        var skipped: Int = 0
    }

    func prepareForgeDataset(groupIDs: [String], kind: ModelKind, slotCount: Int) async throws -> Dataset {
        guard (1...4).contains(groupIDs.count), Set(groupIDs).count == groupIDs.count else {
            throw ModelWorkspaceError.invalid("请选择 1–4 个槽位组。")
        }
        return try await Task.detached(priority: .userInitiated) {
            let storage = SpecialSlotStorage.shared
            let groups = try storage.batchGenerationGroups(slotCount: slotCount, groupIDs: Set(groupIDs))
            let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.group.id, $0) })
            var bank = ModelQuestionBank()
            bank.groupIDs = groupIDs
            var names: [String: String] = [:]
            var skipped = 0
            for id in groupIDs {
                guard let group = byID[id] else { throw ModelWorkspaceError.invalid("槽位组已移动或删除，请重新选择。") }
                names[id] = group.group.name
                let before = bank.questions.count
                for source in group.sources {
                    guard !source.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        skipped += 1; continue
                    }
                    guard let content = storage.getOrUnknown(source.slot, in: id),
                          BatchGenerationSource.revision(of: content) == source.revision,
                          try storage.batchSourceIsCurrent(source) else { throw GenerationAdapterError.inputChanged }
                    var question = ModelQuestion()
                    question.groupID = id; question.slot = source.slot
                    question.title = source.title
                    question.kind = kind
                    question.prompt = source.prompt
                    question.syncedPrompt = source.prompt
                    question.slotRevision = source.revision
                    question.references = Self.references(content).filter { ref in
                        !CrateGeneration.isGeneratedAssetName(ref.name ?? ref.path)
                    }
                    question.dimensions = Self.defaultDimensions(kind)
                    bank.questions.append(question)
                }
                guard bank.questions.count > before else { throw ModelWorkspaceError.invalid("「\(group.group.name)」没有含文本的样本。") }
            }
            bank.name = groupIDs.compactMap { names[$0] }.joined(separator: " / ")
            return Dataset(bank: bank, names: names, skipped: skipped)
        }.value
    }

    @discardableResult
    func startForge(_ dataset: Dataset, selectedIDs: Set<String>, baselineID: String?) async -> Bool {
        guard dataset.bank.groupIDs.count <= 4 else { message = "一次最多评测 4 个槽位组。"; return false }
        let selected = profiles.filter { selectedIDs.contains($0.id) }
        guard selected.count == selectedIDs.count else { message = "模型配置已变化，请重新选择。"; return false }
        if let baselineID {
            guard selected.count >= 2, selectedIDs.contains(baselineID),
                  Set(selected.map(\.kind)).count == 1,
                  dataset.bank.questions.allSatisfy({ $0.kind == selected.first?.kind }) else {
                message = "GSB 需要两个以上同类型模型及一个基准。"; return false
            }
        }
        return await enqueue(bank: dataset.bank, profiles: selected, scheduling: true,
                             baselineID: baselineID, datasetNames: dataset.names) != nil
    }

    func voteGSB(_ cellID: String, verdict: ModelGSBVerdict) async {
        guard canWrite, let (r, c) = locate(cellID),
              ModelGSB.canVote(run: document.runs[r], cell: document.runs[r].cells[c]) else { return }
        changeCell(cellID) { $0.gsbVerdict = verdict }
        await persist()
    }
    #endif

    private func enqueue(bank: ModelQuestionBank, profiles: [ModelProfile], scheduling: Bool,
                         baselineID: String? = nil, datasetNames: [String: String]? = nil) async -> String? {
        guard canWrite else { return nil }
        do {
            let snapshots = try profiles.map {
                try ModelManagedResolver.resolve($0, document: document, scope: $0.usageScope ?? .evaluation)
            }
            var run = try ModelEvaluationRun(bank: bank, models: snapshots)
            run.gsbBaselineID = baselineID
            run.datasetNames = datasetNames
            let runID = run.id
            run.bank = try await Task.detached {
                var snapshot = bank
                let root = ClipSlotsPaths.dataRoot.appendingPathComponent("models/inputs/" + runID)
                for q in snapshot.questions.indices {
                    for ref in snapshot.questions[q].references.indices {
                        let original = snapshot.questions[q].references[ref]
                        guard original.isCurrent else { throw GenerationAdapterError.inputChanged }
                        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                        let ext = URL(fileURLWithPath: original.name ?? original.path).pathExtension
                        let dest = root.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : "." + ext))
                        try FileManager.default.copyItem(at: URL(fileURLWithPath: original.path), to: dest)
                        guard original.isCurrent else { throw GenerationAdapterError.inputChanged }
                        var copied = ModelReference(path: dest.path, name: original.name)
                        copied.role = original.role; copied.mediaKind = original.mediaKind
                        snapshot.questions[q].references[ref] = copied
                    }
                }
                return snapshot
            }.value
            document.runs.append(run); selectedRunID = run.id; await persist()
            if writable && scheduling { schedule() }
            return writable ? run.id : nil
        } catch { message = error.localizedDescription; return nil }
    }
    private func locate(_ cellID: String) -> (Int, Int)? {
        for r in document.runs.indices {
            if let c = document.runs[r].cells.firstIndex(where: { $0.id == cellID }) { return (r, c) }
        }
        return nil
    }
    private func changeCell(_ id: String, _ change: (inout ModelEvaluationCell) -> Void) {
        guard let (r, c) = locate(id) else { return }; change(&document.runs[r].cells[c])
    }
    private func schedule() {
        guard writable else { return }
        for run in document.runs where !run.cancelled && isRunnable(run) {
            for cell in run.cells where cell.state == .queued && tasks[cell.id] == nil {
                guard tasks.count < 4, let profile = run.models.first(where: { $0.id == cell.modelID }),
                      activeModels[profile.id, default: 0] < profile.concurrency,
                      let question = run.bank.questions.first(where: { $0.id == cell.questionID }) else { continue }
                if let serviceID = profile.serviceID {
                    let active = document.runs.flatMap { activeRun in
                        activeRun.cells.filter { tasks[$0.id] != nil }.compactMap { cell in activeRun.models.first { $0.id == cell.modelID } }
                    }.filter { $0.serviceID == serviceID }
                    let limit = min(profile.serviceConcurrency ?? 2, active.compactMap(\.serviceConcurrency).min() ?? 14)
                    guard active.count < limit else { continue }
                }
                activeModels[profile.id, default: 0] += 1
                changeCell(cell.id) {
                    $0.state = .running
                    if $0.taskID == nil && $0.cliTask == nil {
                        $0.startedAt = Date(); $0.attempt += 1; $0.usageRecordID = UUID().uuidString
                    }
                }
                let snapshot = evaluationCell(cell.id) ?? cell
                tasks[cell.id] = Task { [weak self] in
                    guard let self else { return }
                    await self.execute(cell: snapshot, profile: profile, question: question)
                    tasks[cell.id] = nil; activeModels[profile.id, default: 1] -= 1
                    schedule()
                }
            }
        }
    }
    private func execute(cell: ModelEvaluationCell, profile: ModelProfile, question: ModelQuestion) async {
        await persist()
        guard writable else { return }
        do {
            let output: ModelEvaluationOutput?
            if profile.isCLI { output = try await executeCLI(cell: cell, profile: profile, question: question) }
            else {
                let key = try await key(for: profile)
                if let id = cell.taskID { output = try await poll(cell: cell, profile: profile, key: key, taskID: id) }
                else {
                    output = try await service.submit(question: question, profile: profile, key: key,
                        usageID: cell.usageRecordID ?? cell.id) { [weak self] id in
                        try await self?.confirm(cellID: cell.id, taskID: id)
                    }
                    if output == nil, let (r, c) = locate(cell.id), let id = document.runs[r].cells[c].taskID {
                        let resolved = try await poll(cell: cell, profile: profile, key: key, taskID: id)
                        finish(cell.id, output: resolved); await persist(); return
                    }
                }
            }
            finish(cell.id, output: output)
        } catch {
            changeCell(cell.id) { current in
                if case ModelWorkspaceError.remoteFailed = error {
                    current.state = .failed; current.terminalRemoteFailure = true
                    current.detail = error.localizedDescription; current.completedAt = Date()
                } else if current.taskID != nil || current.cliTask != nil {
                    current.state = .polling; current.detail = "查询暂停，可继续原任务。" + error.localizedDescription
                } else if case ModelWorkspaceError.submissionUnknown = error {
                    current.state = .unknown; current.detail = error.localizedDescription
                } else if case GenerationAdapterError.submissionUnknown = error {
                    current.state = .unknown; current.detail = error.localizedDescription
                } else {
                    current.state = error is CancellationError ? .cancelled : .failed
                    current.detail = error.localizedDescription; current.completedAt = Date()
                }
            }
        }
        await persist()
    }
    private func finish(_ id: String, output: ModelEvaluationOutput?) {
        guard let output else { return }
        changeCell(id) { $0.state = .succeeded; $0.text = output.text; $0.mediaURLs = output.urls
            $0.localMediaPaths = output.paths; $0.detail = ""; $0.completedAt = Date() }
    }
    private func confirm(cellID: String, taskID: String) async throws {
        changeCell(cellID) { $0.taskID = taskID; $0.state = .polling }; await persist()
        guard writable else { throw ModelWorkspaceError.unreadable }
    }
    private func poll(cell: ModelEvaluationCell, profile: ModelProfile, key: String?, taskID: String) async throws -> ModelEvaluationOutput? {
        let deadline = Date().addingTimeInterval(profile.kind == .video ? 1800 : 600)
        while Date() < deadline {
            try Task.checkCancellation()
            if let output = try await service.query(profile: profile, key: key, taskID: taskID,
                usageID: cell.usageRecordID ?? cell.id,
                startedAt: cell.startedAt) { return output }
            try await Task.sleep(for: .seconds(3))
        }
        throw ModelWorkspaceError.invalid("查询超时。")
    }
    func cancel(_ runID: String) async {
        guard let r = document.runs.firstIndex(where: { $0.id == runID }) else { return }
        document.runs[r].cancelled = true
        for c in document.runs[r].cells.indices {
            let cell = document.runs[r].cells[c]
            if cell.state == .queued { document.runs[r].cells[c].state = .cancelled }
            tasks[cell.id]?.cancel()
        }
        message = "已停止新请求和本地查询；已提交任务可能仍在远端运行。"
        await persist()
    }
    func retry(_ cellID: String) async {
        guard let (r, c) = locate(cellID), tasks[cellID] == nil else { return }
        let cell = document.runs[r].cells[c]
        guard [.failed, .cancelled, .polling].contains(cell.state) else {
            message = "成功或提交未知的单元不会重复提交。"; return
        }
        document.runs[r].cancelled = false; document.runs[r].cells[c].state = .queued
        if cell.terminalRemoteFailure {
            document.runs[r].cells[c].taskID = nil; document.runs[r].cells[c].cliTask = nil
            document.runs[r].cells[c].terminalRemoteFailure = false
        }
        await persist(); schedule()
    }
    func score(_ cellID: String, scores: [String: Double]) async {
        guard let (r, c) = locate(cellID), document.runs[r].cells[c].state == .succeeded,
              let question = document.runs[r].bank.questions.first(where: { $0.id == document.runs[r].cells[c].questionID }) else { return }
        let keys = Set(question.applicableDimensions.map(\.rawValue))
        guard Set(scores.keys) == keys, scores.values.allSatisfy({ $0.isFinite && (0...100).contains($0) }) else {
            message = "请为所有适用维度填写 0–100 分。"; return
        }
        changeCell(cellID) { $0.scores = scores; $0.scoredAt = Date(); $0.scoreSource = "人工" }
        await persist()
    }
    private func provider(_ profile: ModelProfile) throws -> any GenerationProvider {
        guard let context = profile.cliContext else { throw GenerationAdapterError.providerMismatch }
        if context.provider == .byteartist { return try ByteArtistRuntime().adapter }
        return try CrateGenerationAdapter(context: context, directory: ClipSlotsPaths.dataRoot.appendingPathComponent("models/cli")) { invocation in
            let chain = LocalToolchain()
            guard let path = chain.resolve(.crate) else { throw GenerationAdapterError.processNotStarted }
            return try await GenerationProcessBudget.shared.withPermit {
                try FileManager.default.createDirectory(at: invocation.directory, withIntermediateDirectories: true)
                return try await ToolProcess.run(path, invocation.arguments, environment: invocation.environment,
                    directory: invocation.directory, timeout: invocation.timeout, outputLimit: 4_194_304, captureStoppedOutput: invocation.submitting)
            }
        }
    }
    func discoverCLI(_ id: GenerationProviderID) async {
        guard !discoveringCLI else { return }
        discoveringCLI = true; defer { discoveringCLI = false }
        do {
            var p = ModelProfile(); p.cliContext = id == .crate ? .crate : .byteartist
            let adapter = try provider(p); try await adapter.preflight()
            cliCapabilities = try await adapter.discover()
            if cliCapabilities.isEmpty { message = "尚无已发现能力，请在环境检测或 BA 能力库加载配置。"; }
        } catch { message = error.localizedDescription }
    }
    func importCapability(_ capability: GenerationCapability) async {
        guard let kind = ModelKind(rawValue: capability.kind == .text ? "llm" : capability.kind.rawValue) else { return }
        var p = ModelProfile(); p.id = capability.context.provider.rawValue + ":" + capability.id + ":" + kind.rawValue
        p.name = capability.title; p.model = capability.id; p.kind = kind; p.requiresKey = false
        p.cliContext = capability.context; p.cliCapabilityID = capability.id
        p.cliInputSchema = capability.inputSchema; p.cliOutputBindings = capability.outputBindings
        let fields = capability.inputSchema["properties"]?.objectValue ?? [:]
        for (key, rule) in fields { if let value = rule["default"] { p.parameters[key] = value } }
        p.cliPromptKey = fields.keys.first(where: { ["prompt", "提示词", "正向提示词"].contains($0) }) ?? "prompt"
        _ = await saveProfile(p, key: "")
    }
    private func executeCLI(cell: ModelEvaluationCell, profile: ModelProfile, question: ModelQuestion) async throws -> ModelEvaluationOutput? {
        let adapter = try provider(profile)
        let handle: GenerationTaskHandle
        if let task = cell.cliTask { handle = task }
        else {
            try await adapter.preflight()
            guard let capability = try await adapter.discover().first(where: {
                $0.id == profile.cliCapabilityID && ($0.kind == .text ? profile.kind == .llm : $0.kind.rawValue == profile.kind.rawValue)
            }),
                  capability.inputSchema == profile.cliInputSchema else { throw GenerationAdapterError.capabilityChanged }
            var values = profile.parameters; values[profile.cliPromptKey] = .string(question.prompt)
            if !question.references.isEmpty {
                guard profile.cliContext?.provider == .crate else {
                    throw ModelWorkspaceError.invalid("BA 参考文件需要在参数中显式绑定上传字段。")
                }
                values[profile.kind == .image ? "images" : "reference_images"] = .array(question.references.map { .string($0.path) })
            }
            let request = try await adapter.prepare(.init(values: values), capability: capability)
            let submission = try await adapter.submit(request)
            handle = submission.task
            changeCell(cell.id) { $0.cliTask = handle; $0.taskID = handle.taskID; $0.state = .polling }
            await persist()
        }
        let deadline = Date().addingTimeInterval(1800)
        while Date() < deadline {
            try Task.checkCancellation()
            let observation = try await adapter.query(handle)
            switch observation.status {
            case .succeeded:
                return .init(text: observation.artifacts.filter { $0.kind == .text }.compactMap { $0.value.stringValue }.joined(separator: "\n"),
                    urls: observation.artifacts.compactMap { $0.remoteURL?.absoluteString })
            case .failed: throw ModelWorkspaceError.remoteFailed
            case .outputMismatch: throw ModelWorkspaceError.invalid(observation.detail ?? "CLI 输出字段未确认。")
            default: break
            }
            try await Task.sleep(for: .seconds(3))
        }
        throw GenerationAdapterError.timeout
    }
}
