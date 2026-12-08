import Foundation

/// Presentation metadata for the native model. These are the public BA input
/// fields, independent of Crate's ratio and resolution settings.
public struct ByteArtistQuickParameters: Sendable {
    public let properties: [String: JSONValue]
    public let areaSizes: [String]
    public let dimensionLimits: ClosedRange<Int>?
    public let kind: GenerationArtifactKind
    public static let ratios = ["1:1", "4:3", "3:4", "16:9", "9:16", "3:2", "2:3", "21:9"]

    public init(_ capability: GenerationCapability) {
        kind = capability.kind
        properties = capability.inputSchema["properties"]?.objectValue ?? [:]
        let size = capability.metadata["imageSize"]
        areaSizes = size?["areas"]?.arrayValue?.compactMap(\.stringValue) ?? []
        if let min = size?["min"]?.intValue, let max = size?["max"]?.intValue,
           min > 0, max >= min {
            dimensionLimits = min...max
        } else { dimensionLimits = nil }
    }

    static func imageSize(_ raw: JSONValue, modelID: String) -> JSONValue? {
        guard raw["code"] == .number(0), let detail = raw["data"],
              (try? GenerationWire.identifier(detail["id"])) == modelID,
              let props = detail["schema"]?["inputs"]?.arrayValue?
                .first(where: { $0["name"] == "size" && $0["visible"] == true })?["props"] else { return nil }
        let modes = props["size_modes"]?.arrayValue?.compactMap(\.stringValue) ?? []
        var result: [String: JSONValue] = [:]
        if modes.contains("area"), let options = props["area_enums"]?.arrayValue {
            let choices = options.compactMap { $0["value"]?.stringValue }.filter { !$0.isEmpty && $0.count <= 16 }
            result["areas"] = .array(choices.map(JSONValue.string))
        }
        if modes.contains("dimensions"), let min = props["min_dimension"]?.intValue,
           let max = props["max_dimension"]?.intValue, min > 0, max >= min {
            result["min"] = .number(Double(min)); result["max"] = .number(Double(max))
        }
        return result.isEmpty ? nil : .object(result)
    }

    public var supportsImageRatio: Bool { kind == .image && properties["min_ratio"] != nil && properties["max_ratio"] != nil }
    public var hasControls: Bool {
        ["size", "resolution", "aspect_ratio", "frames", "duration", "with_audio"].contains { properties[$0] != nil }
            || supportsImageRatio
    }

    public func value(_ key: String, fields: [String: String]) -> String {
        if let entered = fields[key], !entered.isEmpty { return entered }
        return properties[key]?["default"].map { $0.stringValue ?? ((try? $0.encodedText()) ?? "") } ?? ""
    }

    public func choices(_ key: String) -> [String] {
        properties[key]?["enum"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    public static func aspect(_ text: String) -> Double? {
        let components = text.split(separator: ":").compactMap { Double($0) }
        guard components.count == 2, components.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        return components[0] / components[1]
    }

    public func selectedImageRatio(_ fields: [String: String]) -> String {
        guard let lo = Double(value("min_ratio", fields: fields)),
              let hi = Double(value("max_ratio", fields: fields)), abs(hi - lo) < 0.04 else { return "" }
        return Self.ratios.first { Self.aspect($0).map { abs($0 - (hi + lo) / 2) < 0.025 } == true } ?? ""
    }

    public func setImageRatio(_ ratio: String, fields: inout [String: String]) {
        guard supportsImageRatio else { return }
        for key in ["min_ratio", "max_ratio"] { fields[key] = nil }
        if let value = Self.aspect(ratio) {
            // The BA numeric controls use two decimal places. Straddle the
            // requested aspect so neither boundary rounds past it.
            fields["min_ratio"] = String(floor(value * 100) / 100)
            fields["max_ratio"] = String(ceil(value * 100) / 100)
        }
    }

    public func dimensions(_ number: String) -> (width: Int, height: Int)? {
        let parts = number.lowercased().split(separator: "x", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard parts.count == 2, let dimensionLimits, parts.allSatisfy(dimensionLimits.contains) else { return nil }
        return (parts[0], parts[1])
    }
}
