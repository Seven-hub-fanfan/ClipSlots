import Foundation
import ClipSlotsKit

/// Credentials and provider calls stay in the native host; the original web
/// executor receives normalized messages and never receives API keys.
final class CinemapModelBridge {
    private let repository: ModelWorkspaceRepository
    private let onCredentialIssue: (String?) -> Void
    private var tasks: [String: Task<Void, Never>] = [:]
    init(root: URL, onCredentialIssue: @escaping (String?) -> Void = { _ in }) {
        repository = ModelWorkspaceRepository(root: root.appendingPathComponent("models", isDirectory: true))
        self.onCredentialIssue = onCredentialIssue
    }
    deinit { tasks.values.forEach { $0.cancel() } }
    func cancelAll() { tasks.values.forEach { $0.cancel() }; tasks.removeAll() }

    /// Run on a user gesture only; authorization never resubmits the prior turn.
    func authorize() async throws {
        let selection = try Self.selectedProfile(try await repository.load())
        if selection.requiresKey {
            let value = try await ModelCredentialVault.read(profile: selection, retryAfterFailure: true, timeout: 120)
            guard value?.isEmpty == false else { throw ModelWorkspaceError.credential }
        }
    }

    func receive(_ record: [String: Any], reply: @escaping (Data) -> Void) {
        guard let id = record["id"] as? String, id.count <= 128,
              let operation = record["operation"] as? String else { return }
        if operation == "cancel" { tasks.removeValue(forKey: id)?.cancel(); return }
        guard tasks[id] == nil else { return }
        let fields = record["fields"] as? [String: Any] ?? [:]
        tasks[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.tasks[id] = nil }
            var envelope: [String: Any] = ["id": id]
            do {
                let document = try await self.repository.load()
                let selection = try Self.selectedProfile(document)
                if operation == "capabilities" {
                    envelope["result"] = ["available": true, "model": selection.model, "name": selection.name]
                } else if operation == "complete" {
                    guard let messages = fields["messages"] as? [[String: Any]],
                          messages.count <= 100, let tools = fields["tools"] as? [[String: Any]],
                          tools.count <= 24 else { throw ModelWorkspaceError.invalid("助手上下文无效。") }
                    let key = try await ModelCredentialVault.read(profile: selection)
                    if selection.requiresKey && (key?.isEmpty != false) { throw ModelWorkspaceError.credential }
                    try Task.checkCancellation()
                    self.onCredentialIssue(nil)
                    var chat = URLRequest(url: URL(string: selection.endpoint.replacingOccurrences(of: "{model}", with: "model"))!)
                    chat.httpMethod = "POST"
                    chat.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    if let key { chat.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
                    var payload: [String: Any] = [
                        "model": selection.model, "stream": false, "messages": messages
                    ]
                    if !tools.isEmpty { payload["tools"] = tools }
                    chat.httpBody = try JSONSerialization.data(withJSONObject: payload)
                    let request = try AgentProviderTransport(profile: selection).request(chat)
                    let (bytes, status) = try await ModelRequestBudget.shared.withPermit(profile: selection) {
                        try await ModelURLSessionTransport().send(request)
                    }
                    try Task.checkCancellation()
                    guard (200...299).contains(status) else { throw ModelWorkspaceError.http(status) }
                    guard bytes.count <= 2 * 1024 * 1024 else { throw ModelWorkspaceError.response }
                    let root = try JSONDecoder().decode(JSONValue.self, from: bytes)
                    let assistant = try ModelTextWire.assistant(root, contract: selection.contract)
                    var result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(assistant)) as? [String: Any] ?? [:]
                    let usage = ModelTokenUsage.parse(root)
                    if let pricing = selection.pricing, pricing.currency == "USD",
                       let amount = pricing.estimate(input: usage.input, output: usage.output) {
                        result["_costCents"] = amount * 100
                    }
                    envelope["result"] = result
                } else { throw ModelWorkspaceError.invalid("不支持的助手模型请求。") }
            } catch is CancellationError { return }
            catch {
                let missingKey: Bool
                if case .credential? = error as? ModelWorkspaceError { missingKey = true }
                else { missingKey = false }
                if operation == "complete", !Task.isCancelled, error is AgentKeychainError || missingKey {
                    self.onCredentialIssue(error.localizedDescription)
                }
                // Do not forward a provider response body: it may echo headers.
                envelope["error"] = (error as? AgentKeychainError)?.localizedDescription
                    ?? (error as? ModelWorkspaceError)?.localizedDescription
                    ?? "模型连接失败，请检查模型配置中心的默认文本模型。"
                if operation == "capabilities" {
                    envelope = ["id": id, "result": ["available": false, "reason": envelope["error"]!]]
                }
            }
            guard !Task.isCancelled, let data = try? JSONSerialization.data(withJSONObject: envelope) else { return }
            reply(data + Data([10]))
        }
    }
    static func selectedProfile(_ document: ModelWorkspaceDocument) throws -> ModelProfile {
        var reasons: [String] = []
        for purpose in [ModelPurpose.agent, .canvasAgent, .canvasText] {
            guard let id = document.defaults[purpose.rawValue],
                  let raw = document.profiles.first(where: { $0.id == id && $0.enabled && $0.kind == .llm }) else { continue }
            let resolved: ModelProfile
            do {
                resolved = try ModelManagedResolver.resolve(raw, document: document, scope: .init(purpose: purpose))
            } catch {
                reasons.append("模型用途绑定无法解析。")
                continue
            }
            guard !resolved.isCLI, resolved.managedRuntime == nil, resolved.contract.isText else { continue }
            return sceneProfile(resolved)
        }
        throw ModelWorkspaceError.invalid(reasons.first
            ?? "请在模型配置中心设置默认文本模型；本机小方块命令可直接使用，外部 Agent 可通过 Cinemap MCP 操作。")
    }

    private static func sceneProfile(_ profile: ModelProfile) -> ModelProfile {
        // Only remap retired aliases on the official provider, and only for
        // CineMap. An explicitly selected model or a proxy keeps its own ID.
        guard profile.contract == .chatCompletions,
              URL(string: profile.endpoint)?.host?.lowercased() == "api.deepseek.com",
              ["deepseek-chat", "deepseek-reasoner"].contains(profile.model.lowercased()) else { return profile }
        var current = profile
        current.model = "deepseek-flash"
        if current.parameters["thinking"] == nil {
            current.parameters["thinking"] = ["type": profile.model.lowercased() == "deepseek-chat" ? "disabled" : "enabled"]
        }
        return current
    }
}
