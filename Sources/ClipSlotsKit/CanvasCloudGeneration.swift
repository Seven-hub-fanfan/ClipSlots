import Foundation

public struct CanvasCloudConfiguration: Codable, Equatable {
    public enum Provider: String, Codable, CaseIterable {
        case elevenLabs, miniMax, tripo, worldLabs
        public var isAvailable: Bool { self == .elevenLabs || self == .miniMax }
        public static var available: [Self] { allCases.filter(\.isAvailable) }
        public var title: String {
            switch self { case .elevenLabs: return "ElevenLabs"; case .miniMax: return "MiniMax"
            case .tripo: return "Tripo"; case .worldLabs: return "World Labs" }
        }
    }
    public enum Mode: String, Codable { case music, sound, text3D, image3D, world, rig, animate }
    public var provider: Provider = .elevenLabs
    public var mode: Mode = .music
    public var prompt = ""
    public var lyrics = ""
    public var duration: Double = 30
    public var instrumental = true
    public var model = ""
    public var inputAttachmentID: String?
    public var sourceTaskID: String?
    public var animation = "walk"
    public var inPlace = true
    public var detailedTexture = false
    public var worldQuality = "100k"
    public var task: CanvasCloudTask?
    /// Set only by the explicit "new task" action, never by changing a picker.
    public var replacesReceiptID: UUID?
    public init() {}
    public var isAvailable: Bool {
        provider.isAvailable && (mode == .music || (provider == .elevenLabs && mode == .sound))
    }
    public var effectiveModel: String {
        model.isEmpty ? (supportedModels.first ?? "") : model
    }
    public var serviceIdentity: CanvasCloudServiceIdentity {
        .init(provider: provider, mode: mode)
    }
    public var supportedModels:[String] {
        switch provider {
        case .elevenLabs:return mode == .sound ? ["eleven_text_to_sound_v2","eleven_text_to_sound_v3"] : ["music_v1","music_v2","music_v2_5"]
        case .miniMax:return ["music-2.6","music-3.0"]
        case .tripo:return mode == .rig ? ["v3.0-20260909"] : mode == .animate ? [] : ["v3.1-20260211"]
        case .worldLabs:return ["marble-1.1","marble-1.1-plus"]
        }
    }
    public var validationError: String? {
        guard prompt.utf8.count <= 65_536, lyrics.utf8.count <= 32_768, model.utf8.count <= 256,
              (inputAttachmentID?.utf8.count ?? 0) <= 256, (sourceTaskID?.utf8.count ?? 0) <= 256 else {
            return "提示词、歌词或任务标识超过本地字节预算"
        }
        if !model.isEmpty && !supportedModels.contains(model) {return "模型与所选服务或生成类型不匹配"}
        guard duration.isFinite else { return "时长无效" }
        switch (provider, mode) {
        case (.elevenLabs, .music):
            if prompt.isEmpty || prompt.count > 4100 || !(3...600).contains(duration) { return "音乐提示词需为 1–4100 字，时长 3–600 秒" }
        case (.elevenLabs, .sound):
            if prompt.isEmpty || prompt.count > 4100 || !(0.5...30).contains(duration) { return "音效提示词需为 1–4100 字，时长 0.5–30 秒" }
        case (.miniMax, .music):
            if prompt.isEmpty || prompt.count > 2000 || lyrics.count > 3500 { return "MiniMax 提示词最多 2000 字，歌词最多 3500 字" }
            if !instrumental && lyrics.isEmpty { return "请填写歌词，或选择纯音乐" }
        case (.tripo, .text3D):
            if prompt.isEmpty || prompt.count > 1024 { return "3D 提示词需为 1–1024 字" }
        case (.tripo, .image3D):
            if inputAttachmentID?.isEmpty != false { return "请先选择参考图片" }
        case (.tripo, .rig), (.tripo, .animate):
            if sourceTaskID?.isEmpty != false { return "请先选择已完成的 Tripo 模型任务" }
            if mode == .animate && !["idle","walk","run","jump"].contains(animation) { return "请选择支持的动作" }
        case (.worldLabs, .world):
            if prompt.isEmpty || prompt.count > 10000 || !["100k","500k"].contains(worldQuality) { return "世界提示词或质量档位无效" }
        default: return "此服务不支持当前生成类型"
        }
        if let task, task.provider != provider || task.mode != mode { return "任务与当前服务不匹配，请新建任务" }
        return nil
    }
}

