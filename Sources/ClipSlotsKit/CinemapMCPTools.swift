import Foundation

/// The external Agent supplies reasoning. Commands are executed by the live
/// Cinemap editor, using its own object tools and save path.
public final class CinemapMCPTools: AgentToolExecuting {
    private let directory: URL
    private let readOnly: Bool

    public init(dataRoot: URL = ClipSlotsPaths.dataRoot, readOnly: Bool = false) {
        directory = dataRoot.appendingPathComponent("cinemap-original", isDirectory: true)
        self.readOnly = readOnly
    }

    public func specs() -> [AgentToolSpec] {
        let string: JSONValue = ["type": "string", "minLength": 1, "maxLength": 200]
        func spec(_ name: String, _ description: String, _ properties: JSONValue,
                  _ required: [String] = []) -> AgentToolSpec {
            .init(name: name, description: description, parameters: [
                "type": "object", "properties": properties,
                "required": .array(required.map(JSONValue.string)), "additionalProperties": false
            ], originLabel: "Cinemap")
        }
        var result = [
            spec("cinemap_context", "Read the live local Cinemap editor connection, selected world, and model availability. External agents use their own reasoning; no provider key is required for scene tools.", [:]),
            spec("cinemap_projects", "List local Cinemap worlds with IDs and revisions. These are 3D worlds, not Canvas node graphs.", [:]),
            spec("cinemap_assets", "Search recovered local procedural kinds, presets, and mesh assets by name. Use returned refs in scene tools. This does not generate new meshes.",
                 ["query": string], ["query"]),
            spec("cinemap_tools", "Read host-reviewed parameter schemas for local tools actually loaded in the open editor. This is an audited subset, not the complete original server tool API. Inspect these schemas before choosing an action.",
                 ["scene_id": string], ["scene_id"]),
            spec("cinemap_operation", "Read a prior operation by operation_id. If a write timed out or its outcome is unknown, query this instead of submitting a new operation.",
                 ["operation_id": string], ["operation_id"])
        ]
        if !readOnly {
            result += [
                spec("cinemap_create", "Create and open a local Cinemap world. Reuse operation_id after an uncertain response; creation is not proof of scene construction.",
                     ["operation_id": string, "name": string], ["operation_id", "name"]),
                spec("cinemap_open", "Open an existing world in the visible Cinemap editor. The normal editor saves the outgoing world before navigation.",
                     ["operation_id": string, "scene_id": string], ["operation_id", "scene_id"]),
                spec("cinemap_execute", "Execute one actual Cinemap scene tool, then save using the editor's original save path. First call cinemap_tools and follow its schema. Use returned object IDs for later edits. No arbitrary JavaScript, shell, network calls, or model generation. Reuse operation_id after a timeout; success requires an execution receipt and save confirmation.",
                     ["operation_id": string, "scene_id": string, "tool": string,
                      "arguments": ["type": "object"]], ["operation_id", "scene_id", "tool", "arguments"]),
                spec("cinemap_save", "Save the currently open world and return its persisted revision. Does not infer success from a UI message.",
                     ["operation_id": string, "scene_id": string], ["operation_id", "scene_id"]),
                spec("cinemap_frame", "Frame the live editor camera on a known position [x,y,z] in metres so the user can see the result; save that view using the original editor. Obtain positions from execution receipts.",
                     ["operation_id": string, "scene_id": string,
                      "center": ["type": "array", "items": ["type": "number"], "minItems": 3, "maxItems": 3],
                      "distance": ["type": "number", "minimum": 3, "maximum": 1000]],
                     ["operation_id", "scene_id", "center", "distance"])
            ]
        }
        return result
    }

    public func execute(call: AgentToolCall) async -> AgentToolResult {
        guard let spec = specs().first(where: { $0.name == call.name }) else {
            return .failure("当前 Cinemap MCP 未启用该工具。", code: "TOOL_NOT_ENABLED")
        }
        do {
            let arguments = try JSONValue.decode(jsonText: call.argumentsJSON)
            guard arguments.objectValue != nil, call.argumentsJSON.utf8.count <= 256_000 else {
                return .failure("Cinemap 参数必须为不超过 256 KB 的 JSON 对象。", code: "INVALID_ARGUMENTS")
            }
            do { try GenerationSchema.validate(arguments, schema: spec.parameters) }
            catch { return .failure("Cinemap 参数不符合该工具的输入规范。", code: "INVALID_ARGUMENTS") }
            let descriptor = directory.appendingPathComponent("agent-bridge.json")
            let metadata = try descriptor.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey])
            guard metadata.isSymbolicLink != true, (metadata.fileSize ?? 0) <= 8192 else {
                throw BridgeError.invalidDescriptor
            }
            let bytes = try Data(contentsOf: descriptor)
            let connection = try JSONDecoder().decode(Connection.self, from: bytes)
            guard let base = URLComponents(string: connection.origin),
                  base.scheme == "http", base.host == "127.0.0.1",
                  let port = base.port, (1024...65535).contains(port),
                  base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
                  base.path.isEmpty || base.path == "/",
                  connection.token.count >= 32, connection.token.count <= 256,
                  let url = URL(string: connection.origin)?.appendingPathComponent("api/local-agent/call") else {
                throw BridgeError.invalidDescriptor
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 65
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer " + connection.token, forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONEncoder().encode(JSONValue.object([
                "name": .string(call.name), "arguments": arguments
            ]))
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 65
            configuration.timeoutIntervalForResource = 70
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, data.count <= 2_000_000 else {
                throw BridgeError.invalidResponse
            }
            let value = try JSONDecoder().decode(JSONValue.self, from: data)
            let failed = !(200...299).contains(http.statusCode) || value["ok"]?.boolValue == false
            return .init(content: try value.encodedText(), isFailure: failed,
                         summary: failed ? "Cinemap 操作未完成" : "Cinemap 已返回真实执行状态")
        } catch let error as URLError where error.code == .timedOut {
            return .failure("等待 Cinemap 回执超时；操作结果未知。请使用同一个 operation_id 查询 cinemap_operation，勿另建请求重放。",
                            code: "OUTCOME_UNKNOWN")
        } catch {
            return .failure("未能连接本机 Cinemap。请先打开 ClipFlow 的 Cinemap 工作区；已有写入请按原 operation_id 查询，勿重复提交。",
                            code: "CINEMAP_UNAVAILABLE")
        }
    }

    private struct Connection: Decodable {
        let origin: String
        let token: String
    }
    private enum BridgeError: Error { case invalidDescriptor, invalidResponse }
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
