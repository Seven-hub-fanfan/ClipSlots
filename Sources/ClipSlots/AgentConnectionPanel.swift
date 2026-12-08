import SwiftUI
import ClipSlotsKit

/// The brand picker is a second entry into the model center's configuration
/// transaction. It owns only transient form input, never a separate credential.
@MainActor
final class AgentConnectionController: ObservableObject {
    @Published var provider: AgentAPIProvider?
    @Published var modelName = ""
    @Published var baseURL = ""
    @Published var modelID = ""
    @Published var keyDraft = ""
    @Published var busy = false
    @Published var error: String?
    @Published private(set) var selectedProfileID: String?
    let scope: AgentBackendScope
    let purpose: ModelPurpose
    let defaults: UserDefaults
    let models: ModelWorkspaceStore
    private let verify: (ModelProfile, String) async throws -> Void
    private let saveKey: ((ModelProfile, String) async throws -> Void)?
    private var task: Task<Void, Never>?
    private var savedProfile: ModelProfile?
    private var savedEndpoint = ""

    init(scope: AgentBackendScope, purpose: ModelPurpose = .agent,
         defaults: UserDefaults = .standard, models: ModelWorkspaceStore? = nil,
         verify: @escaping (ModelProfile, String) async throws -> Void = {
             try await AgentProviderTransport(profile: $0).verify(apiKey: $1)
         }, saveKey: ((ModelProfile, String) async throws -> Void)? = nil) {
        self.scope = scope; self.purpose = purpose; self.defaults = defaults
        self.models = models ?? .shared; self.verify = verify; self.saveKey = saveKey
    }
    static func brand(_ profile: ModelProfile) -> AgentAPIProvider {
        if let brand = AgentAPIProvider.allCases.first(where: {
            $0 != .custom && ModelAPIEndpoint.origin(profile.endpoint) == ModelAPIEndpoint.origin($0.baseURL)
        }) { return brand }
        if profile.contract == .anthropicMessages { return .claude }
        if profile.contract == .geminiContent { return .gemini }
        if profile.contract == .responses { return .gpt }
        return AgentAPIProvider.allCases.first {
            profile.id == "agent-api-" + $0.rawValue || profile.id.hasPrefix("agent-api-" + $0.rawValue + "-")
        } ?? .custom
    }
    var availableProfiles: [ModelProfile] {
        guard let provider else { return [] }
        return models.document.profiles.filter {
            models.supports($0, purpose: purpose) && $0.enabled &&
            resolved($0).map(Self.brand) == provider
        }
    }
    private func resolved(_ profile: ModelProfile) -> ModelProfile? {
        try? ModelHubResolver.resolve(profile, services: models.document.services ?? [])
    }
    private var preferredProfile: ModelProfile? {
        let profiles = availableProfiles
        let scope = ModelCredentialScope(purpose: purpose)
        return profiles.first { $0.id == models.document.defaults[purpose.rawValue] }
            ?? profiles.first { models.document.credentialBindings?[ModelCredentialBinding.id(profileID: $0.id, scope: scope)] != nil }
            ?? profiles.first
    }
    func select(_ provider: AgentAPIProvider) {
        guard !busy else { return }
        self.provider = provider
        apply(preferredProfile)
    }
    func selectSaved(_ id: String) {
        guard !busy, let profile = availableProfiles.first(where: { $0.id == id }) else { return }
        apply(profile)
    }
    private func apply(_ profile: ModelProfile?) {
        savedProfile = profile; selectedProfileID = profile?.id
        savedEndpoint = profile.flatMap(resolved)?.endpoint ?? ""
        modelName = profile?.name ?? provider?.name ?? ""
        baseURL = profile == nil ? provider?.baseURL ?? "" : savedEndpoint
        modelID = profile?.model ?? provider?.defaultModel ?? ""
        keyDraft = ""; error = nil
    }
    /// Center changes may refresh an untouched form, but never overwrite input.
    func synchronize() {
        guard provider != nil, !busy, keyDraft.isEmpty,
              modelName == (savedProfile?.name ?? provider?.name ?? ""),
              modelID == (savedProfile?.model ?? provider?.defaultModel ?? ""),
              baseURL == (savedProfile == nil ? provider?.baseURL ?? "" : savedEndpoint) else { return }
        if let id = selectedProfileID {
            apply(availableProfiles.first { $0.id == id } ?? preferredProfile)
        } else { apply(preferredProfile) }
    }
    func back() {
        guard !busy else { return }
        provider = nil; savedProfile = nil; selectedProfileID = nil; keyDraft = ""; error = nil
    }
    func connect(onConnected: @escaping () -> Void) {
        guard let provider, !busy else { return }
        busy = true; error = nil
        task = Task { @MainActor in
            defer { busy = false; task = nil; keyDraft = "" }
            var key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                try Task.checkCancellation()
                let profile = try draftProfile(provider)
                let consumer = ModelCredentialScope(purpose: purpose)
                let wire = try ModelHubResolver.resolve(profile, services: models.document.services ?? [])
                if key.isEmpty, wire.requiresKey {
                    let managed = try ModelManagedResolver.resolve(profile, document: models.document, scope: consumer)
                    key = try await ModelCredentialVault.read(profile: managed) ?? ""
                }
                guard !wire.requiresKey || ModelAPIBatchParser.validKey(key) else { throw ModelWorkspaceError.credential }
                // Validate secret-free metadata before verification can place a
                // model ID in a URL or send any user-authored request fields.
                _ = try ModelAPIConfigurationPlan(entries: [
                    .init(profile: profile, scope: consumer, key: key)
                ], document: models.document, defaults: [purpose: profile.id])
                try Task.checkCancellation()
                try await verify(wire, key)
                try Task.checkCancellation()
                if let saveKey {
                    try await saveKey(profile, key)
                } else {
                    guard models.canWrite else { throw ModelWorkspaceError.invalid("模型配置正在保存或尚未加载，请稍后重试。") }
                    // Verification yields the main actor. Reject stale metadata
                    // instead of overwriting a concurrent edit in the center.
                    if let savedProfile,
                       models.document.profiles.first(where: { $0.id == savedProfile.id }) != savedProfile {
                        throw ModelWorkspaceError.invalid("模型配置已更新，请返回卡片重新选择。")
                    }
                    guard await models.saveAPIConfigurations(
                        [.init(profile: profile, scope: consumer, key: keyDraft.trimmingCharacters(in: .whitespacesAndNewlines))],
                        defaults: [purpose: profile.id]) else {
                        throw ModelWorkspaceError.invalid(models.message ?? "配置保存失败，请重试。")
                    }
                    AgentBackendCoordinator.setKind(.deepseek, purpose: purpose, defaults: defaults)
                }
                onConnected()
            } catch is CancellationError {} catch {
                self.error = [key, keyDraft].reduce(error.localizedDescription) {
                    ModelSecretRedaction.replacing($0, secret: $1)
                }
            }
        }
    }
    private func draftProfile(_ provider: AgentAPIProvider) throws -> ModelProfile {
        var profile: ModelProfile
        if let savedProfile {
            profile = savedProfile
            if baseURL.trimmingCharacters(in: .whitespacesAndNewlines) != savedEndpoint {
                // Editing an inherited address detaches this model only. The
                // shared service and every other model keep their settings.
                let wire = try ModelHubResolver.resolve(profile, services: models.document.services ?? [])
                profile = wire; profile.serviceID = nil
                profile.endpoint = profile.contract == provider.contract
                    ? try provider.profile(baseURL: baseURL, model: modelID).endpoint
                    : baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else {
            profile = try provider.profile(baseURL: baseURL, model: modelID)
            profile.id += "-" + UUID().uuidString
            profile.credentialService = nil; profile.credentialAccount = nil
        }
        profile.name = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.model = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        try profile.validate()
        return profile
    }
    func cancel() { task?.cancel(); keyDraft = "" }
}

struct AgentConnectionPanel: View {
    @ObservedObject var connection: AgentConnectionController
    var onConnected: () -> Void
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let provider = connection.provider {
                Button { connection.back() } label: { Label(localized: "选择其他 API", systemImage: "chevron.left") }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundColor(TapSkin.secondaryInk)
                    .disabled(connection.busy).accessibilityIdentifier("agent-api-back")
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 8) {
                        AppLocalizedText("连接 %@", provider.name).font(.system(size: 24, weight: .medium))
                        AppLocalizedText("配置将同步到模型中心 · %@", AppInterfaceStrings.text(connection.purpose.title))
                            .font(.system(size: 11)).foregroundColor(TapSkin.secondaryInk)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if provider != .custom {
                        AgentLineArtwork(mode: provider.rawValue, light: scheme == .light)
                            .frame(width: 138, height: 145).clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }.frame(minHeight: provider == .custom ? 72 : 145)
                if connection.availableProfiles.count > 1 {
                    Picker("已配置模型", selection: Binding(
                        get: { connection.selectedProfileID ?? "" }, set: { connection.selectSaved($0) })) {
                        ForEach(connection.availableProfiles) { Text($0.name).tag($0.id) }
                    }.font(.system(size: 11)).disabled(connection.busy)
                }
                field("模型名称") {
                    TextField(provider.name, text: $connection.modelName)
                        .accessibilityIdentifier("agent-api-name")
                }
                field("API 地址") {
                    TextField(provider.baseURL.isEmpty ? "https://…" : provider.baseURL, text: $connection.baseURL)
                        .accessibilityIdentifier("agent-api-url")
                }
                field("\(connection.purpose.title) API Key") {
                    SecureField("输入新密钥；已配置此用途时可留空", text: $connection.keyDraft)
                        .accessibilityIdentifier("agent-api-key")
                }
                field("模型") {
                    TextField(localized: "填写模型 ID", text: $connection.modelID)
                        .accessibilityIdentifier("agent-api-model")
                }
                if let error = connection.error {
                    Text(error).font(.system(size: 11)).foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("agent-api-error")
                }
                Button { connection.connect(onConnected: onConnected) } label: {
                    HStack(spacing: 8) {
                        if connection.busy { ProgressView().controlSize(.small) }
                        AppLocalizedText(connection.busy ? "正在验证连接…" : "连接并开始对话")
                        if !connection.busy { Image(systemName: "arrow.right") }
                    }.font(.system(size: 13, weight: .medium))
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .background(TapSkin.ink).foregroundColor(TapSkin.tone(0xfafafa, 0x111111))
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                }.buttonStyle(.plain).disabled(connection.busy || !connection.models.canWrite)
                    .accessibilityIdentifier("agent-api-connect")
                AppLocalizedText("密钥保存在本机钥匙串，不会回填。连接时会发送简短测试消息。")
                    .font(.system(size: 10)).foregroundColor(TapSkin.secondaryInk)
            } else {
                AppLocalizedText("选择你的 AI").font(.system(size: 26, weight: .medium))
                AppLocalizedText("接入 API，让 Agent 帮你完成创作。")
                    .font(.system(size: 12)).foregroundColor(TapSkin.secondaryInk)
                AgentLineArtwork(mode: "picker", light: scheme == .light) { connection.select($0) }
                    .frame(height: 540)
                    .accessibilityIdentifier("agent-api-brands")
                Button { connection.select(.custom) } label: {
                    HStack {
                        Image(systemName: "slider.horizontal.3")
                        VStack(alignment: .leading, spacing: 3) {
                            AppLocalizedText("自定义 API").font(.system(size: 12))
                            AppLocalizedText("接入 OpenAI 兼容服务").font(.system(size: 10)).foregroundColor(TapSkin.secondaryInk)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.right")
                    }.padding(12).background(TapSkin.tone(0xf9f9f8, 0x191919))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(AppTheme.subtleBorder, lineWidth: 1))
                }.buttonStyle(.plain).accessibilityIdentifier("agent-api-custom")
            }
            Button { connection.cancel(); ModelConfigurationBridge.openCenter() } label: {
                HStack { AppLocalizedText("模型配置中心"); Spacer(); Image(systemName: "arrow.up.right") }
                    .font(.system(size: 11)).foregroundColor(TapSkin.secondaryInk)
                    .padding(.vertical, 8).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(connection.busy)
                .accessibilityIdentifier("agent-open-model-center")
        }.padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 14)
            .frame(maxWidth: 600, alignment: .leading).frame(maxWidth: .infinity)
            .task { await connection.models.load(); connection.synchronize() }
            .onReceive(connection.models.$document) { _ in connection.synchronize() }
            .onDisappear { connection.cancel() }
    }
    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.system(size: 12)).foregroundColor(TapSkin.secondaryInk)
            content().textFieldStyle(.plain).font(.system(size: 12))
                .padding(.horizontal, 12).frame(height: 43)
                .background(TapSkin.tone(0xffffff, 0x191919))
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(AppTheme.subtleBorder, lineWidth: 1))
                .disabled(connection.busy)
        }
    }
}

struct AgentConnectionPanelHost: View {
    @StateObject private var connection: AgentConnectionController
    var onConnected: () -> Void
    var editSaved = false
    init(scope: AgentBackendScope, purpose: ModelPurpose = .agent,
         controller: AgentConnectionController? = nil,
         editSaved: Bool = false, onConnected: @escaping () -> Void) {
        _connection = StateObject(wrappedValue: controller ?? AgentConnectionController(scope: scope, purpose: purpose))
        self.editSaved = editSaved; self.onConnected = onConnected
    }
    var body: some View {
        AgentConnectionPanel(connection: connection, onConnected: onConnected)
            .task {
                await connection.models.load()
                if editSaved, connection.provider == nil,
                   let profile = connection.models.defaultProfile(connection.purpose) {
                    connection.select(AgentConnectionController.brand(profile))
                }
            }
    }
}
