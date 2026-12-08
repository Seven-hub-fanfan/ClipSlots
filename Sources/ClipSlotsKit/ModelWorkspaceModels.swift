import Foundation

public enum ModelManagedRuntime: String, Codable, Sendable { case gateway, cloud }

public enum ModelKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case llm, image, video, audio
    public var id: String { rawValue }
    public var title: String {
        switch self { case .llm: return "LLM"; case .image: return "图像"; case .video: return "视频"; case .audio: return "音频" }
    }
}

public enum ModelDimension: String, Codable, CaseIterable, Identifiable, Sendable {
    case response, beauty, reference, consistency, motion, audio
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .response: return "响应效果"; case .beauty: return "画面美感"
        case .reference: return "参考效果"; case .consistency: return "保持效果"
        case .motion: return "运动效果"; case .audio: return "音频效果"
        }
    }
}

public enum ModelPurpose: String, Codable, CaseIterable, Identifiable, Sendable {
    case agent, canvasAgent, questions, canvasText, canvasImage, canvasVideo, canvasSpeech, canvasMusic, canvasSound, canvasAudio
    public var id: String { rawValue }
    public var title: String {
        switch self { case .agent: return "Agent"; case .canvasAgent: return "侧边 Agent"; case .questions: return "出题 LLM"
        case .canvasText: return "画布文本润色"
        case .canvasImage: return "画布图像"; case .canvasVideo: return "画布视频"
        case .canvasSpeech: return "画布语音"; case .canvasMusic: return "画布音乐"
        case .canvasSound: return "画布音效"; case .canvasAudio: return "旧版音频回退" }
    }
    public var kind: ModelKind {
        switch self { case .agent, .canvasAgent, .questions, .canvasText: return .llm; case .canvasImage: return .image
        case .canvasVideo: return .video; case .canvasAudio, .canvasSpeech, .canvasMusic, .canvasSound: return .audio }
    }
}

/// Paths are explicit dotted keys (array indices are numeric); no heuristic output walk.
public struct ModelAsyncContract: Codable, Equatable, Sendable {
    public var queryURL = ""
    public var taskIDPath = "id"
    public var statusPath = "status"
    public var outputPath = "output.url"
    public var successValues = ["succeeded", "completed"]
    public var failureValues = ["failed", "cancelled"]
    public init() {}
}

public enum ModelAPIContract: String, Codable, CaseIterable, Identifiable, Sendable {
    case chatCompletions, responses, anthropicMessages, geminiContent, imageGenerations, syncMedia, audioSpeech, asyncMedia
    public var id: String { rawValue }
    public var title: String {
        switch self { case .chatCompletions: return "Chat Completions"; case .imageGenerations: return "Images Generations"
        case .responses: return "OpenAI Responses"; case .anthropicMessages: return "Anthropic Messages"
        case .geminiContent: return "Gemini generateContent"; case .syncMedia: return "同步媒体 JSON"
        case .audioSpeech: return "语音二进制"; case .asyncMedia: return "异步媒体任务" }
    }
    public var isText: Bool { [.chatCompletions, .responses, .anthropicMessages, .geminiContent].contains(self) }
}

