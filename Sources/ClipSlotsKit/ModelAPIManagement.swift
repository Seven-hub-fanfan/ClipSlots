import Foundation

/// A credential belongs to a consumer and a model, never just to a vendor.
public enum ModelCredentialScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case agent, canvasAgent, canvasText, canvasImage, canvasAudio, canvasVideo, evaluation, canvas3D, canvasWorld
    public var id: String { rawValue }
    public var isAvailable: Bool { self != .canvas3D && self != .canvasWorld }
    public static var available: [Self] { allCases.filter(\.isAvailable) }
    public var title: String {
        switch self {
        case .agent: return "Agent"
        case .canvasAgent: return ModelPurpose.canvasAgent.title
        case .canvasText: return "画布文本"
        case .canvasImage: return "画布图像"
        case .canvasAudio: return "画布音频"
        case .canvasVideo: return "画布视频"
        case .evaluation: return "模型测评与出题"
        case .canvas3D: return "画布 3D"
        case .canvasWorld: return "画布世界"
        }
    }
    public var kind: ModelKind {
        switch self {
        case .canvasImage: return .image
        case .canvasAudio: return .audio
        case .canvasVideo: return .video
        default: return .llm
        }
    }
    public init(purpose: ModelPurpose) {
        switch purpose {
        case .agent: self = .agent
        case .canvasAgent: self = .canvasAgent
        case .questions: self = .evaluation
        case .canvasText: self = .canvasText
        case .canvasImage: self = .canvasImage
        case .canvasVideo: self = .canvasVideo
        case .canvasSpeech, .canvasMusic, .canvasSound, .canvasAudio: self = .canvasAudio
        }
    }
}

/// Metadata only. The secret value is never Codable, printable, or exportable.
public struct ModelCredentialReference: Codable, Equatable, Sendable {
    public static let managedService = "com.clipslots.model-center"
    public var service: String
    public var account: String
    public init(service: String = Self.managedService, account: String = UUID().uuidString) {
        self.service = service; self.account = account
    }
    public init(profile: ModelProfile) {
        self.init(service: profile.keyService, account: profile.keyAccount)
    }
}

public struct ModelCredentialBinding: Codable, Equatable, Sendable {
    public var profileID: String
    public var scope: ModelCredentialScope
    public var origin: String
    public var reference: ModelCredentialReference
    /// Only used for a one-time copy into the independent keychain item.
    /// A denied read fails the request; it never silently changes credentials.
    public var migrationSource: ModelCredentialReference?
    public init(profile: ModelProfile, scope: ModelCredentialScope,
                reference: ModelCredentialReference = .init(),
                migrationSource: ModelCredentialReference? = nil) throws {
        guard let origin = ModelAPIEndpoint.origin(profile.endpoint) else {
            throw ModelWorkspaceError.invalid("接口地址无效。")
        }
        self.profileID = profile.id; self.scope = scope; self.origin = origin
        self.reference = reference; self.migrationSource = migrationSource
    }
    public var id: String { Self.id(profileID: profileID, scope: scope) }
    public static func id(profileID: String, scope: ModelCredentialScope) -> String {
        scope.rawValue + ":" + profileID
    }
}

public enum ModelAPIEndpoint {
    public static func origin(_ text: String) -> String? {
        guard let url = URLComponents(string: text.replacingOccurrences(of: "{model}", with: "model")),
              let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
              ["https", "http"].contains(scheme), url.user == nil, url.password == nil else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }
    public static func isLocalHTTP(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "http" &&
            ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host?.lowercased() ?? "")
    }
}

public enum ModelSpecialProfiles {
    public static func cloud(_ provider: CanvasCloudConfiguration.Provider) -> ModelProfile {
        let mode: CanvasCloudConfiguration.Mode = provider == .tripo ? .text3D : provider == .worldLabs ? .world : .music
        var config = CanvasCloudConfiguration(); config.provider = provider; config.mode = mode
        var profile = ModelProfile()
        profile.id = "cloud-" + provider.rawValue; profile.name = provider.title
        profile.model = config.effectiveModel; profile.endpoint = config.serviceIdentity.baseURL
        profile.kind = [.elevenLabs, .miniMax].contains(provider) ? .audio : .llm
        profile.contract = profile.kind == .audio ? .audioSpeech : .chatCompletions
        profile.managedRuntime = .cloud
        return profile
    }
    public static func cloudScope(_ provider: CanvasCloudConfiguration.Provider) -> ModelCredentialScope {
        provider == .tripo ? .canvas3D : provider == .worldLabs ? .canvasWorld : .canvasAudio
    }
    public static func gatewayDefault(_ purpose: ModelPurpose) -> String { "gateway." + purpose.rawValue }
    public static func legacyGateway(defaults: UserDefaults = .standard) -> ModelProfile? {
        guard let url = AgentGatewayPreferences.endpoint(defaults: defaults) else { return nil }
        var p = ModelProfile(); p.id = "legacy-gateway"; p.name = "Agent Gateway"
        p.endpoint = url.absoluteString
        p.model = defaults.string(forKey: AgentGatewayPreferences.modelKey) ?? AgentGatewayPreferences.defaultModel
        p.credentialService = AgentGatewayPreferences.keychainService
        p.credentialAccount = AgentGatewayPreferences.credentialAccount(url: url)
        p.managedRuntime = .gateway
        return p
    }
}