/// Submission route is captured before I/O. It contains no account or key.
public struct CanvasCloudServiceIdentity: Codable, Equatable {
    public let baseURL: String
    public let submissionPath: String
    public let statusPrefix: String?
    public init(baseURL: String, submissionPath: String, statusPrefix: String?) {
        self.baseURL = baseURL; self.submissionPath = submissionPath; self.statusPrefix = statusPrefix
    }
    public init(provider: CanvasCloudConfiguration.Provider, mode: CanvasCloudConfiguration.Mode) {
        switch provider {
        case .elevenLabs:
            baseURL = "https://api.elevenlabs.io/v1/"
            submissionPath = mode == .sound ? "sound-generation?output_format=mp3_44100_128"
                : "music?output_format=mp3_44100_128"
            statusPrefix = nil
        case .miniMax:
            baseURL = "https://api.minimax.io/v1/"
            submissionPath = "music_generation"; statusPrefix = nil
        case .tripo:
            baseURL = "https://openapi.tripo3d.com/v3/"
            switch mode {
            case .image3D: submissionPath = "generation/image-to-model"
            case .rig: submissionPath = "animations/rig"
            case .animate: submissionPath = "animations/retarget"
            default: submissionPath = "generation/text-to-model"
            }
            statusPrefix = "tasks/"
        case .worldLabs:
            baseURL = "https://api.worldlabs.ai/marble/v1/"
            submissionPath = "worlds:generate"; statusPrefix = "operations/"
        }
    }
}

/// A rig check is a separate remote operation, never the final model task.
public struct CanvasCloudRigCheck: Codable, Equatable {
    public enum State: String, Codable { case submitting, pending, complete }
    public let sourceTaskID: String
    public let service: CanvasCloudServiceIdentity
    public var id: String?
    public var state: State
    public var riggable: Bool?
    public var rigType: String?
    public init(sourceTaskID: String, service: CanvasCloudServiceIdentity) {
        self.sourceTaskID = sourceTaskID; self.service = service; state = .submitting
    }
}

/// IDs and public processing state only. Credentials never enter graph JSON.
public struct CanvasCloudTask: Codable, Equatable {
    public enum State: String, Codable { case submitting, pending, complete, failed, unknown }
    public var provider: CanvasCloudConfiguration.Provider
    public var mode: CanvasCloudConfiguration.Mode
    public var id: String?
    public var state: State
    public var createdAt = Date()
    /// Missing fields in legacy records stay unknown.
    public var model: String?
    public var service: CanvasCloudServiceIdentity?
    public var receiptID: UUID?
    public var rigCheck: CanvasCloudRigCheck?
    /// Persisted before the final submission. A crash at this boundary is
    /// unknown, even if the preceding rig check is recoverable.
    public var submissionStarted: Bool?
    public var canResumeRigCheck: Bool {
        state != .failed && mode == .rig && id == nil && submissionStarted == false &&
            ((rigCheck?.state == .complete && rigCheck?.riggable == true &&
              ["biped", "quadruped"].contains(rigCheck?.rigType ?? "")) ||
             (rigCheck?.state == .pending && rigCheck?.id != nil))
    }
    public static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 256 && id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || "-_".unicodeScalars.contains($0)
        }
    }
    public init(provider: CanvasCloudConfiguration.Provider, mode: CanvasCloudConfiguration.Mode,
                id: String? = nil, state: State = .submitting) {
        self.provider = provider; self.mode = mode; self.id = id; self.state = state
    }
    public init(configuration: CanvasCloudConfiguration, receiptID: UUID? = nil,
                id: String? = nil, state: State = .submitting) {
        provider = configuration.provider; mode = configuration.mode; self.id = id; self.state = state
        model = configuration.effectiveModel; service = configuration.serviceIdentity
        self.receiptID = receiptID
        if configuration.provider == .tripo && configuration.mode == .rig { submissionStarted = false }
    }
}