public struct ModelProfile: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID().uuidString
    public var revision = UUID().uuidString
    public var name = ""
    /// Complete request URL, not an implicitly expanded base URL.
    public var endpoint = ""
    public var model = ""
    public var kind: ModelKind = .llm
    public var contract: ModelAPIContract = .chatCompletions
    public var authHeader = "Authorization"
    public var authPrefix = "Bearer "
    public var requiresKey = true
    public var legacyKeyAccount: String?
    public var supportsImages = false
    /// Agent connections preserve an explicit negative separately from older
    /// model-hub profiles whose default false did not come from API discovery.
    public var imageInputCapability: Bool?
    public var supportsAudio = false
    public var enabled = true
    public var timeout: Double = 120
    public var concurrency = 2
    public var parameters: [String: JSONValue] = [:]
    public var asynchronous = ModelAsyncContract()
    /// Explicit JSON field for base64 reference inputs in custom async contracts.
    public var referenceInputField: String?
    public var serviceID: String?
    public var catalogID: String?
    public var catalogVariantKey: String?
    public var credentialAccount: String?
    public var credentialService: String?
    public var credentialMigrationSource: ModelCredentialReference?
    public var usageScope: ModelCredentialScope?
    public var pricing: ModelPricing?
    public var managedRuntime: ModelManagedRuntime?
    public var mapping: ModelInputMapping?
    public var outputPath: String?
    public var outputExtension: String?
    public var headers: [String: String]?
    public var serviceConcurrency: Int?
    /// CLI profiles keep a frozen context and capability identity.
    public var cliContext: GenerationProviderContext?
    public var cliCapabilityID: String?
    public var cliInputSchema: JSONValue?
    public var cliOutputBindings: [GenerationOutputBinding] = []
    public var cliPromptKey = "prompt"
    public init() {}
    public var keyAccount: String { credentialAccount ?? legacyKeyAccount ?? id }
    public var isCLI: Bool { cliContext != nil }
    public var keyService: String { credentialService ?? (legacyKeyAccount == nil ? "com.clipslots.models" : AgentKeychain.service) }
    public func validate() throws {
        guard pricing?.isValid != false else {
            throw ModelWorkspaceError.invalid("价格需为非负有限数值，并选择受支持的币种。")
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...14).contains(concurrency), (5...1800).contains(timeout) else {
            throw ModelWorkspaceError.invalid("请填写名称、模型标识，并检查超时和并发。")
        }
        func containsCredential(_ value: JSONValue) -> Bool {
            if let object = value.objectValue {
                return object.contains { key, value in
                    ["api_key", "apikey", "authorization", "access_token", "token", "secret", "password"].contains(key.lowercased())
                        || containsCredential(value)
                }
            }
            return value.arrayValue?.contains(where: containsCredential) ?? false
        }
        guard !containsCredential(.object(parameters)) else {
            throw ModelWorkspaceError.invalid("认证信息只能保存到钥匙串，不能写入默认参数。")
        }
        if isCLI {
            guard cliCapabilityID != nil, cliInputSchema != nil else { throw ModelWorkspaceError.invalid("请先发现 CLI 能力。") }
            return
        }
        if serviceID == nil || endpoint.hasPrefix("http") { try Self.validateURL(endpoint.replacingOccurrences(of: "{model}", with: "model")) }
        else { guard !endpoint.isEmpty, !endpoint.contains(".."), !endpoint.contains("#") else {
            throw ModelWorkspaceError.invalid("共享连接的请求路径无效。")
        } }
        guard !authHeader.isEmpty, !authHeader.contains("\r"), !authHeader.contains("\n"),
              !authPrefix.contains("\r"), !authPrefix.contains("\n") else { throw ModelWorkspaceError.invalid("认证字段不合法。") }
        guard (contract.isText && kind == .llm) || (contract == .imageGenerations && kind == .image)
                || ([.syncMedia, .asyncMedia].contains(contract) && kind != .llm)
                || (contract == .audioSpeech && kind == .audio) else {
            throw ModelWorkspaceError.invalid("接口契约与输出类型不匹配。")
        }
        if contract == .asyncMedia {
            guard asynchronous.queryURL.contains("{id}"), !asynchronous.taskIDPath.isEmpty,
                  !asynchronous.statusPath.isEmpty, !asynchronous.outputPath.isEmpty,
                  !asynchronous.successValues.isEmpty, !asynchronous.failureValues.isEmpty else {
                throw ModelWorkspaceError.invalid("请配置异步查询地址及返回字段路径。")
            }
            if serviceID == nil || asynchronous.queryURL.hasPrefix("http") {
                try Self.validateURL(asynchronous.queryURL.replacingOccurrences(of: "{id}", with: "test"))
            }
        }
        if let field = referenceInputField {
            guard [.asyncMedia, .syncMedia].contains(contract), !field.isEmpty,
                  !["model", "prompt", "api_key", "authorization", "token", "secret"].contains(field.lowercased()) else {
                throw ModelWorkspaceError.invalid("参考输入字段仅适用于异步契约，且不能覆盖模型、题干或认证字段。")
            }
        }
        try mapping?.validate()
        if contract == .syncMedia, outputPath?.isEmpty != false { throw ModelWorkspaceError.invalid("请填写同步媒体输出 URL 路径。") }
        try validateExtraHeaders()
    }
    func validateExtraHeaders() throws {
        for (field, value) in headers ?? [:] {
            guard !field.isEmpty, !field.contains("\n"), !field.contains("\r"), !value.contains("\n"), !value.contains("\r"),
                  field.lowercased() != authHeader.lowercased(),
                  !["authorization", "proxy-authorization", "x-api-key", "xi-api-key", "wlt-api-key",
                    "x-goog-api-key", "x-auth-token", "cookie", "set-cookie"].contains(field.lowercased()) else {
                throw ModelWorkspaceError.invalid("认证请求头只能由钥匙串配置，附加请求头不可包含密钥。")
            }
        }
    }
    public static func validateURL(_ text: String) throws {
        guard let url = URL(string: text), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil, url.user == nil, url.password == nil, url.fragment == nil,
              url.scheme?.lowercased() == "https" || ModelAPIEndpoint.isLocalHTTP(url),
              (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).allSatisfy({
                  ["api-version", "alt"].contains($0.name) && $0.value?.isEmpty == false
              }) else {
            throw ModelWorkspaceError.invalid("需要完整的 HTTPS 接口地址，本机服务可用 HTTP；认证请使用密钥字段。")
        }
    }
}

