import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The official standalone CLI has a different wire protocol from the npm
/// release. Keep its media staging and task envelopes out of the legacy parser.
enum ByteArtistNativeWorkflow {
    static func version(_ output: ToolProcess.Output) throws -> String {
        let wire = try result(output)
        guard let version = wire["cliVersion"]?.stringValue, version == "1.0.0",
              wire["managed"]?.boolValue != nil else {
            throw GenerationAdapterError.invalidConfiguration("需要已适配的 ByteArtist 原生 CLI 1.0.0。")
        }
        return version
    }

    static func result(_ output: ToolProcess.Output) throws -> JSONValue {
        guard output.status == 0, !output.stopped, !output.truncated else {
            throw error(output) ?? .invalidResponse
        }
        return try GenerationWire.decode(output.stdout)
    }

    static func error(_ output: ToolProcess.Output) -> GenerationAdapterError? {
        for line in output.stderr.split(separator: "\n").reversed() {
            guard let raw = try? GenerationWire.decode(String(line)),
                  let code = raw["code"]?.stringValue, code.count <= 64, code.hasPrefix("CLI_"),
                  code.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) || $0 == 95 }) else { continue }
            if code.hasPrefix("CLI_AUTH_") { return .authenticationRequired }
            return .commandFailed(code: code, phase: nil)
        }
        return nil
    }

    struct ActiveCredential {
        let fingerprint: String
        let email: String?
        let userName: String?
    }

    private static func identityField(_ value: JSONValue?) -> String? {
        guard let text = value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    static func activeCredential(_ output: ToolProcess.Output) throws -> ActiveCredential {
        let value = try result(output)
        guard value["platform"] == "ba", let rows = value["credentials"]?.arrayValue else {
            throw GenerationAdapterError.invalidResponse
        }
        let active = rows.filter { $0["active"] == true }
        // Prefer the account email when available, so a new key for the same
        // account can still resume the task. Never persist account PII or keys.
        guard active.count == 1, let id = active[0]["id"]?.stringValue, !id.isEmpty else {
            throw GenerationAdapterError.authenticationRequired
        }
        let user = active[0]["user"]
        let email = identityField(user?["email"])?.lowercased()
        return .init(fingerprint: GenerationWire.revision("ba:" + (email ?? id)),
                     email: email, userName: identityField(user?["user_name"]))
    }

    static func verifyUser(_ output: ToolProcess.Output, credential: ActiveCredential) throws {
        let value = try result(output)
        guard value["code"] == .number(0), let user = value["data"], user.objectValue != nil else {
            throw GenerationAdapterError.authenticationRequired
        }
        // The CLI deliberately exposes an account summary, not the API's user_id.
        let remoteEmail = identityField(user["email"])?.lowercased()
        if let email = credential.email {
            guard remoteEmail == email else { throw GenerationAdapterError.authenticationRequired }
        } else {
            guard remoteEmail == nil, let name = credential.userName, identityField(user["user_name"]) == name else {
                throw GenerationAdapterError.authenticationRequired
            }
        }
    }

    static func inputSchema(_ reference: String) throws -> JSONValue {
        let raw = try ByteArtistGenerationAdapter.schema(reference, heading: "Input Schema")
        guard var schema = raw.objectValue, var properties = raw["properties"]?.objectValue else { return raw }
        for slot in ByteArtistContract.slots(reference) where slot.format == "select" {
            let key = properties[slot.name] == nil ? slot.key : slot.name
            guard var rule = properties[key]?.objectValue, rule["enum"]?.arrayValue?.isEmpty == true,
                  let fallback = rule["default"], let type = rule["type"]?.stringValue,
                  GenerationSchema.matches(fallback, type: type) else { continue }
            // Some live Select slots expose only a typed server default. The
            // empty list is not permission to send user-invented options.
            rule["enum"] = .array([fallback])
            properties[key] = .object(rule)
        }
        schema["properties"] = .object(properties)
        return .object(schema)
    }

    static func readReference(_ file: URL, within directory: URL) throws -> String {
        let resolved = file.resolvingSymlinksInPath()
        let parent = directory.resolvingSymlinksInPath()
        let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard resolved.path.hasPrefix(parent.path + "/"), values.isRegularFile == true,
              let size = values.fileSize, (1...1_048_576).contains(size) else {
            throw GenerationAdapterError.invalidResponse
        }
        let handle = try FileHandle(forReadingFrom: resolved)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 1_048_577), data.count <= 1_048_576,
              let content = String(data: data, encoding: .utf8) else { throw GenerationAdapterError.invalidResponse }
        return content
    }

    static func capability(context: GenerationProviderContext, id: String, reference: String, path: String) throws -> GenerationCapability {
        guard reference.contains("\n- Workflow ID: `\(id)`\n") else { throw GenerationAdapterError.invalidResponse }
        let input = try inputSchema(reference)
        let output = try ByteArtistGenerationAdapter.schema(reference, heading: "Output Schema")
        guard let properties = input["properties"]?.objectValue,
              let outputs = output["properties"]?.objectValue else {
            throw GenerationAdapterError.unsupportedSchema("BA 工作流没有可验证的输入或输出定义。")
        }
        let bindings = ByteArtistContract.slots(reference, output: true).compactMap { slot -> GenerationOutputBinding? in
            guard let kind = GenerationArtifactKind(rawValue: slot.format),
                  [.image, .video, .audio].contains(kind),
                  let name = [slot.name, slot.key].first(where: { outputs[$0] != nil }) else { return nil }
            return .init(name: name, kind: kind, path: [.key(name)])
        }
        guard !bindings.isEmpty else {
            throw GenerationAdapterError.unsupportedSchema("BA 工作流未声明可识别的媒体产物。")
        }
        let title = reference.split(separator: "\n").first.map { String($0.dropFirst(2)) } ?? id
        let description = reference.split(separator: "\n").first { $0.hasPrefix("- Description: ") }
            .map { String($0.dropFirst("- Description: ".count)) } ?? ""
        let firstKind = bindings.first?.kind ?? .data
        let kinds = Set(bindings.map(\.kind)).map(\.rawValue).sorted()
        let mediaNames = Set(ByteArtistContract.slots(reference).filter { uploadType($0.format) != nil || $0.format == "multi_upload" }
            .flatMap { [$0.name, $0.key] }).intersection(properties.keys)
        return GenerationCapability(context: context, id: id, title: title, revision: GenerationWire.revision(reference),
            kind: firstKind, inputSchema: input, outputBindings: bindings,
            metadata: ["cliEdition": "native", "reference": .string(reference), "description": .string(description),
                       "outputKinds": .array(kinds.map { .string($0) }),
                       "mediaFields": .array(mediaNames.sorted().map { .string($0) })], referencePath: path)
    }

    struct Media: Hashable {
        let source: String
        let kind: String
        let localPath: String?
        let uri: String?
    }

    /// Canvas keeps attachment bytes in opaque .bin files. The upload CLI
    /// classifies local files by extension, even when an image hint is passed.
    static func imageUploadLease(_ media: Media) throws -> CanvasMediaFileLease? {
        guard media.kind == "image", let local = media.localPath else { return nil }
        let url = URL(fileURLWithPath: local)
        guard url.pathExtension.lowercased() == "bin" else { return nil }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let image = CGImageSourceCreateWithURL(url as CFURL, options),
              let type = CGImageSourceGetType(image),
              let extensionName = UTType(type as String)?.preferredFilenameExtension,
              CGImageSourceGetCount(image) > 0 else {
            throw GenerationAdapterError.invalidInput("无法识别 BA 参考图的文件格式，请重新添加原图。")
        }
        return try CanvasMediaFileLease(source: url, name: "image.\(extensionName)")
    }

    static func uploadType(_ format: String) -> String? {
        switch format {
        case "image_upload": return "image"
        case "video_upload": return "video"
        case "audio_upload": return "audio"
        default: return nil
        }
    }

    private static func isResourceURI(_ uri: String, kind: String) -> Bool {
        guard let components = URLComponents(string: uri), components.scheme == "uri",
              components.host == "ba_resource", components.user == nil, components.password == nil,
              components.port == nil, components.path.isEmpty, components.fragment == nil,
              let pairs = components.queryItems, pairs.count == 2,
              pairs.first(where: { $0.name == "store_id" })?.value?.isEmpty == false,
              pairs.first(where: { $0.name == "resource_type" })?.value == kind else { return false }
        return true
    }

    static func media(_ raw: JSONValue, kind: String) throws -> Media {
        guard ["image", "video", "audio"].contains(kind), let source = raw.stringValue, !source.isEmpty,
              !source.contains("\0"), source.utf8.count <= 8192 else {
            throw GenerationAdapterError.invalidInput("BA 素材需为有效的文件、HTTPS 地址或 BA 资源 URI。")
        }
        if isResourceURI(source, kind: kind) { return .init(source: source, kind: kind, localPath: nil, uri: source) }
        if let url = GenerationWire.mediaURL(source), url.scheme == "https" {
            return .init(source: source, kind: kind, localPath: nil, uri: nil)
        }
        let local = URL(string: source).flatMap { $0.isFileURL ? $0.path : nil } ?? source
        guard local.hasPrefix("/") else {
            throw GenerationAdapterError.invalidInput("BA 素材需要本地绝对路径、HTTPS 地址或类型匹配的资源 URI。")
        }
        return .init(source: local, kind: kind, localPath: local, uri: nil)
    }

    private static func transform(_ values: inout [String: JSONValue], reference: String,
                                  map: (Media) throws -> String) throws {
        for slot in ByteArtistContract.slots(reference) where uploadType(slot.format) != nil || slot.format == "multi_upload" {
            let key = values[slot.name] != nil ? slot.name : slot.key
            guard let raw = values[key], raw != .null else { continue }
            if let kind = uploadType(slot.format) {
                values[key] = .string(try map(media(raw, kind: kind)))
            } else {
                let array = raw.arrayValue ?? raw.stringValue.flatMap { (try? GenerationWire.decode($0))?.arrayValue }
                guard let array, array.count <= 32 else {
                    throw GenerationAdapterError.invalidInput("BA 多素材需要包含类型和素材值的 JSON 数组。")
                }
                let converted: [JSONValue] = try array.map { entry in
                    guard var object = entry.objectValue, let kind = object["type"]?.stringValue,
                          let value = object["value"], Set(object.keys).isSubset(of: ["type", "value", "path"]) else {
                        throw GenerationAdapterError.invalidInput("BA 多素材格式应为 {type, value, path?}。")
                    }
                    object["value"] = .string(try map(media(value, kind: kind)))
                    if let path = object["path"], path != .null { object["path"] = .string(try map(media(path, kind: kind))) }
                    return .object(object)
                }
                values[key] = raw.stringValue == nil ? .array(converted) : .string(try JSONValue.array(converted).encodedText())
            }
        }
    }

    static func media(in input: [String: JSONValue], reference: String) throws -> [Media] {
        var values = input
        var uploads: [Media] = []
        try transform(&values, reference: reference) { item in uploads.append(item); return item.source }
        guard Set(uploads).count <= 32 else { throw GenerationAdapterError.invalidInput("BA 单次最多上传 32 份素材。") }
        return uploads
    }

    static func replaceMedia(in values: inout [String: JSONValue], reference: String, staged: [Media: String]) throws {
        try transform(&values, reference: reference) { item in
            guard let uri = staged[item] else { throw GenerationAdapterError.invalidResponse }
            return uri
        }
    }

    static func uploadedURI(_ raw: JSONValue, kind: String) throws -> String {
        guard let ids = raw["store_ids"]?.arrayValue, ids.count == 1,
              let id = ids[0].stringValue, !id.isEmpty,
              let uris = raw["uris"]?.arrayValue, uris.count == 1, let uri = uris[0].stringValue,
              isResourceURI(uri, kind: kind),
              URLComponents(string: uri)?.queryItems?.first(where: { $0.name == "store_id" })?.value == id else {
            throw GenerationAdapterError.invalidResponse
        }
        return uri
    }

    static func submission(_ output: ToolProcess.Output, capability: GenerationCapability,
                           credential: String, idKey: String = "task_id") throws -> GenerationSubmission {
        if let value = try? GenerationWire.decode(output.stdout), value["code"] == .number(0),
           let id = try? GenerationWire.identifier(value["data"]?[idKey]) {
            let handle = try GenerationTaskHandle(context: capability.context, taskID: id,
                capabilityID: capability.id, capabilityRevision: capability.revision, kind: capability.kind,
                outputBindings: capability.outputBindings, cliVersion: "1.0.0",
                byteArtistEdition: .native, byteArtistCredential: credential)
            let interrupted = output.status != 0 || output.stopped || output.truncated
            return .init(task: handle, needsQuery: interrupted,
                         detail: interrupted ? "已保存任务 ID；可继续查询原任务。" : nil)
        }
        if let error = error(output), !output.stopped, !output.truncated {
            switch error {
            case .authenticationRequired: throw error
            case .commandFailed(let code, _) where ["CLI_INPUT_INVALID", "CLI_INPUT_LIMIT_BLOCKED",
                    "CLI_PRECONDITION_FAILED", "CLI_RESOURCE_NOT_FOUND"].contains(code): throw error
            default: break
            }
        }
        throw GenerationAdapterError.submissionUnknown(.byteartist)
    }

    static func observe(_ output: ToolProcess.Output, task: GenerationTaskHandle) throws -> GenerationObservation {
        let raw = try result(output)
        guard var object = raw.objectValue else { throw GenerationAdapterError.invalidResponse }
        let requestID = raw["request_id"]?.stringValue
        let logID = raw["log_id"]?.stringValue
        func observation(_ state: GenerationStatus, _ status: String, _ stage: String,
                         artifacts: [GenerationArtifact] = [], result: JSONValue? = nil,
                         detail: String? = nil) -> GenerationObservation {
            .init(task: task, status: state, rawStatus: status, artifacts: artifacts, rawOutput: result, detail: detail,
                  diagnostic: .init(stage: stage, rawStatus: status, requestID: requestID, logID: logID, message: detail))
        }
        // Pending and failed tasks retain the envelope. Finished tasks are
        // the output object verbatim, including a legitimate empty object.
        if case .number = raw["code"], let server = raw["data"]?.objectValue {
            guard raw["code"] == .number(0), let status = server["status"]?.stringValue,
                  try GenerationWire.identifier(server["id"]) == task.taskID else {
                throw GenerationAdapterError.invalidResponse
            }
            switch status {
            case "waiting": return observation(.queued(ahead: nil), status, "queued")
            case "running": return observation(.running, status, "running")
            case "failed", "canceled", "timeout": return observation(.failed, status, "failed", detail: "BA 工作流执行失败或结束。")
            default: return observation(.unknown(status), status, "unknown")
            }
        }
        object.removeValue(forKey: "log_id")
        let results = JSONValue.object(object)
        let bindings = task.outputBindings.filter { $0.kind == task.kind }
        func matchedArtifacts(_ binding: GenerationOutputBinding) -> [GenerationArtifact] {
            let direct = GenerationWire.artifacts(results, bindings: [binding])
            if !direct.isEmpty { return direct }
            let each = GenerationOutputBinding(name: binding.name, kind: binding.kind, path: binding.path + [.each])
            return GenerationWire.artifacts(results, bindings: [each])
        }
        var artifacts = bindings.flatMap(matchedArtifacts)
        // The live BA endpoint can return a singular image field for a
        // workflow declaring its plural form. Keep exact and manual bindings
        // authoritative; only recognize the known, unambiguous image pair.
        if artifacts.isEmpty, bindings.count == 1, let binding = bindings.first,
           binding.kind == .image, binding.path == [.key(binding.name)],
           object.count == 1, object[binding.name] == nil {
            let alias = binding.name == "images" ? "image" : binding.name == "image" ? "images" : nil
            if let alias, object[alias] != nil {
                let compatible = GenerationOutputBinding(name: binding.name, kind: .image, path: [.key(alias)])
                artifacts = matchedArtifacts(compatible)
            }
        }
        if artifacts.isEmpty {
            return observation(.outputMismatch, "finished", object.isEmpty ? "empty-output" : "awaiting-output",
                               result: results, detail: "BA 已完成，请确认产物字段或取回原任务。")
        }
        return observation(.succeeded, "finished", "downloading", artifacts: artifacts, result: results)
    }
}
