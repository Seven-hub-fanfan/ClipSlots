import Foundation

/// Namespaced IDs retain the CLI route when a node or submitted task is reopened.
public struct ByteArtistModelSelection: Equatable, Sendable {
    public let modelID: String
    public let kind: GenerationArtifactKind
    public let mode: String?
    public var id: String { "model:\(kind.rawValue):\(mode ?? "-"):\(modelID)" }

    public init?(id: String) {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == "model", let kind = GenerationArtifactKind(rawValue: parts[1]),
              Self.validToken(parts[3], allowDot: true),
              (kind == .image && parts[2] == "-") ||
                (kind == .video && Self.validToken(parts[2]) && parts[2] != "-") else { return nil }
        self.modelID = parts[3]; self.kind = kind; self.mode = parts[2] == "-" ? nil : parts[2]
    }

    private static func validToken(_ value: String, allowDot: Bool = false) -> Bool {
        !value.isEmpty && value.utf8.count <= 80 && !value.hasPrefix("-") && !value.hasPrefix(".") &&
            value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
                || (97...122).contains($0) || $0 == 45 || $0 == 95 || (allowDot && $0 == 46) }
    }

    var flag: String { "--" + kind.rawValue }
    public var modeTitle: String {
        switch mode {
        case nil: return "图片生成"
        case "x2v": return "自由创作"
        case "flf": return "首尾帧"
        case "i2v": return "图生视频"
        case "t2i2v": return "文字生视频"
        case "ev": return "视频续写"
        case "edit": return "视频编辑"
        case "r2v": return "主体参考"
        default: return mode ?? ""
        }
    }
    public var unavailableReason: String? {
        modelID == "seedance-2.5" ? "草稿与高清成片分两次提交，目前请在 ByteArtist 使用。" : nil
    }
}

public struct ByteArtistCloudCanvas: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let url: URL
}

enum ByteArtistNativeModel {
    static func catalog(_ raw: JSONValue, kind: GenerationArtifactKind) throws -> [ByteArtistWorkflowSummary] {
        guard raw["code"] == .number(0), let entries = raw["data"]?.arrayValue else {
            throw GenerationAdapterError.invalidResponse
        }
        var seen = Set<String>()
        return entries.flatMap { row -> [ByteArtistWorkflowSummary] in
            guard let id = try? GenerationWire.identifier(row["model_id"]) else { return [] }
            let variants = row["variants"]?.arrayValue ?? []
            let modes = kind == .image ? ["-"] : (row["types"] ?? row["modes"])?.arrayValue?.compactMap {
                $0.stringValue ?? $0["type"]?.stringValue
            } ?? []
            return modes.compactMap { mode in
                let key = "model:\(kind.rawValue):\(mode):\(id)"
                guard let selection = ByteArtistModelSelection(id: key), seen.insert(key).inserted else { return nil }
                let variant = variants.first { $0["type"]?.stringValue == mode }
                let name = row["name"]?.stringValue ?? variant?["name"]?.stringValue ?? id
                let description = row["description"]?.stringValue ?? variant?["description"]?.stringValue ?? ""
                return .init(id: key, title: name,
                             description: selection.unavailableReason ?? description)
            }
        }
    }

    static func cloudCanvases(_ raw: JSONValue) throws -> (rows: [ByteArtistCloudCanvas], total: Int) {
        guard raw["code"] == .number(0), let rows = raw["data"]?["rows"]?.arrayValue,
              let total = raw["data"]?["total_count"]?.intValue, total >= 0 else {
            throw GenerationAdapterError.invalidResponse
        }
        var seen = Set<String>()
        return (rows.compactMap { item in
            guard let id = try? GenerationWire.identifier(item["canvas_id"]),
                  let address = item["canvas_url"]?.stringValue, let url = GenerationWire.mediaURL(address),
                  url.scheme == "https", url.host?.lowercased() == "byteartist.bytedance.net", url.port == nil,
                  url.path.hasPrefix("/canvas/"), seen.insert(id).inserted else { return nil }
            return .init(id: id, name: item["name"]?.stringValue ?? id, url: url)
        }, total)
    }

