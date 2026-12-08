import Foundation

public protocol ModelHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public struct ModelURLSessionTransport: ModelHTTPTransport {
    public init() {}
    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        // Disallow cross-origin redirects carrying custom authentication headers.
        let session = URLSession(configuration: .ephemeral, delegate: ModelNoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard data.count <= 32 * 1024 * 1024, let http = response as? HTTPURLResponse else {
            throw ModelWorkspaceError.response
        }
        return (data, http.statusCode)
    }
}

final class ModelNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

private actor ModelSubmissionWitness {
    var started = false
    func markStarted() { started = true }
}

public enum ModelJSONPath {
    public static func value(_ root: JSONValue, path: String) -> JSONValue? {
        var current: JSONValue? = root
        for part in path.split(separator: ".").map(String.init) {
            if let index = Int(part), let array = current?.arrayValue {
                guard array.indices.contains(index) else { return nil }
                current = array[index]
            } else { current = current?[part] }
        }
        return current
    }
    public static func media(_ value: JSONValue?) -> [String] {
        let values = value?.arrayValue ?? value.map { [$0] } ?? []
        return values.compactMap(\.stringValue).filter { GenerationWire.mediaURL($0) != nil }
    }
}

public struct ModelEvaluationOutput: Sendable {
    public var text = ""
    public var urls: [String] = []
    public var paths: [String] = []
    public var usage: ModelTokenUsage
    public init(text: String = "", urls: [String] = [], paths: [String] = [], usage: ModelTokenUsage = .init()) {
        self.text = text; self.urls = urls; self.paths = paths; self.usage = usage
    }
}

