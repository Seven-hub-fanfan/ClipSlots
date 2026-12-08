import Foundation

/// User-entered rates. Estimates are always distinct from provider invoices.
public struct ModelPricing: Codable, Equatable, Sendable {
    public var currency = "CNY"
    public var inputPerMillion: Double?
    public var outputPerMillion: Double?
    public var perRequest: Double?
    public init() {}
    public var isValid: Bool {
        ["CNY", "USD", "EUR"].contains(currency) &&
            [inputPerMillion, outputPerMillion, perRequest].compactMap { $0 }.allSatisfy { $0.isFinite && $0 >= 0 }
    }
    public func estimate(input: Int?, output: Int?) -> Double? {
        guard isValid else { return nil }
        var amount = perRequest ?? 0
        var configured = perRequest != nil
        if let rate = inputPerMillion {
            guard let input else { return nil }
            amount += Double(input) * rate / 1_000_000; configured = true
        }
        if let rate = outputPerMillion {
            guard let output else { return nil }
            amount += Double(output) * rate / 1_000_000; configured = true
        }
        return configured && amount.isFinite ? amount : nil
    }
}

public struct ModelTokenUsage: Codable, Equatable, Sendable {
    public var input: Int?
    public var output: Int?
    public init(input: Int? = nil, output: Int? = nil) {
        self.input = input.flatMap { $0 >= 0 ? $0 : nil }
        self.output = output.flatMap { $0 >= 0 ? $0 : nil }
    }
    public static func parse(_ root: JSONValue) -> Self {
        let value = root["usage"] ?? root["usageMetadata"]
        return .init(input: value?["prompt_tokens"]?.intValue ?? value?["input_tokens"]?.intValue ??
            value?["promptTokenCount"]?.intValue,
            output: value?["completion_tokens"]?.intValue ?? value?["output_tokens"]?.intValue ??
            value?["candidatesTokenCount"]?.intValue)
    }
}

/// Allow-listed metadata: no prompts, URLs, response text, headers or credentials.
public struct ModelUsageRecord: Codable, Equatable, Identifiable, Sendable {
    public enum Outcome: String, Codable, Sendable { case succeeded, failed, cancelled, unknown }
    public var id: String
    public var date: Date
    public var profileID: String
    public var modelName: String
    public var modelID: String
    public var scope: ModelCredentialScope
    public var kind: ModelKind
    public var outcome: Outcome
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var mediaOutputs: Int?
    public var durationSeconds: Double
    public var estimatedCost: Double?
    public var currency: String?
    public init(id: String = UUID().uuidString, profile: ModelProfile, startedAt: Date,
                outcome: Outcome, usage: ModelTokenUsage = .init(), mediaOutputs: Int? = nil) {
        self.id = id; date = startedAt
        profileID = String(profile.id.prefix(160))
        modelName = ModelSecretRedaction.metadata(profile.name)
        modelID = ModelSecretRedaction.metadata(profile.model)
        scope = profile.usageScope ?? .evaluation; kind = profile.kind
        self.outcome = outcome
        inputTokens = usage.input; outputTokens = usage.output
        self.mediaOutputs = mediaOutputs
        durationSeconds = max(0, Date().timeIntervalSince(startedAt))
        estimatedCost = outcome == .succeeded ? profile.pricing?.estimate(input: usage.input, output: usage.output) : nil
        currency = estimatedCost == nil ? nil : profile.pricing?.currency
    }
}