public struct ModelReference: Codable, Equatable, Sendable {
    public var path: String
    public var version: String
    public var name: String?
    public var role: String?
    public var mediaKind: ModelKind?
    public init(path: String, name: String? = nil) { self.path = path; self.name = name; version = GenerationRunContext.fileVersion(path) }
    public var isCurrent: Bool { version != "missing" && version == GenerationRunContext.fileVersion(path) }
}

public struct ModelQuestion: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID().uuidString
    public var title = ""
    public var prompt = ""
    public var criteria = ""
    public var kind: ModelKind = .llm
    public var tags = ""
    public var dimensions: [ModelDimension] = [.response]
    public var references: [ModelReference] = []
    public var groupID: String?
    public var slot: Int?
    public var syncedPrompt: String?
    public var slotRevision: String?
    public var conflict = false
    public var nodeParameters: [String: JSONValue]?
    public var generationMode: String?
    public init() {}
    public var applicableDimensions: [ModelDimension] {
        dimensions.filter {
            switch $0 {
            case .response: return true
            case .beauty: return kind == .image || kind == .video
            case .reference: return !references.isEmpty
            case .consistency: return true
            case .motion: return kind == .video
            case .audio: return kind == .audio || kind == .video
            }
        }
    }
}

public struct ModelQuestionBank: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID().uuidString
    public var name = ""
    public var revision = UUID().uuidString
    public var groupIDs: [String] = []
    public var questions: [ModelQuestion] = []
    public var weights: [String: Double] = [:]
    public var updatedAt = Date()
    public init() {}
}

public enum ModelCellState: String, Codable, Sendable {
    case queued, running, polling, succeeded, failed, cancelled, unknown
    public var title: String {
        switch self { case .queued: return "排队"; case .running: return "运行中"; case .polling: return "等待远端"
        case .succeeded: return "成功"; case .failed: return "失败"; case .cancelled: return "取消"; case .unknown: return "提交未知" }
    }
    public var active: Bool { self == .queued || self == .running || self == .polling }
}

public struct ModelEvaluationCell: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID().uuidString
    public var questionID: String
    public var modelID: String
    public var state: ModelCellState = .queued
    public var text = ""
    public var mediaURLs: [String] = []
    public var localMediaPaths: [String] = []
    public var taskID: String?
    public var cliTask: GenerationTaskHandle?
    public var detail = ""
    public var startedAt: Date?
    public var completedAt: Date?
    public var scores: [String: Double] = [:]
    public var scoreSource = "人工"
    public var scoredAt: Date?
    public var gsbVerdict: ModelGSBVerdict?
    public var attempt = 0
    public var usageRecordID: String?
    public var terminalRemoteFailure = false
    public init(questionID: String, modelID: String) { self.questionID = questionID; self.modelID = modelID }
}

public struct ModelEvaluationRun: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID().uuidString
    public var title: String
    public var bank: ModelQuestionBank
    public var models: [ModelProfile]
    public var cells: [ModelEvaluationCell]
    public var createdAt = Date()
    public var cancelled = false
    public var gsbBaselineID: String?
    public var datasetNames: [String: String]?
    public init(bank: ModelQuestionBank, models: [ModelProfile]) throws {
        guard (1...14).contains(models.count), Set(models.map(\.id)).count == models.count else {
            throw ModelWorkspaceError.invalid("一次请选择 1–14 个不同模型。")
        }
        guard !bank.questions.isEmpty else { throw ModelWorkspaceError.invalid("题库没有有效题目。") }
        for profile in models { try profile.validate() }
        guard bank.questions.allSatisfy({ !$0.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !$0.conflict && $0.references.allSatisfy(\.isCurrent) }) else {
            throw ModelWorkspaceError.invalid("题目为空、素材缺失或存在同步冲突，请先修复题库。")
        }
        guard models.allSatisfy({ p in bank.questions.contains(where: { $0.kind == p.kind }) }) else {
            throw ModelWorkspaceError.invalid("所选模型在题库中没有同类型题目。")
        }
        title = bank.name; self.bank = bank; self.models = models
        cells = bank.questions.flatMap { q in models.filter { $0.kind == q.kind }.map { ModelEvaluationCell(questionID: q.id, modelID: $0.id) } }
    }
}

