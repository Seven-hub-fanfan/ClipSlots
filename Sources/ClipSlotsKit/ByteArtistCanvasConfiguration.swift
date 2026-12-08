import Foundation

/// Provider drafts are independent of Crate's model/ratio/seed fields.
public struct ByteArtistCanvasConfiguration: Codable, Equatable {
    public enum Mode: String, Codable, Sendable { case workflow, model }
    private struct Selection: Codable, Equatable {
        let id: String
        let edition: ByteArtistCLIEdition?
    }
    public struct Draft: Codable, Equatable {
        public var fields: [String: String] = [:]
        /// "prompt", "image:N", "firstFrame", "lastFrame"; absent can use an unambiguous canvas reference.
        public var sources: [String: String] = [:]
        public var outputBindings: [GenerationOutputBinding] = []
        public init() {}
    }
    public var workflowID = ""
    public var selectedEdition: ByteArtistCLIEdition?
    public var drafts: [String: Draft] = [:]
    private var selectedMode: Mode?
    private var previousWorkflow: Selection?
    private var previousModel: Selection?
    public init() {}
    public var edition: ByteArtistCLIEdition { selectedEdition ?? .legacy }
    public var mode: Mode {
        selectedMode ?? (ByteArtistModelSelection(id: workflowID) == nil ? .workflow : .model)
    }
    public mutating func switchMode(_ next: Mode) {
        guard next != mode else { return }
        let previous = workflowID.isEmpty ? nil : Selection(id: workflowID, edition: selectedEdition)
        if mode == .model { previousModel = previous } else { previousWorkflow = previous }
        let resume = next == .model ? previousModel : previousWorkflow
        selectedMode = next
        workflowID = resume?.id ?? ""
        selectedEdition = resume?.edition ?? (next == .model ? .native : nil)
    }
    public mutating func clearSelection() {
        selectedMode = mode
        workflowID = ""
    }
    private static func key(_ id: String, _ edition: ByteArtistCLIEdition) -> String {
        edition == .legacy ? id : "native|" + id
    }
    public var draft: Draft {
        get { drafts[Self.key(workflowID, edition)] ?? Draft() }
        set { drafts[Self.key(workflowID, edition)] = newValue }
    }
    public mutating func saveBindings(_ bindings: [GenerationOutputBinding], task: GenerationTaskHandle) {
        let key = Self.key(task.capabilityID, task.byteArtistEdition ?? .legacy)
        var draft = drafts[key] ?? .init()
        draft.outputBindings = bindings
        drafts[key] = draft
    }
    public mutating func select(_ capability: GenerationCapability) {
        switchMode(ByteArtistModelSelection(id: capability.id) == nil ? .workflow : .model)
        workflowID = capability.id
        selectedEdition = capability.byteArtistEdition == .native ? .native : nil
        let key = Self.key(workflowID, edition)
        var draft = drafts[key] ?? drafts[workflowID] ?? Draft()
        if edition == .native, drafts[key] == nil { draft.outputBindings = [] }
        let properties = capability.inputSchema["properties"]?.objectValue ?? [:]
        // Preserve values that still belong to the schema; retire removed fields.
        draft.fields = draft.fields.filter { properties[$0.key] != nil }
        draft.sources = draft.sources.filter { properties[$0.key] != nil }
        for (key, rule) in properties where draft.fields[key] == nil && draft.sources[key] == nil {
            if let value = rule["default"], value != .null {
                draft.fields[key] = value.stringValue ?? (try? value.encodedText()) ?? ""
            }
            if ["prompt", "提示词", "正向提示词"].contains(key.lowercased()),
               rule["type"]?.stringValue == "string" { draft.sources[key] = "prompt" }
        }
        drafts[key] = draft
    }

    public enum UnboundImageInput: Equatable {
        case canvasReference(String)
        case addReference
        case selectReference

        public var guidance: String? {
            switch self {
            case .canvasReference: return nil
            case .addReference: return "请添加参考图，或在输入参数中选择文件。"
            case .selectReference: return "请在输入参数中为此项选择参考图或文件。"
            }
        }
    }