public struct CanvasCloudResourceMetadata: Codable, Equatable {
    public var provider: CanvasCloudConfiguration.Provider
    public var taskID: String?
    public var receiptID: UUID?
    public var metricScale: Double = 1
    public var groundOffset: Double = 0
    public var marbleCoordinates = false
    public init(provider: CanvasCloudConfiguration.Provider, taskID: String?) {
        self.provider = provider; self.taskID = taskID
    }
}

public enum CanvasCloudError: LocalizedError {
    case invalid(String), unauthorized, balance, remote, rejected, notSubmitted, unknownSubmission, expired, cancelled
    public var errorDescription: String? {
        switch self {
        case .invalid(let text): return text
        case .unauthorized: return "云服务密钥无效或权限不足"
        case .balance: return "云服务额度不足"
        case .remote: return "云服务返回失败，请到服务控制台查看任务"
        case .rejected: return "云服务明确拒绝了此次请求，请修正参数后重试"
        case .notSubmitted: return "提交前已取消，未开始云端生成"
        case .unknownSubmission: return "提交结果未知。为避免重复扣费，未自动重试；请先在服务控制台确认"
        case .expired: return "任务尚未完成，已保留任务 ID，可继续查询"
        case .cancelled: return "已停止本地等待；服务端任务可能仍在运行，可继续查询"
        }
    }
}