public enum ModelManagedResolver {
    public static func resolve(_ profile: ModelProfile, document: ModelWorkspaceDocument,
                               scope: ModelCredentialScope) throws -> ModelProfile {
        guard scope.isAvailable else { throw ModelWorkspaceError.invalid("此画布用途已停用。") }
        var result = try ModelHubResolver.resolve(profile, services: document.services ?? [])
        result.usageScope = scope
        guard !result.isCLI, result.requiresKey else { return result }
        let id = ModelCredentialBinding.id(profileID: result.id, scope: scope)
        guard let binding = document.credentialBindings?[id],
              binding.profileID == result.id, binding.scope == scope,
              binding.origin == ModelAPIEndpoint.origin(result.endpoint) else {
            throw ModelWorkspaceError.invalid("请在模型配置中心为\(scope.title)设置独立密钥。")
        }
        result.credentialService = binding.reference.service
        result.credentialAccount = binding.reference.account
        result.credentialMigrationSource = binding.migrationSource
        return result
    }

    /// Migration creates references only. Secrets are copied inside the vault on
    /// their first authorized use, without opening Keychain dialogs while painting UI.
    public static func prepareLegacyBindings(in document: inout ModelWorkspaceDocument) {
        guard document.credentialBindings == nil else { return }
        var bindings: [String: ModelCredentialBinding] = [:]
        for raw in document.profiles where !raw.isCLI && raw.requiresKey {
            guard let profile = try? ModelHubResolver.resolve(raw, services: document.services ?? []) else { continue }
            let scopes = ModelCredentialScope.available.filter {
                $0 == .evaluation || $0.kind == profile.kind
            }
            for scope in scopes {
                guard let binding = try? ModelCredentialBinding(profile: profile, scope: scope,
                    migrationSource: .init(profile: profile)) else { continue }
                bindings[binding.id] = binding
            }
        }
        document.credentialBindings = bindings
    }
}

/// Deliberately not Codable/CustomStringConvertible: transient input only.
public struct ModelAPIBatchEntry: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var profile: ModelProfile
    public var scope: ModelCredentialScope
    public var key: String
    public init(profile: ModelProfile, scope: ModelCredentialScope, key: String) {
        self.profile = profile; self.scope = scope; self.key = key
    }
    public var description: String { "ModelAPIBatchEntry([private])" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["state": "[private]"]) }
}