    /// Use the sole canvas reference for the sole native image slot.
    /// Explicit inputs win, and an optional slot without a value or default stays omitted.
    public func unboundImageInput(for key: String, capability: GenerationCapability,
                                  images: [String]) -> UnboundImageInput? {
        guard edition == .native, capability.byteArtistEdition == .native, workflowID == capability.id,
              draft.sources[key] == nil,
              let properties = capability.inputSchema["properties"]?.objectValue,
              let rule = properties[key], rule["type"]?.stringValue == "string",
              let reference = capability.metadata["reference"]?.stringValue else { return nil }
        let raw = draft.fields[key] ?? rule["default"]?.stringValue
        if let raw {
            guard raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        } else {
            guard capability.inputSchema["required"]?.arrayValue?.contains(.string(key)) == true else { return nil }
        }
        let slots = ByteArtistContract.slots(reference).filter { $0.format == "image_upload" }
        guard slots.contains(where: { (properties[$0.name] == nil ? $0.key : $0.name) == key }) else { return nil }
        if images.isEmpty { return .addReference }
        guard slots.count == 1, images.count == 1 else { return .selectReference }
        guard let image = images.first, !image.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .addReference
        }
        return .canvasReference(image)
    }

    public static func referenceIssue(capability: GenerationCapability, hasImages: Bool) -> String? {
        guard hasImages, capability.byteArtistEdition == .native,
              capability.metadata["mediaFields"]?.arrayValue?.isEmpty == true else { return nil }
        if ByteArtistModelSelection(id: capability.id) != nil {
            return "此 BA 模型模式不接收参考图。请更换创作模式，或移除参考图后再生成。"
        }
        return "此 BA 工作流不接收参考图。请更换为支持图片输入的工作流，或移除参考图后再生成。"
    }

    public func input(capability: GenerationCapability, prompt: String, images: [String],
                      firstFrame: String?, lastFrame: String?) throws -> GenerationInput {
        guard workflowID == capability.id, edition == capability.byteArtistEdition else { throw GenerationAdapterError.capabilityChanged }
        if let issue = Self.referenceIssue(capability: capability,
                                           hasImages: !images.isEmpty || firstFrame != nil || lastFrame != nil) {
            throw GenerationAdapterError.invalidInput(issue)
        }
        var values: [String: JSONValue] = [:]
        let properties = capability.inputSchema["properties"]?.objectValue ?? [:]
        let required = Set(capability.inputSchema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        let model = ByteArtistModelSelection(id: capability.id)
        let media = capability.metadata["modelMedia"]?.objectValue ?? [:]
        for (key, rule) in properties {
            if let source = draft.sources[key] {
                let value: String?
                if source == "prompt" { value = prompt }
                else if source == "firstFrame" { value = firstFrame }
                else if source == "lastFrame" { value = lastFrame }
                else if source.hasPrefix("image:"), let index = Int(source.dropFirst(6)), images.indices.contains(index) {
                    value = images[index]
                } else { value = nil }
                guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    if model != nil && source == "prompt" && !required.contains(key) { continue }
                    throw GenerationAdapterError.invalidInput("BA 输入「\(key)」绑定的提示词或素材不可用。")
                }
                values[key] = .string(value)
            } else if let unbound = unboundImageInput(for: key, capability: capability, images: images) {
                if case .canvasReference(let path) = unbound { values[key] = .string(path) }
                else if let guidance = unbound.guidance {
                    throw GenerationAdapterError.invalidInput("BA 输入「\(key)」：\(guidance)")
                }
            } else if let raw = draft.fields[key], model == nil || !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if rule["type"]?.stringValue == "string" { values[key] = .string(raw) }
                else {
                    guard let value = try? JSONValue.decode(jsonText: raw) else {
                        throw GenerationAdapterError.invalidInput("BA 输入「\(key)」需要合法的 \(rule["type"]?.stringValue ?? "JSON") 值。")
                    }
                    values[key] = value
                }
            } else if let role = media[key]?.stringValue {
                let connected = Self.modelCanvasValue(role: role, mode: model?.mode, images: images,
                                                      firstFrame: firstFrame, lastFrame: lastFrame)
                if let connected { values[key] = connected }
                else if required.contains(key) || role == "firstFrame" {
                    throw GenerationAdapterError.invalidInput("请在 BA 输入参数中为「\(key)」选择素材，或接上对应连线。")
                }
            } else if let value = rule["default"], value != .null {
                values[key] = value
            } else if edition == .legacy || required.contains(key) {
                throw GenerationAdapterError.invalidInput("请填写 BA 输入「\(key)」。")
            }
        }
        try GenerationSchema.validate(.object(values), schema: capability.inputSchema)
        return GenerationInput(values: values)
    }

    public static func modelCanvasValue(role: String, mode: String?, images: [String],
                                        firstFrame: String?, lastFrame: String?) -> JSONValue? {
        switch role {
        case "firstFrame": return firstFrame.map(JSONValue.string)
        case "lastFrame": return lastFrame.map(JSONValue.string)
        case "image": return images.count == 1 ? images.first.map(JSONValue.string) : nil
        case "images": return images.isEmpty ? nil : .array(images.map(JSONValue.string))
        case "multimodal":
            let frames = ([firstFrame, lastFrame].compactMap { $0 } + images).reduce(into: [String]()) {
                if !$0.contains($1) { $0.append($1) }
            }
            guard !frames.isEmpty, mode != "ev", mode != "edit" else { return nil }
            return .array(frames.map { ["type": "img", "id": .string($0), "id_type": "store_id"] })
        default: return nil
        }
    }
}

/// Unknown output layouts are shown for explicit selection, never guessed or downloaded.
/// Paths chosen by the user become the output contract for subsequent tasks.
public enum ByteArtistOutputSelection {
    public struct Candidate: Identifiable, Equatable {
        public var id: String { label }
        public let label: String
        public let url: URL
        public let path: [GenerationJSONPathComponent]
    }
    public static func candidates(_ value: JSONValue) -> [Candidate] {
        var result: [Candidate] = []
        func visit(_ value: JSONValue, path: [GenerationJSONPathComponent], label: String, depth: Int) {
            guard depth < 12, result.count < 100 else { return }
            if let text = value.stringValue, let url = GenerationWire.mediaURL(text) {
                result.append(.init(label: label.isEmpty ? "/" : label, url: url, path: path))
            } else if let array = value.arrayValue {
                for (index, item) in array.prefix(100).enumerated() {
                    visit(item, path: path + [.index(index)], label: label + "/\(index)", depth: depth + 1)
                }
            } else if let object = value.objectValue {
                for key in object.keys.sorted().prefix(100) {
                    visit(object[key]!, path: path + [.key(key)], label: label + "/" + key, depth: depth + 1)
                }
            }
        }
        visit(value, path: [], label: "", depth: 0)
        return result
    }
    public static func binding(_ candidate: Candidate, kind: GenerationArtifactKind,
                               allItems: Bool) -> GenerationOutputBinding {
        .init(name: candidate.label, kind: kind, path: candidate.path.map {
            if allItems, case .index = $0 { return .each }
            return $0
        })
    }
}