/// Per-request streaming bound, including error bodies. Redirected API requests
/// never forward credentials to a different host. Tests inject URLProtocol via
/// the configuration; production uses an ephemeral URLSession.
public final class CanvasCloudHTTP {
    public enum CancellationPolicy { case immediate, receiveSubmission }
    public let configuration: URLSessionConfiguration
    #if DEBUG
    var didReceiveDataForTest: ((Int) -> Void)?
    #endif
    public init(configuration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
    }
    public func send(_ request: URLRequest, limit: Int,
                     cancellation: CancellationPolicy = .immediate,
                     acceptedResponse: ((Data, HTTPURLResponse) -> Bool)? = nil) async throws -> (Data, HTTPURLResponse) {
        guard limit > 0, limit <= 150 * 1024 * 1024, request.timeoutInterval.isFinite,
              request.timeoutInterval > 0, request.timeoutInterval <= 300 else {
            throw CanvasCloudError.invalid("响应预算或等待时限无效")
        }
        let transfer = Transfer(configuration: configuration, request: request, limit: limit,
                                cancellation: cancellation, acceptedResponse: acceptedResponse)
        #if DEBUG
        transfer.dataObserver = didReceiveDataForTest
        #endif
        let result: (Data, HTTPURLResponse) = try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { transfer.start($0) }
        }, onCancel: { transfer.cancel() })
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        let key = request.value(forHTTPHeaderField: "xi-api-key") ?? request.value(forHTTPHeaderField: "WLT-Api-Key")
            ?? authorization.map { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : $0 }
        if let key, !key.isEmpty {
            guard result.0.range(of: Data(key.utf8)) == nil else { throw CanvasCloudError.remote }
            guard !result.1.allHeaderFields.contains(where: {
                String(describing: $0.key).contains(key) || String(describing: $0.value).contains(key)
            }) else { throw CanvasCloudError.remote }
            if let root = try? JSONDecoder().decode(JSONValue.self, from: result.0),
               ModelSecretRedaction.contains(root, secret: key) { throw CanvasCloudError.remote }
            if let object = CanvasCloudClient.responseObject(result.0),
               let encoded = try? JSONSerialization.data(withJSONObject: object),
               let root = try? JSONDecoder().decode(JSONValue.self, from: encoded),
               ModelSecretRedaction.contains(root, secret: key) { throw CanvasCloudError.remote }
        }
        return result
    }
    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let configuration: URLSessionConfiguration, request: URLRequest, limit: Int
        let cancellation: CancellationPolicy
        let acceptedResponse: ((Data, HTTPURLResponse) -> Bool)?
        #if DEBUG
        var dataObserver: ((Int) -> Void)?
        #endif
        private let lock = NSLock()
        private var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
        private var session: URLSession?
        private var task: URLSessionDataTask?
        private var bytes = Data()
        private var response: HTTPURLResponse?
        private var finished = false
        private var stopped = false
        private var deadline: DispatchWorkItem?
        init(configuration: URLSessionConfiguration, request: URLRequest, limit: Int,
             cancellation: CancellationPolicy, acceptedResponse: ((Data, HTTPURLResponse) -> Bool)?) {
            self.configuration = configuration; self.request = request; self.limit = limit
            self.cancellation = cancellation; self.acceptedResponse = acceptedResponse
        }
        func start(_ continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) {
            lock.lock()
            if stopped { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
            self.continuation = continuation
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            self.session = session; let task = session.dataTask(with: request); self.task = task
            let deadline = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock(); let task = self.task; self.lock.unlock()
                task?.cancel()
            }
            self.deadline = deadline
            DispatchQueue.global().asyncAfter(deadline: .now() + request.timeoutInterval, execute: deadline)
            task.resume(); lock.unlock()
        }
        func cancel() {
            lock.lock(); stopped = true
            let task = cancellation == .immediate ? task : nil
            lock.unlock(); task?.cancel()
        }
        func finish(_ result: Result<(Data, HTTPURLResponse), Error>) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true; let continuation = continuation; self.continuation = nil
            deadline?.cancel(); deadline = nil
            let session = session; self.session = nil
            lock.unlock(); continuation?.resume(with: result); session?.invalidateAndCancel()
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let response = response as? HTTPURLResponse, response.expectedContentLength <= Int64(limit) else {
                completionHandler(.cancel); finish(.failure(CanvasCloudError.invalid("云端响应超过大小限制"))); return
            }
            self.response = response; completionHandler(.allow)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard bytes.count <= limit - data.count else {
                bytes.append(contentsOf: data.prefix(max(0, limit - bytes.count)))
                if let response, cancellation == .receiveSubmission,
                   acceptedResponse?(bytes, response) == true {
                    dataTask.cancel(); finish(.success((bytes, response))); return
                }
                dataTask.cancel(); finish(.failure(CanvasCloudError.invalid("云端响应超过大小限制"))); return
            }
            bytes.append(data)
            #if DEBUG
            dataObserver?(bytes.count)
            #endif
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            let authenticated = request.value(forHTTPHeaderField: "Authorization") != nil
                || request.value(forHTTPHeaderField: "xi-api-key") != nil || request.value(forHTTPHeaderField: "WLT-Api-Key") != nil
            guard let url = newRequest.url, CanvasCloudClient.allowedDownloadURL(url),
                  !authenticated || ModelAPIEndpoint.origin(url.absoluteString) == request.url.flatMap({ ModelAPIEndpoint.origin($0.absoluteString) }) else {
                completionHandler(nil); finish(.failure(CanvasCloudError.invalid("云服务重定向被拒绝"))); return
            }
            completionHandler(newRequest)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                if let response, cancellation == .receiveSubmission,
                   acceptedResponse?(bytes, response) == true { finish(.success((bytes, response))) }
                else { finish(.failure(error)) }
            }
            else if let response { finish(.success((bytes, response))) }
            else { finish(.failure(CanvasCloudError.remote)) }
        }
    }
}