    static func capability(_ selection: ByteArtistModelSelection, context: GenerationProviderContext,
                           reference: String, path: String, imageSize: JSONValue? = nil) throws -> GenerationCapability {
        if let reason = selection.unavailableReason { throw GenerationAdapterError.unsupportedSchema(reason) }
        guard reference.contains("\n> model_id: `\(selection.modelID)`"), reference.utf8.count <= 1_048_576 else {
            throw GenerationAdapterError.invalidResponse
        }
        let heading = selection.mode.map { "## Type: `\($0)`" } ?? "## Media: `image`"
        guard let start = reference.range(of: "\n\(heading)\n") else {
            throw GenerationAdapterError.unsupportedSchema("该模型当前未提供所选创作方式的输入合同。")
        }
        let body = reference[start.upperBound...].components(separatedBy: "\n## ").first ?? ""
        let schemas = body.components(separatedBy: "### Input Schema\n")
        guard schemas.count == 2, let start = schemas[1].range(of: "```json"),
              let end = schemas[1][start.upperBound...].range(of: "```") else {
            throw GenerationAdapterError.unsupportedSchema("此模式包含多份输入定义，暂请在 ByteArtist 内使用。")
        }
        let schema = try GenerationWire.decode(String(schemas[1][start.upperBound..<end.lowerBound]))
        guard let properties = schema["properties"]?.objectValue, !properties.isEmpty,
              properties["draft"] == nil, properties["draft_task_id"] == nil else {
            throw GenerationAdapterError.unsupportedSchema("此模型输入或草稿流程尚未适配。")
        }
        let table = schemas[0].components(separatedBy: "### Inputs\n").last ?? ""
        var media: [String: JSONValue] = [:]
        for line in table.split(separator: "\n") where line.hasPrefix("|") {
            let cells = line.split(separator: "|", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard cells.count >= 8, let rule = properties[cells[1]] else { continue }
            let key = cells[1]
            if key == "mm", rule["type"] == "array" { media[key] = "multimodal"; continue }
            if ["first_prompt_pic", "last_prompt_pic"].contains(key), rule["type"] == "string" {
                media[key] = .string(key == "first_prompt_pic" ? "firstFrame" : "lastFrame")
            } else if let kind = ByteArtistNativeWorkflow.uploadType(cells[4]) {
                guard rule["type"] == "string" || rule["type"] == "array" else {
                    throw GenerationAdapterError.unsupportedSchema("此模型的素材字段 \(key) 尚未适配。")
                }
                media[key] = .string(rule["type"] == "array" ? kind + "s" : kind)
            }
        }
        if (selection.mode == "flf" && !(media.values.contains("firstFrame") && media.values.contains("lastFrame"))) ||
            selection.mode == "i2v" && media.isEmpty {
            throw GenerationAdapterError.unsupportedSchema("该模型当前没有可核对的画面输入，请在 ByteArtist 内使用。")
        }
        let title = reference.split(separator: "\n").first.map { String($0.dropFirst(2)) } ?? selection.modelID
        var metadata: [String: JSONValue] = ["cliEdition": "native", "modelMedia": .object(media),
            "mediaFields": .array(media.keys.sorted().map { .string($0) })]
        if let imageSize { metadata["imageSize"] = imageSize }
        return .init(context: context, id: selection.id,
            title: selection.mode == nil ? title : "\(title) · \(selection.modeTitle)",
            revision: GenerationWire.revision(reference), kind: selection.kind, inputSchema: schema,
            outputBindings: outputBindings(selection.kind),
            metadata: .object(metadata), referencePath: path)
    }

    static func outputBindings(_ kind: GenerationArtifactKind) -> [GenerationOutputBinding] {
        kind == .image ? [.init(name: "images", kind: .image, path: [.key("images"), .each])]
            : [.init(name: "video", kind: .video, path: [.key("video")])]
    }

    struct Asset: Hashable {
        let media: ByteArtistNativeWorkflow.Media?
        let storeID: String?
    }

    static func asset(_ value: JSONValue, kind: String) throws -> Asset {
        if let text = value.stringValue, validStoreID(text) { return .init(media: nil, storeID: text) }
        let media = try ByteArtistNativeWorkflow.media(value, kind: kind)
        let id = media.uri.flatMap { URLComponents(string: $0)?.queryItems?.first { $0.name == "store_id" }?.value }
        if let id {
            guard validStoreID(id) else { throw GenerationAdapterError.invalidInput("BA 模型素材 ID 不合法。") }
            return .init(media: nil, storeID: id)
        }
        return .init(media: media, storeID: nil)
    }

    private static func validStoreID(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "ba" || parts[0].hasPrefix("ba-") else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.utf8.count <= 128 &&
                part.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
                    || (97...122).contains($0) || $0 == 45 || $0 == 95 }
        }
    }

    static func storeID(from raw: JSONValue, kind: String) throws -> String {
        _ = try ByteArtistNativeWorkflow.uploadedURI(raw, kind: kind)
        guard let id = raw["store_ids"]?.arrayValue?.first?.stringValue, validStoreID(id) else {
            throw GenerationAdapterError.invalidResponse
        }
        return id
    }

    static func transform(_ values: inout [String: JSONValue], capability: GenerationCapability,
                          map: (Asset) throws -> JSONValue) throws {
        guard let selection = ByteArtistModelSelection(id: capability.id),
              let rules = capability.metadata["modelMedia"]?.objectValue else {
            throw GenerationAdapterError.capabilityChanged
        }
        if values["background"] == "transparent", values["output_format"] == "jpeg" {
            throw GenerationAdapterError.invalidInput("透明背景需要 PNG 输出。")
        }
        if case .number(let lo) = values["min_ratio"], case .number(let hi) = values["max_ratio"], lo > hi {
            throw GenerationAdapterError.invalidInput("BA 的最小比例不能大于最大比例。")
        }
        for key in rules.keys.sorted() {
            guard let value = values[key], let role = rules[key]?.stringValue else { continue }
            if role == "multimodal" {
                guard let rows = value.arrayValue, rows.count <= 32 else {
                    throw GenerationAdapterError.invalidInput("BA 多素材输入必须为数组，最多 32 项。")
                }
                var videos = 0
                values[key] = .array(try rows.map { row in
                    guard var fields = row.objectValue, Set(fields.keys) == ["type", "id", "id_type"],
                          fields["id_type"] == "store_id", let source = fields["id"],
                          let type = fields["type"]?.stringValue,
                          let kind = ["img": "image", "video": "video", "audio": "audio"][type] else {
                        throw GenerationAdapterError.invalidInput("BA 多素材输入包含无法识别的素材。")
                    }
                    if kind == "video" { videos += 1 }
                    fields["id"] = try map(asset(source, kind: kind))
                    return .object(fields)
                })
                if ["edit", "ev"].contains(selection.mode ?? ""), videos == 0 {
                    throw GenerationAdapterError.invalidInput("此创作方式需要至少一段视频。")
                }
            } else {
                let kind = ["firstFrame", "lastFrame"].contains(role) ? "image" :
                    role.hasSuffix("s") ? String(role.dropLast()) : role
                if let rows = value.arrayValue {
                    guard rows.count <= 32 else { throw GenerationAdapterError.invalidInput("BA 素材数量过多。") }
                    values[key] = .array(try rows.map { try map(asset($0, kind: kind)) })
                } else { values[key] = try map(asset(value, kind: kind)) }
            }
        }
        if selection.mode == "flf" && values["first_prompt_pic"] == nil {
            throw GenerationAdapterError.invalidInput("首尾帧模式至少需要首帧。")
        }
        if ["edit", "ev"].contains(selection.mode ?? ""), values["mm"] == nil {
            throw GenerationAdapterError.invalidInput("此创作方式需要至少一段视频。")
        }
    }

    static func observe(_ output: ToolProcess.Output, task: GenerationTaskHandle) throws -> GenerationObservation {
        let raw = try ByteArtistNativeWorkflow.result(output)
        guard raw.objectValue != nil else { throw GenerationAdapterError.invalidResponse }
        let state: String
        let result: JSONValue
        let detail: String?
        if let code = raw["code"] {
            guard code == .number(0), let data = raw["data"], let status = data["status"]?.stringValue,
                  try GenerationWire.identifier(data["id"]) == task.taskID else {
                throw GenerationAdapterError.invalidResponse
            }
            state = status; result = data["output"] ?? .object([:])
            detail = data["fail_reason"]?.stringValue
        } else {
            if let returned = raw["task_id"], try GenerationWire.identifier(returned) != task.taskID {
                throw GenerationAdapterError.invalidResponse
            }
            state = raw["status"]?.stringValue ?? "finished"; result = raw; detail = raw["fail_reason"]?.stringValue
        }
        func value(_ status: GenerationStatus, _ stage: String, artifacts: [GenerationArtifact] = [],
                   output: JSONValue? = nil, message: String? = nil) -> GenerationObservation {
            .init(task: task, status: status, rawStatus: state, artifacts: artifacts, rawOutput: output, detail: message,
                  diagnostic: .init(stage: stage, rawStatus: state, logID: raw["log_id"]?.stringValue, message: message))
        }
        switch state.lowercased() {
        case "waiting", "queue", "queued", "pending": return value(.queued(ahead: nil), "queued")
        case "running", "processing", "generating": return value(.running, "running")
        case "failed", "fail", "error", "canceled", "cancelled", "timeout", "expired":
            if detail?.localizedCaseInsensitiveContains("rate limit") == true {
                return value(.failed, "failed", message: "BA 服务限流，原任务未生成。可稍后手动重试。\n\(detail ?? "")")
            }
            return value(.failed, "failed", message: detail?.isEmpty == false ? detail : "BA 模型任务已失败。")
        case "finished", "succeeded", "success", "completed":
            let bindings = task.outputBindings.isEmpty ? outputBindings(task.kind) : task.outputBindings
            let artifacts = GenerationWire.artifacts(result, bindings: bindings.filter { $0.kind == task.kind })
            if artifacts.isEmpty { return value(.outputMismatch, "awaiting-output", output: result, message: "BA 已完成，请确认产物字段。") }
            return value(.succeeded, "downloading", artifacts: artifacts, output: result)
        default: return value(.unknown(state), "unknown")
        }
    }
}