public enum ModelGSBVerdict: String, Codable, CaseIterable, Identifiable, Sendable {
    case good, same, bad
    public var id: Self { self }
    public var title: String {
        switch self { case .good: return "胜"; case .same: return "平"; case .bad: return "负" }
    }
}

public enum ModelGSB {
    public struct Entry: Equatable, Sendable {
        public let modelID: String
        public let good: Int
        public let same: Int
        public let bad: Int
        public var total: Int { good + same + bad }
        public var net: Int { good - bad }
    }

    /// Only successfully generated candidate/baseline pairs may be voted on.
    public static func canVote(run: ModelEvaluationRun, cell: ModelEvaluationCell) -> Bool {
        guard let baseline = run.gsbBaselineID, cell.modelID != baseline, cell.state == .succeeded else { return false }
        return run.cells.contains { $0.modelID == baseline && $0.questionID == cell.questionID && $0.state == .succeeded }
    }

    /// Ranks candidates on the intersection of judged question IDs. Group summaries
    /// can instead display each candidate's full set of judged pairs.
    public static func entries(run: ModelEvaluationRun, groupID: String? = nil, comparable: Bool = true) -> [Entry] {
        guard let baseline = run.gsbBaselineID else { return [] }
        let candidates = run.models.filter { $0.id != baseline }
        let questions = Set(run.bank.questions.filter { groupID == nil || $0.groupID == groupID }.map(\.id))
        let baselineSuccesses = Set(run.cells.filter { $0.modelID == baseline && $0.state == .succeeded }.map(\.questionID))
        let byModel = Dictionary(grouping: run.cells.filter {
            $0.modelID != baseline && $0.state == .succeeded && $0.gsbVerdict != nil &&
                questions.contains($0.questionID) && baselineSuccesses.contains($0.questionID)
        }, by: \.modelID)
        let shared = candidates.map { Set((byModel[$0.id] ?? []).map(\.questionID)) }
            .reduce(baselineSuccesses) { $0.intersection($1) }
        return candidates.compactMap { model in
            let votes = (byModel[model.id] ?? []).filter { !comparable || shared.contains($0.questionID) }.compactMap(\.gsbVerdict)
            guard !votes.isEmpty else { return nil }
            return Entry(modelID: model.id, good: votes.filter { $0 == .good }.count,
                         same: votes.filter { $0 == .same }.count, bad: votes.filter { $0 == .bad }.count)
        }.sorted { lhs, rhs in
            if lhs.net != rhs.net { return lhs.net > rhs.net }
            if lhs.good != rhs.good { return lhs.good > rhs.good }
            return lhs.modelID < rhs.modelID
        }
    }
}

public struct ModelWorkspaceDocument: Codable, Equatable, Sendable {
    public var schemaVersion = 1
    public var revision = UUID().uuidString
    public var profiles: [ModelProfile] = []
    public var services: [ModelServiceConnection]?
    public var credentialBindings: [String: ModelCredentialBinding]?
    public var defaults: [String: String] = [:]
    public var banks: [ModelQuestionBank] = []
    public var runs: [ModelEvaluationRun] = []
    public var legacyImported = false
    public init() {}
    enum CodingKeys: String, CodingKey, CaseIterable {
        case schemaVersion, revision, profiles, services, credentialBindings
        case defaults, banks, runs, legacyImported
    }
}

public enum ModelWorkspaceError: LocalizedError {
    case invalid(String), conflict, unreadable, submissionUnknown, http(Int), response, credential, remoteFailed
    public var errorDescription: String? {
        switch self { case .invalid(let s): return s
        case .conflict: return "数据已被另一窗口修改，请重新载入后再保存。"
        case .unreadable: return "模型数据无法读取，已停止写入以保护原文件。"
        case .submissionUnknown: return "提交状态未知，请到原服务核对；不会自动重复提交。"
        case .http(let code): return "接口返回 HTTP \(code)。"
        case .response: return "返回内容不符合所配置的接口契约。"
        case .credential: return "缺少可用密钥，请在配置中心保存认证。"
        case .remoteFailed: return "远端任务已明确失败，可主动重试新的请求。"
        }
    }
}