/// Validate the whole batch before the first write. Secrets get fresh identities
/// so old in-flight requests keep their snapshot and failed saves can roll back.
public struct ModelAPIConfigurationPlan {
    public let document: ModelWorkspaceDocument
    private let writes: [(ModelCredentialReference, String)]
    public init(entries: [ModelAPIBatchEntry], document: ModelWorkspaceDocument,
                defaults: [ModelPurpose: String] = [:]) throws {
        guard (1...50).contains(entries.count) else {
            throw ModelWorkspaceError.invalid("一次可保存 1–50 条 API 配置。")
        }
        var next = document
        var writes: [(ModelCredentialReference, String)] = []
        var ids = Set<String>()
        var drafts: [String: ModelProfile] = [:]
        let secrets = entries.map(\.key).filter { !$0.isEmpty }
        for entry in entries {
            let metadata = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(entry.profile))
            guard !secrets.contains(where: { ModelSecretRedaction.contains(metadata, secret: $0) }) else {
                throw ModelWorkspaceError.credential
            }
            if let prior = drafts[entry.profile.id], prior != entry.profile {
                throw ModelWorkspaceError.invalid("同一模型在多行中的配置不一致，请统一名称、地址与参数后保存。")
            }
            drafts[entry.profile.id] = entry.profile
        }
        for entry in entries {
            try entry.profile.validate()
            guard entry.scope.isAvailable, !entry.profile.isCLI,
                  entry.scope == .evaluation || entry.scope.kind == entry.profile.kind else {
                throw ModelWorkspaceError.invalid("API 类型与用途不匹配。")
            }
            var profile = entry.profile
            let resolved = try ModelHubResolver.resolve(profile, services: next.services ?? [])
            let bindingID = ModelCredentialBinding.id(profileID: profile.id, scope: entry.scope)
            guard ids.insert(bindingID).inserted else {
                throw ModelWorkspaceError.invalid("同一模型的同一用途在批量配置中重复。")
            }
            if !entry.key.isEmpty {
                let metadata = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(profile))
                guard ModelAPIBatchParser.validKey(entry.key),
                      !ModelSecretRedaction.contains(metadata, secret: entry.key) else {
                    throw ModelWorkspaceError.credential
                }
                let binding = try ModelCredentialBinding(profile: resolved, scope: entry.scope)
                if next.credentialBindings == nil { next.credentialBindings = [:] }
                next.credentialBindings?[bindingID] = binding
                writes.append((binding.reference, entry.key))
            } else if resolved.requiresKey {
                guard let old = next.credentialBindings?[bindingID],
                      old.origin == ModelAPIEndpoint.origin(resolved.endpoint) else {
                    throw ModelWorkspaceError.invalid("新接口或新用途需要填写密钥。")
                }
            }
            profile.revision = UUID().uuidString
            if let index = next.profiles.firstIndex(where: { $0.id == profile.id }) {
                next.profiles[index] = profile
            } else { next.profiles.append(profile) }
        }
        for (purpose, id) in defaults {
            if id.isEmpty { next.defaults[purpose.rawValue] = nil; continue }
            guard let profile = next.profiles.first(where: { $0.id == id && $0.enabled && $0.kind == purpose.kind }) else {
                throw ModelWorkspaceError.invalid("默认用途必须关联已启用的同类型模型。")
            }
            _ = try ModelManagedResolver.resolve(profile, document: next, scope: .init(purpose: purpose))
            next.defaults[purpose.rawValue] = id
        }
        self.document = next; self.writes = writes
    }
    public func commit(
        writeSecret: (ModelCredentialReference, String) async throws -> Void = { try await ModelCredentialVault.write($1, to: $0) },
        deleteSecret: (ModelCredentialReference) async throws -> Void = { try await ModelCredentialVault.delete($0) },
        saveDocument: (ModelWorkspaceDocument) async throws -> ModelWorkspaceDocument
    ) async throws -> ModelWorkspaceDocument {
        var created: [ModelCredentialReference] = []
        do {
            for (reference, value) in writes {
                try Task.checkCancellation()
                // Include the current identity before writing: an interrupted
                // system operation might have completed even if it throws.
                created.append(reference)
                try await writeSecret(reference, value)
            }
            try Task.checkCancellation()
            return try await saveDocument(document)
        } catch {
            for reference in created { try? await deleteSecret(reference) }
            throw error
        }
    }
}

public enum ModelAPIBatchParser {
    /// JSON array or TSV: scope, name, model, endpoint, key, kind, contract.
    /// Only fixed errors are returned; parsing failures never echo source bytes.
    public static func parse(_ text: String) throws -> [ModelAPIBatchEntry] {
        guard text.utf8.count <= 262_144 else { throw invalid }
        let rows: [[String: String]]
        if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[") {
            guard let data = text.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([[String: String]].self, from: data) else { throw invalid }
            rows = decoded
        } else {
            let columns = ["scope", "name", "model", "endpoint", "key", "kind", "contract"]
            rows = try text.split(whereSeparator: \.isNewline).enumerated().compactMap { index, row in
                let parts = row.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                if index == 0, parts.first == "scope" { return nil }
                guard parts.count >= 5, parts.count <= 7 else { throw invalid }
                return Dictionary(uniqueKeysWithValues: zip(columns, parts))
            }
        }
        guard (1...50).contains(rows.count) else { throw invalid }
        return try rows.map { fields in
            guard let scope = fields["scope"].flatMap(ModelCredentialScope.init(rawValue:)),
                  scope.isAvailable,
                  let key = fields["key"], validKey(key) else { throw invalid }
            var profile = ModelProfile()
            profile.name = fields["name"] ?? ""
            profile.model = fields["model"] ?? ""
            profile.endpoint = fields["endpoint"] ?? ""
            profile.kind = fields["kind"].flatMap(ModelKind.init(rawValue:)) ?? scope.kind
            if let raw = fields["contract"] {
                guard let contract = ModelAPIContract(rawValue: raw) else { throw invalid }
                profile.contract = contract
            } else {
                profile.contract = profile.kind == .image ? .imageGenerations
                    : profile.kind == .audio ? .audioSpeech : .chatCompletions
            }
            if profile.contract == .anthropicMessages { profile.authHeader = "x-api-key"; profile.authPrefix = "" }
            if profile.contract == .geminiContent { profile.authHeader = "x-goog-api-key"; profile.authPrefix = "" }
            guard scope == .evaluation || profile.kind == scope.kind else { throw invalid }
            do { try profile.validate() } catch { throw invalid }
            // A common accidental column shift must not persist a key as a name/URL.
            guard ![profile.name, profile.model, profile.endpoint].contains(where: { $0.contains(key) }) else { throw invalid }
            return .init(profile: profile, scope: scope, key: key)
        }
    }
    public static func validKey(_ key: String) -> Bool {
        !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && key.utf8.count <= 8192 &&
            !key.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
    private static var invalid: ModelWorkspaceError {
        .invalid("批量格式无效。每行需包含用途、名称、模型、HTTPS 地址及密钥，最多 50 行；请检查类型和接口契约。")
    }
}
