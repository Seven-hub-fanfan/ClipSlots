import Foundation

/// Protect decoded content across SSE frames, not just individual network bytes.
/// Only a suffix matching the credential prefix is delayed; normal text streams
/// immediately. Each tool's name and arguments have independent buffers.
public struct ModelStreamSecretFilter {
    private let secret: String
    private var pending: [String: String] = [:]
    public init(secret: String) { self.secret = secret }
    private mutating func text(_ value: String, channel: String, final: Bool = false) -> String {
        guard !secret.isEmpty else { return value }
        let combined = (pending.removeValue(forKey: channel) ?? "") + value
        let replaced = combined.replacingOccurrences(of: secret, with: "[已隐藏]")
        guard !final else { return replaced }
        let limit = min(secret.count - 1, replaced.count)
        if limit > 0 {
            for size in stride(from: limit, through: 1, by: -1) where replaced.hasSuffix(String(secret.prefix(size))) {
                pending[channel] = String(replaced.suffix(size))
                return String(replaced.dropLast(size))
            }
        }
        return replaced
    }
    public mutating func feed(_ event: AgentStreamEvent) -> [AgentStreamEvent] {
        switch event {
        case .content(let value):
            let safe = text(value, channel: "content"); return safe.isEmpty ? [] : [.content(safe)]
        case .reasoning(let value):
            let safe = text(value, channel: "reasoning"); return safe.isEmpty ? [] : [.reasoning(safe)]
        case .toolCall(let index, let id, let name, let args):
            return [.toolCall(index: index, id: id.map { ModelSecretRedaction.replacing($0, secret: secret) },
                name: name.map { text($0, channel: "name:\(index)") },
                argumentsDelta: args.map { text($0, channel: "args:\(index)") })]
        case .serverError(let message, let code):
            return [.serverError(message: ModelSecretRedaction.replacing(message, secret: secret),
                code: code.map { ModelSecretRedaction.replacing($0, secret: secret) })]
        default: return [event]
        }
    }
    public mutating func finish() -> [AgentStreamEvent] {
        let rest = pending; pending.removeAll()
        return rest.keys.sorted().compactMap { key in
            guard let value = rest[key], !value.isEmpty else { return nil }
            if key == "content" { return .content(value) }
            if key == "reasoning" { return .reasoning(value) }
            let parts = key.split(separator: ":")
            guard parts.count == 2, let index = Int(parts[1]) else { return nil }
            return .toolCall(index: index, id: nil, name: parts[0] == "name" ? value : nil,
                             argumentsDelta: parts[0] == "args" ? value : nil)
        }
    }
}
