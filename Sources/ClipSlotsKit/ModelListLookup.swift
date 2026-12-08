import Foundation

/// A read-only lookup that can be prepared before the draft has a name or model ID.
public struct ModelListLookup: Sendable {
    public let url: URL
    public let origin: String
    public let requiresKey: Bool
    public let sharedCredential: ModelCredentialReference?
    let profile: ModelProfile
    let responsePath: String

    public init(draft: ModelProfile, services: [ModelServiceConnection],
                headers: [String: String] = [:]) throws {
        guard !draft.isCLI, draft.managedRuntime == nil, draft.catalogID == nil else {
            throw ModelWorkspaceError.invalid("此配置不支持获取模型列表。")
        }
        var requestProfile = draft
        // This lookup uses JSON, never the generation contract's body or media headers.
        requestProfile.model = ""
        requestProfile.contract = .chatCompletions
        requestProfile.headers = headers
        let endpoint = draft.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let shared: ModelServiceConnection?
        let requestEndpoint: String
        if let id = draft.serviceID {
            guard let service = services.first(where: { $0.id == id && $0.enabled }) else {
                throw ModelWorkspaceError.invalid("共享服务未配置或已停用。")
            }
            try service.validate()
            shared = service
            requestEndpoint = endpoint.isEmpty ? service.baseURL : service.url(endpoint)
            guard ModelAPIEndpoint.origin(requestEndpoint) == ModelAPIEndpoint.origin(service.baseURL) else {
                throw ModelWorkspaceError.invalid("模型请求地址必须与关联服务同源。")
            }
            requestProfile.authHeader = service.authHeader
            requestProfile.authPrefix = service.authPrefix
            requestProfile.requiresKey = service.requiresKey
            requestProfile.timeout = service.timeout
            requestProfile.serviceConcurrency = service.concurrency
        } else {
            shared = nil
            requestEndpoint = endpoint
        }
        guard !requestEndpoint.isEmpty else {
            throw ModelWorkspaceError.invalid("请先填写请求地址。")
        }
        try ModelProfile.validateURL(requestEndpoint.replacingOccurrences(of: "{model}", with: "model"))
        guard let origin = ModelAPIEndpoint.origin(requestEndpoint) else {
            throw ModelWorkspaceError.invalid("接口地址无效。")
        }
        let target: String
        if let shared, !shared.discoveryURL.isEmpty {
            target = shared.url(shared.discoveryURL)
            responsePath = shared.discoveryPath
        } else {
            target = try Self.compatibleEndpoint(requestEndpoint, contract: draft.contract,
                                                 useSharedBase: shared != nil && endpoint.isEmpty)
            responsePath = "data"
        }
        try ModelProfile.validateURL(target)
        guard let url = URL(string: target), ModelAPIEndpoint.origin(target) == origin else {
            throw ModelWorkspaceError.invalid("模型发现地址必须与服务地址同源。")
        }
        // Use the same public-header policy as saving a model, plus exclude
        // transport headers that do not belong on a read-only request.
        let transportHeaders: Set<String> = ["host", "content-length", "transfer-encoding", "connection", "expect"]
        let permittedFieldCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&'*+-.^_`|~")
        func validField(_ field: String) -> Bool {
            !field.isEmpty && field.unicodeScalars.allSatisfy(permittedFieldCharacters.contains)
                && !transportHeaders.contains(field.lowercased())
        }
        guard validField(requestProfile.authHeader),
              !(requestProfile.authHeader + requestProfile.authPrefix).unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              headers.keys.allSatisfy(validField) else {
            throw ModelWorkspaceError.invalid("认证字段不合法。")
        }
        try requestProfile.validateExtraHeaders()
        requestProfile.timeout = min(20, max(5, requestProfile.timeout.isFinite ? requestProfile.timeout : 20))
        self.url = url; self.origin = origin; self.requiresKey = requestProfile.requiresKey
        self.sharedCredential = shared.flatMap { service in
            service.requiresKey ? .init(service: ModelServiceConnection.keyService, account: service.keyAccount) : nil
        }
        self.profile = requestProfile
    }

    /// Never turns an arbitrary generation path into a guessed network probe.
    private static func compatibleEndpoint(_ endpoint: String, contract: ModelAPIContract,
                                           useSharedBase: Bool) throws -> String {
        let suffix: String?
        switch contract {
        case .chatCompletions: suffix = "/chat/completions"
        case .responses: suffix = "/responses"
        case .imageGenerations: suffix = "/images/generations"
        case .audioSpeech: suffix = "/audio/speech"
        default: suffix = nil
        }
        let unsupported = ModelWorkspaceError.invalid("此接口未配置模型列表地址，可继续手填模型标识。")
        guard let suffix, var components = URLComponents(string: endpoint), !endpoint.contains("{model}") else {
            throw unsupported
        }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if !useSharedBase {
            guard path.hasSuffix(suffix) else { throw unsupported }
            path.removeLast(suffix.count)
        }
        components.percentEncodedPath = path + "/models"
        guard let result = components.string else { throw unsupported }
        return result
    }

    public func savedBinding(profileID: String, scope: ModelCredentialScope,
                             document: ModelWorkspaceDocument) -> ModelCredentialBinding? {
        let id = ModelCredentialBinding.id(profileID: profileID, scope: scope)
        guard requiresKey, scope.isAvailable, let binding = document.credentialBindings?[id],
              binding.profileID == profileID, binding.scope == scope, binding.origin == origin else { return nil }
        return binding
    }
}