/// The HTTP adapter never retries POST or silently changes a selected provider.
public struct ModelEvaluationService: Sendable {
    private let transport: any ModelHTTPTransport
    public init(transport: any ModelHTTPTransport = ModelURLSessionTransport()) { self.transport = transport }
    private func request(profile: ModelProfile, key: String?, url: String, method: String,
                         body: JSONValue? = nil) throws -> URLRequest {
        try ModelProfile.validateURL(url)
        let encodedModel = profile.model.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        guard let target = URL(string: url.replacingOccurrences(of: "{model}", with: encodedModel)) else { throw ModelWorkspaceError.invalid("接口地址无效。") }
        var request = URLRequest(url: target, timeoutInterval: profile.timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if profile.contract == .audioSpeech { request.setValue("audio/*", forHTTPHeaderField: "Accept") }
        for (name, value) in profile.headers ?? [:] { request.setValue(value, forHTTPHeaderField: name) }
        if profile.contract == .anthropicMessages { request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        if profile.requiresKey {
            guard let key, !key.isEmpty, !key.contains("\n"), !key.contains("\r") else { throw ModelWorkspaceError.credential }
            request.setValue(profile.authPrefix + key, forHTTPHeaderField: profile.authHeader)
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        return request
    }

    public func input(question: ModelQuestion, profile: ModelProfile) throws -> JSONValue {
        try profile.validate()
        guard question.kind == profile.kind, !question.conflict, !question.prompt.isEmpty,
              question.references.allSatisfy(\.isCurrent) else {
            throw ModelWorkspaceError.invalid("题目类型、内容或参考素材无效。")
        }
        var fields = profile.parameters
        // Authentication must not be smuggled into exportable default parameters.
        guard !fields.keys.contains(where: { ["api_key", "apikey", "authorization", "access_token", "token"].contains($0.lowercased()) }) else {
            throw ModelWorkspaceError.invalid("密钥只能保存在认证字段，不能放入默认参数。")
        }
        fields["model"] = .string(profile.model)
        if profile.contract.isText {
            var content: JSONValue = .string(question.prompt)
            if !question.references.isEmpty {
                guard profile.supportsImages else { throw ModelWorkspaceError.invalid("该 LLM 未声明图像输入能力。") }
                var parts: [JSONValue] = [["type": "text", "text": .string(question.prompt)]]
                for ref in question.references {
                    let url = URL(fileURLWithPath: ref.path)
                    let ext = URL(fileURLWithPath: ref.name ?? ref.path).pathExtension.lowercased()
                    let mime = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp"][ext]
                    guard let mime, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          size <= 12 * 1024 * 1024 else { throw ModelWorkspaceError.invalid("LLM 参考输入需要 12MB 内的 PNG/JPEG/WebP。") }
                    let encoded = try Data(contentsOf: url).base64EncodedString()
                    parts.append(["type": "image_url", "image_url": ["url": .string("data:\(mime);base64,\(encoded)")]])
                }
                content = .array(parts)
            }
            fields["messages"] = [["role": "user", "content": content]]
            fields["stream"] = false
            return ModelTextWire.body(fields, contract: profile.contract)
        } else {
            fields[profile.mapping?.promptField ?? (profile.contract == .audioSpeech ? "input" : "prompt")] = .string(question.prompt)
            for (semantic, wire) in profile.mapping?.parameterFields ?? [:] {
                if let value = question.nodeParameters?[semantic] { fields[wire] = value }
            }
            // Never silently ignore references for an unsupported generation contract.
            if !question.references.isEmpty {
                var references: [String: [JSONValue]] = [:]
                for ref in question.references {
                    let mime = Self.mime(for: ref)
                    let kind = ref.mediaKind ?? (mime.hasPrefix("image/") ? .image : mime.hasPrefix("video/") ? .video : .audio)
                    let field = profile.mapping?.referenceFields[ref.role ?? ""]
                        ?? profile.mapping?.referenceFields[kind.rawValue]
                        ?? (kind == .image ? profile.referenceInputField : nil)
                    guard let field, !mime.isEmpty, let size = try? URL(fileURLWithPath: ref.path).resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          size > 0, size <= 20 * 1024 * 1024 else {
                        throw ModelWorkspaceError.invalid("请为 \(ref.role ?? kind.title) 配置参考输入映射；单个内联素材需小于 20 MB。")
                    }
                    let encoded = try Data(contentsOf: URL(fileURLWithPath: ref.path)).base64EncodedString()
                    let value: JSONValue = profile.mapping?.referenceEncoding == "base64Object"
                        ? ["type": .string(kind.rawValue), "role": .string(ref.role ?? "reference"), "mime_type": .string(mime), "data": .string(encoded)]
                        : .string("data:\(mime);base64," + encoded)
                    references[field, default: []].append(value)
                }
                for (field, values) in references {
                    if profile.mapping?.referenceShape == "single" {
                        guard values.count == 1 else { throw ModelWorkspaceError.invalid("单值参考字段收到多个素材，请改用数组或区分首尾帧映射。") }
                        fields[field] = values[0]
                    } else { fields[field] = .array(values) }
                }
            }
        }
        return .object(fields)
    }
    public static func mime(for ref: ModelReference) -> String {
        let ext = URL(fileURLWithPath: ref.name ?? ref.path).pathExtension.lowercased()
        return ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp",
                "mp4": "video/mp4", "mov": "video/quicktime", "webm": "video/webm",
                "mp3": "audio/mpeg", "wav": "audio/wav", "m4a": "audio/mp4", "ogg": "audio/ogg", "flac": "audio/flac"][ext] ?? ""
    }

    public func submit(question: ModelQuestion, profile: ModelProfile, key: String?,
                       usageID: String = UUID().uuidString,
                       didConfirmTask: @Sendable (String) async throws -> Void) async throws -> ModelEvaluationOutput? {
        let started = Date()
        do {
            let result = try await submitRequest(question: question, profile: profile, key: key, didConfirmTask: didConfirmTask)
            await ModelUsageLedger.shared.recordSafely(.init(id: usageID, profile: profile, startedAt: started,
                outcome: result == nil ? .unknown : .succeeded, usage: result?.usage ?? .init(),
                mediaOutputs: result.map { $0.urls.count + $0.paths.count }))
            return result
        } catch {
            let outcome: ModelUsageRecord.Outcome
            if case ModelWorkspaceError.submissionUnknown = error { outcome = .unknown }
            else { outcome = error is CancellationError ? .cancelled : .failed }
            await ModelUsageLedger.shared.recordSafely(.init(id: usageID, profile: profile, startedAt: started, outcome: outcome))
            throw error
        }
    }
    private func submitRequest(question: ModelQuestion, profile: ModelProfile, key: String?,
                       didConfirmTask: @Sendable (String) async throws -> Void) async throws -> ModelEvaluationOutput? {
        let body = try input(question: question, profile: profile)
        let request = try request(profile: profile, key: key, url: profile.endpoint, method: "POST", body: body)
        try Task.checkCancellation()
        let data: Data; let status: Int
        let witness = ModelSubmissionWitness()
        do { (data, status) = try await ModelRequestBudget.shared.withPermit(profile: profile) {
            try Task.checkCancellation()
            await witness.markStarted()
            return try await transport.send(request)
        } }
        catch {
            if await !witness.started { throw error }
            throw ModelWorkspaceError.submissionUnknown
        }
        if (400...499).contains(status) { throw ModelWorkspaceError.http(status) }
        guard (200...299).contains(status) else { throw ModelWorkspaceError.submissionUnknown }
        if profile.contract == .audioSpeech {
            let ext = profile.outputExtension ?? profile.parameters["response_format"]?.stringValue ?? "mp3"
            guard Self.validAudio(data, extension: ext) else { throw ModelWorkspaceError.submissionUnknown }
            let root = ClipSlotsPaths.dataRoot.appendingPathComponent("models/media")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let file = root.appendingPathComponent(UUID().uuidString + "." + ext)
            try data.write(to: file, options: .atomic)
            return .init(paths: [file.path])
        }
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw ModelWorkspaceError.submissionUnknown }
        // Reject reflection before persisting task IDs, URLs or media metadata.
        guard !ModelSecretRedaction.contains(root, secret: key) else { throw ModelWorkspaceError.submissionUnknown }
        let usage = ModelTokenUsage.parse(root)
        switch profile.contract {
        case .chatCompletions, .responses, .anthropicMessages, .geminiContent:
            guard let text = try? ModelTextWire.assistant(root, contract: profile.contract)["content"]?.stringValue, !text.isEmpty else {
                throw ModelWorkspaceError.submissionUnknown
            }
            return .init(text: text, usage: usage)
        case .imageGenerations:
            let urls = root["data"]?.arrayValue?.compactMap { $0["url"]?.stringValue }.filter { GenerationWire.mediaURL($0) != nil } ?? []
            var paths: [String] = []
            for encoded in root["data"]?.arrayValue?.compactMap({ $0["b64_json"]?.stringValue }) ?? [] {
                guard let bytes = Data(base64Encoded: encoded), !bytes.isEmpty, bytes.count <= 24 * 1024 * 1024 else {
                    throw ModelWorkspaceError.submissionUnknown
                }
                let root = ClipSlotsPaths.dataRoot.appendingPathComponent("models/media")
                do {
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    let path = root.appendingPathComponent(UUID().uuidString + ".png")
                    try bytes.write(to: path, options: .atomic); paths.append(path.path)
                } catch { throw ModelWorkspaceError.submissionUnknown }
            }
            guard !urls.isEmpty || !paths.isEmpty else { throw ModelWorkspaceError.submissionUnknown }
            return .init(urls: urls, paths: paths, usage: usage)
        case .syncMedia:
            let urls = ModelJSONPath.media(ModelJSONPath.value(root, path: profile.outputPath ?? ""))
            guard !urls.isEmpty else { throw ModelWorkspaceError.submissionUnknown }
            return .init(urls: urls, usage: usage)
        case .audioSpeech: throw ModelWorkspaceError.response
        case .asyncMedia:
            guard let id = ModelJSONPath.value(root, path: profile.asynchronous.taskIDPath)?.stringValue,
                  !id.isEmpty, id.utf8.count < 512 else { throw ModelWorkspaceError.submissionUnknown }
            try await didConfirmTask(id)
            return nil
        }
    }
    public static func validAudio(_ data: Data, extension ext: String) -> Bool {
        guard data.count > 12, data.count <= 32 * 1024 * 1024 else { return false }
        let header = String(decoding: data.prefix(4), as: UTF8.self)
        switch ext {
        case "mp3": return header.hasPrefix("ID3") || (data[0] == 0xff && data[1] & 0xe0 == 0xe0)
        case "aac": return data[0] == 0xff && data[1] & 0xf0 == 0xf0
        case "wav": return header == "RIFF" && String(decoding: data[8..<12], as: UTF8.self) == "WAVE"
        case "opus": return header == "OggS"
        case "flac": return header == "fLaC"
        case "pcm": return data.count % 2 == 0
        default: return false
        }
    }

    public func discover(service: ModelServiceConnection, key: String?) async throws -> [DiscoveredModel] {
        try service.validate()
        guard !service.discoveryURL.isEmpty else { throw ModelWorkspaceError.invalid("请填写只读模型发现地址。") }
        var p = ModelProfile(); p.requiresKey = service.requiresKey; p.authHeader = service.authHeader
        p.authPrefix = service.authPrefix; p.timeout = service.timeout
        let req = try request(profile: p, key: key, url: service.url(service.discoveryURL), method: "GET")
        p.serviceID = service.id; p.serviceConcurrency = service.concurrency
        let snapshot = p
        let (data, status) = try await ModelRequestBudget.shared.withPermit(profile: snapshot) { try await transport.send(req) }
        guard (200...299).contains(status) else { throw ModelWorkspaceError.http(status) }
        let root = try JSONDecoder().decode(JSONValue.self, from: data)
        guard !ModelSecretRedaction.contains(root, secret: key) else { throw ModelWorkspaceError.response }
        guard let items = ModelJSONPath.value(root, path: service.discoveryPath)?.arrayValue else { throw ModelWorkspaceError.response }
        return items.compactMap {
            guard let id = $0["id"]?.stringValue ?? $0["name"]?.stringValue, !id.isEmpty else { return nil }
            return DiscoveredModel(id: id, title: $0["displayName"]?.stringValue ?? id)
        }
    }

    public func discover(_ lookup: ModelListLookup, key: String?) async throws -> [DiscoveredModel] {
        let profile = lookup.profile
        if lookup.requiresKey {
            guard let key, ModelAPIBatchParser.validKey(key) else { throw ModelWorkspaceError.credential }
        }
        let req = try request(profile: profile, key: key, url: lookup.url.absoluteString, method: "GET")
        let (data, status) = try await ModelRequestBudget.shared.withPermit(profile: profile) {
            try Task.checkCancellation()
            return try await transport.send(req)
        }
        guard (200...299).contains(status) else { throw ModelWorkspaceError.http(status) }
        guard data.count <= 2 * 1024 * 1024,
              let root = try? JSONDecoder().decode(JSONValue.self, from: data),
              !ModelSecretRedaction.contains(root, secret: key),
              let items = ModelJSONPath.value(root, path: lookup.responsePath)?.arrayValue,
              items.count <= 5000 else { throw ModelWorkspaceError.response }
        var seen = Set<String>()
        func text(_ value: String?) -> String? {
            guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  value.utf8.count <= 512, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
            return value
        }
        let models = items.compactMap { item -> DiscoveredModel? in
            guard let id = text(item["id"]?.stringValue ?? item["name"]?.stringValue),
                  seen.insert(id).inserted else { return nil }
            let title = text(item["display_name"]?.stringValue ?? item["displayName"]?.stringValue) ?? id
            return DiscoveredModel(id: id, title: title)
        }
        guard items.isEmpty || !models.isEmpty else { throw ModelWorkspaceError.response }
        return models.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    public func query(profile: ModelProfile, key: String?, taskID: String,
                      usageID: String? = nil, startedAt: Date? = nil) async throws -> ModelEvaluationOutput? {
        let encoded = taskID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let url = profile.asynchronous.queryURL.replacingOccurrences(of: "{id}", with: encoded)
        guard ModelAPIEndpoint.origin(url) == ModelAPIEndpoint.origin(profile.endpoint) else {
            throw ModelWorkspaceError.invalid("任务查询地址必须与提交地址同源。")
        }
        let req = try request(profile: profile, key: key, url: url, method: "GET")
        let (data, status) = try await ModelRequestBudget.shared.withPermit(profile: profile) { try await transport.send(req) }
        guard (200...299).contains(status) else { throw ModelWorkspaceError.http(status) }
        let root = try JSONDecoder().decode(JSONValue.self, from: data)
        guard !ModelSecretRedaction.contains(root, secret: key) else { throw ModelWorkspaceError.response }
        guard let state = ModelJSONPath.value(root, path: profile.asynchronous.statusPath)?.stringValue else {
            throw ModelWorkspaceError.response
        }
        if profile.asynchronous.failureValues.contains(state) {
            if let usageID { await ModelUsageLedger.shared.recordSafely(.init(id: usageID, profile: profile,
                startedAt: startedAt ?? Date(), outcome: .failed)) }
            throw ModelWorkspaceError.remoteFailed
        }
        guard profile.asynchronous.successValues.contains(state) else { return nil }
        let urls = ModelJSONPath.media(ModelJSONPath.value(root, path: profile.asynchronous.outputPath))
        guard !urls.isEmpty else { throw ModelWorkspaceError.response }
        let usage = ModelTokenUsage.parse(root)
        if let usageID { await ModelUsageLedger.shared.recordSafely(.init(id: usageID, profile: profile,
            startedAt: startedAt ?? Date(), outcome: .succeeded, usage: usage, mediaOutputs: urls.count)) }
        return .init(urls: urls, usage: usage)
    }

    public func generateQuestions(profile: ModelProfile, key: String?, topic: String,
                                  kind: ModelKind, count: Int, dimensions: [ModelDimension]) async throws -> [ModelQuestion] {
        guard profile.kind == .llm, (1...50).contains(count) else { throw ModelWorkspaceError.invalid("出题需要 LLM，数量范围 1–50。") }
        var question = ModelQuestion(); question.kind = .llm
        question.prompt = """
        为\(kind.title)模型测评出\(count)道不同题，主题：\(topic)。
        考察：\(dimensions.map(\.title).joined(separator: "、"))。
        每题给出可观察的评分标准，不能把模型自答当标准答案。避免依赖未提供的参考文件。
        仅返回 JSON 数组，每个元素包含 title、prompt、criteria、tags 字符串，不要 Markdown。
        """
        guard let result = try await submit(question: question, profile: profile, key: key, didConfirmTask: { _ in }),
              let raw = result.text.data(using: .utf8),
              let rows = try? JSONDecoder().decode(JSONValue.self, from: raw).arrayValue,
              !rows.isEmpty, rows.count <= count else { throw ModelWorkspaceError.response }
        var seen = Set<String>()
        return try rows.map { row in
            guard let prompt = row["prompt"]?.stringValue, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(prompt).inserted, let criteria = row["criteria"]?.stringValue, !criteria.isEmpty else {
                throw ModelWorkspaceError.response
            }
            var q = ModelQuestion(); q.kind = kind; q.prompt = prompt
            q.title = row["title"]?.stringValue ?? String(prompt.prefix(32))
            q.criteria = criteria; q.tags = row["tags"]?.stringValue ?? ""; q.dimensions = dimensions
            return q
        }
    }
}