/// Independent actor and lock: canvas gestures never wait on model storage.
public actor ModelWorkspaceRepository {
    public let root: URL
    private let lock: StorageLock
    public init(root: URL = ClipSlotsPaths.dataRoot.appendingPathComponent("models", isDirectory: true)) {
        self.root = root
        lock = StorageLock(lockURL: root.appendingPathComponent(".lock"))
    }
    private var file: URL { root.appendingPathComponent("workspace.json") }
    private func read() throws -> ModelWorkspaceDocument {
        guard FileManager.default.fileExists(atPath: file.path) else { return ModelWorkspaceDocument() }
        do {
            let document = try JSONDecoder().decode(ModelWorkspaceDocument.self, from: Data(contentsOf: file))
            guard document.schemaVersion == 1 else { throw ModelWorkspaceError.unreadable }
            return document
        } catch { throw ModelWorkspaceError.unreadable }
    }
    public func load() throws -> ModelWorkspaceDocument { try read() }
    public func save(_ document: ModelWorkspaceDocument, expectedRevision: String?) throws -> ModelWorkspaceDocument {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return try lock.withLock(timeout: 0.5) {
            guard !lock.isDegraded else { throw ModelWorkspaceError.unreadable }
            var original: [String: Any] = [:]
            if FileManager.default.fileExists(atPath: file.path) {
                guard try read().revision == expectedRevision else { throw ModelWorkspaceError.conflict }
                guard let fields = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else {
                    throw ModelWorkspaceError.unreadable
                }
                original = fields
            } else if expectedRevision != nil { throw ModelWorkspaceError.conflict }
            var next = document; next.revision = UUID().uuidString
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            guard var fields = try JSONSerialization.jsonObject(with: encoder.encode(next)) as? [String: Any] else {
                throw ModelWorkspaceError.unreadable
            }
            // Preserve metadata owned by older or newer builds when updating
            // this schema. Known optional fields still follow the current edit.
            let known = Set(ModelWorkspaceDocument.CodingKeys.allCases.map(\.rawValue))
            for (key, value) in original where !known.contains(key) { fields[key] = value }
            try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]).write(to: file, options: .atomic)
            return next
        }
    }
}

public struct ModelRankingEntry: Identifiable, Sendable {
    public var id: String { model.id + dimensionKey }
    public var model: ModelProfile
    public var samples: Int
    public var scores: [String: Double]
    public var total: Double
    public var dimensionKey: String
    public var updatedAt: Date
}

public enum ModelRanking {
    /// A selected run fixes bank version, rubric, model revision and sample set.
    public static func entries(run: ModelEvaluationRun, kind: ModelKind) -> [ModelRankingEntry] {
        var output: [ModelRankingEntry] = []
        for model in run.models where model.kind == kind {
            var groups: [String: [(ModelEvaluationCell, [ModelDimension])]] = [:]
            for cell in run.cells where cell.modelID == model.id && cell.state == .succeeded && cell.scoredAt != nil {
                guard let q = run.bank.questions.first(where: { $0.id == cell.questionID }) else { continue }
                let dims = q.applicableDimensions
                guard !dims.isEmpty, dims.allSatisfy({ cell.scores[$0.rawValue].map { $0.isFinite && (0...100).contains($0) } == true }) else { continue }
                let key = dims.map(\.rawValue).sorted().joined(separator: ",") + "|" + cell.scoreSource
                groups[key, default: []].append((cell, dims))
            }
            for (key, values) in groups {
                var means: [String: Double] = [:]
                for dimension in values[0].1 {
                    means[dimension.rawValue] = values.reduce(0) { $0 + ($1.0.scores[dimension.rawValue] ?? 0) } / Double(values.count)
                }
                let weighted = means.map { (score: $0.value, weight: max(0, run.bank.weights[$0.key] ?? 1)) }
                let denominator = weighted.reduce(0) { $0 + $1.weight }
                guard denominator > 0 else { continue }
                output.append(.init(model: model, samples: values.count, scores: means,
                    total: weighted.reduce(0) { $0 + $1.score * $1.weight } / denominator,
                    dimensionKey: key + "|" + values.map { $0.0.questionID }.sorted().joined(separator: ","),
                    updatedAt: values.compactMap { $0.0.scoredAt }.max() ?? run.createdAt))
            }
        }
        return output.sorted { $0.dimensionKey == $1.dimensionKey ? $0.total > $1.total : $0.dimensionKey < $1.dimensionKey }
    }
}