public enum ModelSecretRedaction {
    public static func json(_ value: JSONValue, secret: String?) -> JSONValue {
        switch value {
        case .string(let text): return .string(replacing(text, secret: secret))
        case .array(let values): return .array(values.map { json($0, secret: secret) })
        case .object(let values):
            return .object(Dictionary(values.map { (replacing($0.key, secret: secret), json($0.value, secret: secret)) },
                                      uniquingKeysWith: { first, _ in first }))
        default: return value
        }
    }
    public static func contains(_ value: JSONValue, secret: String?) -> Bool {
        guard let secret, !secret.isEmpty else { return false }
        switch value {
        case .string(let text): return text.contains(secret)
        case .array(let values): return values.contains { contains($0, secret: secret) }
        case .object(let values): return values.contains { $0.key.contains(secret) || contains($0.value, secret: secret) }
        default: return false
        }
    }
    public static func metadata(_ text: String) -> String {
        String(text.prefix(160)).replacingOccurrences(
            of: #"(?i)(?:sk-|bearer\s+|api[_-]?key[=:]\s*)[A-Za-z0-9._~+/=-]{6,}"#,
            with: "[已隐藏]", options: .regularExpression)
    }
    public static func replacing(_ text: String, secret: String?) -> String {
        guard let secret, !secret.isEmpty else { return text }
        return text.replacingOccurrences(of: secret, with: "[已隐藏]")
    }
}

/// Bounded, revision-independent telemetry. A ledger failure does not retry a
/// paid request. The UI exposes read failures instead of presenting fake zeroes.
public actor ModelUsageLedger {
    public static let shared = ModelUsageLedger()
    public let root: URL
    public static let recordLimit = 10_000
    private let lock: StorageLock
    public private(set) var lastWriteFailed = false
    public init(root: URL = ClipSlotsPaths.dataRoot.appendingPathComponent("models/usage", isDirectory: true)) {
        self.root = root
        lock = StorageLock(lockURL: root.appendingPathComponent(".lock"))
    }
    private var file: URL { root.appendingPathComponent("ledger.json") }
    public func recordSafely(_ record: ModelUsageRecord) {
        do { try self.record(record); lastWriteFailed = false }
        catch { lastWriteFailed = true }
    }
    public func recordGateway(id: String, profile: ModelProfile, outcome: ModelUsageRecord.Outcome? = nil,
                              usage: ModelTokenUsage? = nil) {
        let prior = try? load().first { $0.id == id }
        recordSafely(.init(id: id, profile: profile, startedAt: prior?.date ?? Date(),
            outcome: outcome ?? prior?.outcome ?? .unknown,
            usage: usage ?? .init(input: prior?.inputTokens, output: prior?.outputTokens)))
    }
    public func load() throws -> [ModelUsageRecord] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let data = try Data(contentsOf: file)
        guard data.count <= 16 * 1024 * 1024 else { throw ModelWorkspaceError.unreadable }
        return try JSONDecoder().decode([ModelUsageRecord].self, from: data)
    }
    public func record(_ record: ModelUsageRecord) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try lock.withLock(timeout: 0.5) {
            guard !lock.isDegraded else { throw ModelWorkspaceError.unreadable }
            var records = try load()
            if let index = records.firstIndex(where: { $0.id == record.id }) {
                var updated = record
                updated.date = records[index].date
                updated.durationSeconds = max(0, Date().timeIntervalSince(updated.date))
                records[index] = updated
            }
            else { records.append(record) }
            records = Array(records.suffix(Self.recordLimit))
            let data = try JSONEncoder().encode(records)
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }
    public static func csv(_ records: [ModelUsageRecord]) -> String {
        func field(_ value: String) -> String {
            let safe = value.first.map { "=+-@\t\r".contains($0) } == true ? "'" + value : value
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let formatter = ISO8601DateFormatter()
        let header = ["时间", "用途", "模型名称", "模型标识", "状态", "输入Token", "输出Token", "媒体数量", "预估费用", "币种"]
        var rows: [[String]] = [header]
        for record in records {
            let input = record.inputTokens.map { String($0) } ?? ""
            let output = record.outputTokens.map { String($0) } ?? ""
            let media = record.mediaOutputs.map { String($0) } ?? ""
            let cost = record.estimatedCost.map { String(format: "%.6f", $0) } ?? ""
            rows.append([formatter.string(from: record.date), record.scope.title,
                         record.modelName, record.modelID, record.outcome.rawValue,
                         input, output, media, cost, record.currency ?? ""])
        }
        return rows.map { $0.map(field).joined(separator: ",") }.joined(separator: "\n")
    }
}
