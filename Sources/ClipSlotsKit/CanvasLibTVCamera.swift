import Foundation

/// The LibTV catalogue has independent controls. Keep its identifiers
/// separate from the older, lens-constrained optics stored by ClipFlow.
public struct CanvasLibTVCamera: Codable, Equatable, Sendable {
    public enum Field: String, CaseIterable, Identifiable, Sendable {
        case camera, lens, focal, aperture
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .camera: return "相机"
            case .lens: return "镜头"
            case .focal: return "焦距"
            case .aperture: return "光圈"
            }
        }
    }

    public struct Item: Codable, Equatable, Sendable {
        public let key: String
        public let name: String
        public let prompt: String
        public let image: String?
        public let isDefault: Bool?
    }
    public static let catalogue: [String: [Item]] = {
        guard let file = CanvasCinemaOptics.previewResourceURL("FilmGuide/LibTVCamera.json"),
              let data = try? Data(contentsOf: file),
              let result = try? JSONDecoder().decode([String: [Item]].self, from: data) else { return [:] }
        return result
    }()

    private var selection: [String: String] = [:]
    public init() {}

    public static func items(_ field: Field) -> [Item] { catalogue[field.rawValue] ?? [] }
    public subscript(_ field: Field) -> String? {
        get { selection[field.rawValue] }
        set {
            if let newValue, Self.items(field).contains(where: { $0.key == newValue }) { selection[field.rawValue] = newValue }
            else if newValue == nil { selection.removeValue(forKey: field.rawValue) }
        }
    }
    public var isAutomatic: Bool { Field.allCases.allSatisfy { selected($0) == nil } }
    public func selected(_ field: Field) -> Item? { Self.items(field).first { $0.key == self[field] } }
    public func resolved(_ field: Field) -> Item? {
        selected(field) ?? Self.items(field).first { $0.isDefault == true } ?? Self.items(field).first
    }
    public var sampleKey: String? {
        let keys = Field.allCases.compactMap { resolved($0)?.key }
        guard keys.count == Field.allCases.count else { return nil }
        return keys.map { $0.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "_", options: .regularExpression) }
            .joined(separator: "_")
    }
    public var title: String { Field.allCases.compactMap { selected($0)?.name }.joined(separator: " · ") }

    /// Seed the new panel with shared choices. This is an editable draft;
    /// the original LibTV snapshot remains in effect until confirmation.
    public var laperDraft: CanvasCinemaOptics {
        let bodies: [String: CanvasCinemaOptics.Body] = [
            "arri_alexa_35": .alexa35, "red_v_raptor": .vRaptor, "panavision_dxl2": .dxl2,
            "imax_film_camera": .imax
        ]
        let lenses: [String: CanvasCinemaOptics.Lens] = [
            "canon_k35": .vintage, "cooke_s4": .warm, "arri_signature_prime": .signature,
            "helios": .helios, "panavision_c_series": .cSeries
        ]
        var draft = CanvasCinemaOptics.laperDefaults
        if let body = self[.camera].flatMap({ bodies[$0] }) { draft.body = body }
        if let lens = self[.lens].flatMap({ lenses[$0] }) { draft.lens = lens }
        if let focal = self[.focal].flatMap({ Int($0.dropLast(2)) }),
           let value = draft.focalChoices.first(where: { $0.rawValue == focal }) { draft.focalLength = value }
        if let aperture = self[.aperture].flatMap({ Double($0.dropFirst(2)) }),
           let value = draft.apertureChoices.first(where: { $0.value == aperture }) { draft.aperture = value }
        return draft
    }

    public func applying(to prompt: String) -> String {
        let terms = Field.allCases.compactMap { field -> String? in
            guard let item = selected(field) else { return nil }
            let description = item.prompt.trimmingCharacters(in: CharacterSet(charactersIn: ",. ").union(.newlines))
            return description.isEmpty ? item.name : "\(item.name): \(description)"
        }
        guard !terms.isEmpty else { return prompt }
        let suffix = "Camera direction: " + terms.joined(separator: "; ") + "."
        return prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? suffix : prompt + "\n\n" + suffix
    }

    /// Only used when exact public samples are not available.
    public var fallbackOptics: CanvasCinemaOptics {
        let bodies: [String: CanvasCinemaOptics.Body] = [
            "sony_venice": .venice2, "arri_alexa_35": .alexa35, "arri_alexa_65": .alexa65,
            "red_v_raptor": .vRaptor, "panavision_dxl2": .dxl2, "arricam_lt": .kodak5219,
            "arriflex_435": .panaflex, "imax_keighley": .imax, "imax_film_camera": .imax
        ]
        let lenses: [String: CanvasCinemaOptics.Lens] = [
            "zeiss_ultra_prime": .clean, "cooke_sf_18x": .anamorphic, "canon_k35": .vintage,
            "cooke_s4": .warm, "cooke_speed_panchro": .warm, "arri_signature_prime": .signature,
            "helios": .helios, "panavision_c_series": .cSeries, "panavision_primo": .cSeries,
            "hawk_class_x": .masterAnamorphic
        ]
        let focal = resolved(.focal).flatMap { Int($0.key.dropLast(2)) }.flatMap(CanvasCinemaOptics.FocalLength.init(rawValue:))
        let stop = resolved(.aperture).flatMap { CanvasCinemaOptics.Aperture(rawValue: String($0.key.dropFirst(2))) }
        return .init(body: resolved(.camera).flatMap { bodies[$0.key] },
                     lens: resolved(.lens).flatMap { lenses[$0.key] }, focalLength: focal, aperture: stop)
    }
}