public final class CanvasCloudClient {
    public struct Result {
        public var data: Data
        public var fileExtension: String
        public var metadata: CanvasCloudResourceMetadata
        public init(data:Data,fileExtension:String,metadata:CanvasCloudResourceMetadata) {
            self.data=data;self.fileExtension=fileExtension;self.metadata=metadata
        }
    }
    public let http: CanvasCloudHTTP
    public init(http: CanvasCloudHTTP = .init()) { self.http = http }
    public static func allowedDownloadURL(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") || host.contains(":") { return false }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 {
            if octets[0] == 0 || octets[0] == 10 || octets[0] == 127 || octets[0] >= 224
                || (octets[0] == 169 && octets[1] == 254) || (octets[0] == 192 && octets[1] == 168)
                || (octets[0] == 172 && (16...31).contains(octets[1])) { return false }
        }
        return true
    }
    private func request(_ provider: CanvasCloudConfiguration.Provider, path: String,
                         key: String, body: [String: Any]? = nil,
                         service: CanvasCloudServiceIdentity? = nil) throws -> URLRequest {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              key.utf8.count <= 4096, !key.contains("\r"), !key.contains("\n") else { throw CanvasCloudError.unauthorized }
        let base: String, header: String, value: String
        switch provider {
        case .elevenLabs: base = "https://api.elevenlabs.io/v1/"; header = "xi-api-key"; value = key
        case .miniMax: base = "https://api.minimax.io/v1/"; header = "Authorization"; value = "Bearer \(key)"
        case .tripo, .worldLabs: throw CanvasCloudError.invalid("此云生成服务已停用")
        }
        // Persisted routes may use an older API version, but always the same
        // provider origin. A changed global default cannot redirect an old task.
        let origin = service?.baseURL ?? base
        guard let oldURL = URL(string: origin), let currentURL = URL(string: base),
              oldURL.scheme == "https", oldURL.host == currentURL.host, oldURL.port == currentURL.port,
              oldURL.user == nil, oldURL.password == nil, oldURL.query == nil, oldURL.fragment == nil,
              origin.hasSuffix("/"), !oldURL.path.contains(".."),
              !path.hasPrefix("/"), !path.contains(".."),
              let url = URL(string: origin + path), url.host == currentURL.host else {
            throw CanvasCloudError.invalid("保存的云服务身份无效")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 300)
        request.setValue(value, forHTTPHeaderField: header)
        if let body {
            request.httpMethod = "POST"; request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }
    private func checkedSubmission(_ response: HTTPURLResponse) throws {
        if response.statusCode == 401 || response.statusCode == 403 { throw CanvasCloudError.unauthorized }
        if response.statusCode == 402 { throw CanvasCloudError.balance }
        if (400...499).contains(response.statusCode) { throw CanvasCloudError.rejected }
        guard (200...299).contains(response.statusCode) else { throw CanvasCloudError.unknownSubmission }
    }
    /// Only a complete first JSON object can carry an accepted receipt. A
    /// truncated object is unknown; malformed bytes after it cannot erase its ID.
    static func responseObject(_ data: Data) -> [String: Any]? {
        let bytes = [UInt8](data)
        guard let start = bytes.firstIndex(where: { ![9, 10, 13, 32].contains($0) }),
              bytes[start] == 123 else { return nil }
        var depth = 0, quoted = false, escaped = false
        for index in start..<bytes.count {
            let byte = bytes[index]
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
                continue
            }
            if byte == 34 { quoted = true }
            else if byte == 123 || byte == 91 { depth += 1 }
            else if byte == 125 || byte == 93 {
                depth -= 1
                if depth == 0 {
                    return (try? JSONSerialization.jsonObject(with: Data(bytes[start...index]))) as? [String: Any]
                }
            }
        }
        return nil
    }
    public func audio(_ config: CanvasCloudConfiguration, key: String) async throws -> Result {
        guard config.isAvailable else { throw CanvasCloudError.invalid("此云生成类型已停用") }
        if let error = config.validationError { throw CanvasCloudError.invalid(error) }
        guard config.task == nil else { throw CanvasCloudError.invalid("已有任务，请先取回结果或明确新建任务") }
        guard config.provider == .elevenLabs || config.provider == .miniMax else { throw CanvasCloudError.invalid("请选择音频服务") }
        do { return try await audioResponse(config, key: key) }
        catch is CancellationError { throw CanvasCloudError.notSubmitted }
        catch let error as CanvasCloudError {
            switch error {
            case .unauthorized, .balance, .rejected, .notSubmitted: throw error
            default: throw CanvasCloudError.unknownSubmission
            }
        } catch { throw CanvasCloudError.unknownSubmission }
    }
    private func audioResponse(_ config: CanvasCloudConfiguration, key: String) async throws -> Result {
        if config.provider == .elevenLabs {
            let sound = config.mode == .sound
            let body: [String: Any] = sound
                ? ["text":config.prompt,"duration_seconds":config.duration,"loop":false,"prompt_influence":0.3,
                   "model_id":config.model.isEmpty ? "eleven_text_to_sound_v2" : config.model]
                : ["prompt":config.prompt,"music_length_ms":Int(config.duration * 1000),"force_instrumental":config.instrumental,
                   "model_id":config.model.isEmpty ? "music_v1" : config.model]
            let route = sound ? "sound-generation?output_format=mp3_44100_128" : "music?output_format=mp3_44100_128"
            let (data,response) = try await http.send(request(.elevenLabs, path: route, key: key, body: body),
                limit: 64 * 1024 * 1024, cancellation: .receiveSubmission)
            try checkedSubmission(response)
            guard data.count > 16, !(response.value(forHTTPHeaderField:"Content-Type") ?? "").lowercased().contains("json") else { throw CanvasCloudError.remote }
            return Result(data: data, fileExtension: "mp3",
                metadata: .init(provider: .elevenLabs, taskID: response.value(forHTTPHeaderField:"song-id")))
        }
        let body: [String: Any] = ["model":config.model.isEmpty ? "music-2.6" : config.model,
            "prompt":config.prompt,"lyrics":config.lyrics,"is_instrumental":config.instrumental,
            "stream":false,"output_format":"hex",
            "audio_setting":["sample_rate":44100,"bitrate":128000,"format":"mp3"]]
        let (data,response) = try await http.send(request(.miniMax,path:"music_generation",key:key,body:body),
            limit:128 * 1024 * 1024, cancellation: .receiveSubmission)
        try checkedSubmission(response)
        guard let object = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let base = object["base_resp"] as? [String:Any], let code = base["status_code"] as? Int else { throw CanvasCloudError.remote }
        if code == 1004 || code == 2049 { throw CanvasCloudError.unauthorized }
        if code == 1008 { throw CanvasCloudError.balance }
        guard code == 0 else { throw CanvasCloudError.rejected }
        guard let output = object["data"] as? [String:Any], output["status"] as? Int == 2,
              let hex = output["audio"] as? String, hex.count > 32, hex.count.isMultiple(of:2),
              hex.utf8.count <= 128 * 1024 * 1024 else { throw CanvasCloudError.remote }
        let bytes = Array(hex.utf8); var audio = Data(); audio.reserveCapacity(bytes.count / 2)
        func digit(_ byte: UInt8) -> UInt8? {
            switch byte { case 48...57:return byte-48; case 65...70:return byte-55; case 97...102:return byte-87; default:return nil }
        }
        for index in stride(from:0,to:bytes.count,by:2) {
            guard let a=digit(bytes[index]),let b=digit(bytes[index+1]) else { throw CanvasCloudError.remote }
            audio.append(a * 16 + b)
        }
        return Result(data:audio,fileExtension:"mp3",metadata:.init(provider:.miniMax,taskID:nil))
    }
}
