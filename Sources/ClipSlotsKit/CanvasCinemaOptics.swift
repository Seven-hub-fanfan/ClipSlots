import Foundation

/// Camera intent belongs to the generation node, independently of the chosen provider.
/// A missing setting means automatic; it never adds a default instruction to older nodes.
public struct CanvasCinemaOptics: Codable, Equatable, Hashable {
    public enum Body: String, Codable, CaseIterable {
        case alexa35, miniLF, vRaptor, venice2, dxl2, imax, kodak5219, super16, panaflex, fx6, sl2s, x2d
        case alexa65 // Kept for saved projects; not part of the current catalogue.
        public static let allCases: [Body] = [.alexa35, .miniLF, .vRaptor, .venice2, .dxl2, .imax,
                                             .kodak5219, .super16, .panaflex, .fx6, .sl2s, .x2d]

        public var title: String {
            switch self {
            case .alexa35: return "ARRI ALEXA 35"
            case .vRaptor: return "RED V-RAPTOR"
            case .alexa65: return "ARRI ALEXA 65"
            case .super16: return "ARRIFLEX 416"
            case .miniLF: return "ARRI Alexa Mini LF"
            case .venice2: return "Sony VENICE 2"
            case .dxl2: return "Panavision Millennium DXL2"
            case .imax: return "IMAX 70mm Film"
            case .kodak5219: return "Kodak 35mm 5219"
            case .panaflex: return "Panavision Panaflex Platinum"
            case .fx6: return "Sony FX6"
            case .sl2s: return "Leica SL2-S"
            case .x2d: return "Hasselblad X2D"
            }
        }

        public var laperTitle: String {
            switch self {
            case .alexa35: return "ARRI Alexa 35"
            case .vRaptor: return "RED V-Raptor 8K"
            case .super16: return "Arriflex 416 Super 16mm"
            default: return title
            }
        }

        public var format: String {
            switch self {
            case .alexa35: return "Super 35"
            case .vRaptor: return "8K VV"
            case .alexa65: return "65 mm"
            case .super16: return "Super 16"
            case .miniLF, .dxl2: return "Large Format"
            case .venice2, .fx6, .sl2s: return "Full Frame"
            case .imax: return "65 mm · 15 perf"
            case .kodak5219, .panaflex: return "Super 35 · 4 perf"
            case .x2d: return "Medium Format"
            }
        }

        public var sensorWidth: Double {
            switch self {
            case .alexa35: return 27.99
            case .vRaptor: return 40.96
            case .alexa65: return 54.12
            case .super16: return 12.35
            case .miniLF: return 36.70
            case .venice2, .sl2s: return 36
            case .dxl2: return 40.96
            case .imax: return 70.41
            case .kodak5219, .panaflex: return 24.90
            case .fx6: return 35.7
            case .x2d: return 43.8
            }
        }

        fileprivate var directions: (zh: String, en: String) {
            switch self {
            case .alexa35: return ("柔和高光过渡，保留中间调层次", "gentle highlight roll-off with rich midtones")
            case .vRaptor: return ("大画幅数字电影质感，轮廓与纹理清晰", "large-format digital cinema look with defined edges and fine textures")
            case .alexa65: return ("大画幅电影构图，细腻色彩与宽阔空间感", "expansive large-format cinema framing and nuanced color")
            case .super16: return ("可见的细密胶片颗粒与轻微高光泛红", "visible fine film grain and slight halation around bright lights")
            case .miniLF, .venice2, .dxl2, .fx6, .sl2s, .x2d:
                return ("保留自然色彩、高光与纹理层次", "natural color with nuanced highlights and texture")
            case .imax: return ("宽阔的大画幅胶片构图与细腻颗粒", "expansive large-format film framing with fine grain")
            case .kodak5219: return ("VISION3 500T 胶片质感与自然高光过渡", "VISION3 500T film character and natural highlight roll-off")
            case .panaflex: return ("35毫米电影胶片质感", "35mm motion-picture film character")
            }
        }
    }

    public enum Lens: String, Codable, CaseIterable {
        case anamorphic = "cooke_anamorphic_i", masterAnamorphic = "arri_master_anamorphic"
        case cSeries = "panavision_c_series", clean = "zeiss_supreme_prime", summilux = "leica_summilux_c"
        case orion = "atlas_orion_anamorphic", vintage = "canon_k35_vintage", warm = "cooke_s4i"
        case primo70 = "panavision_primo_70", helios = "helios_44_2", probe = "laowa_24mm_probe"
        case signature = "arri_signature_prime"

        public init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer().decode(String.self)
            let legacy: [String: Self] = ["clean": .clean, "warm": .warm, "anamorphic": .anamorphic, "vintage": .vintage]
            guard let lens = legacy[value] ?? Self(rawValue: value) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown lens"))
            }
            self = lens
        }

        public var title: String {
            switch self {
            case .clean: return "Zeiss Supreme Prime"
            case .warm: return "Cooke S4/i"
            case .anamorphic: return "Cooke Anamorphic /i"
            case .vintage: return "Canon K35 Vintage"
            case .masterAnamorphic: return "ARRI Master Anamorphic"
            case .cSeries: return "Panavision C-Series Anamorphic"
            case .summilux: return "Leica Summilux-C"
            case .orion: return "Atlas Orion Anamorphic"
            case .primo70: return "Panavision Primo 70"
            case .helios: return "Helios 44-2"
            case .probe: return "Laowa 24mm Probe Macro"
            case .signature: return "ARRI Signature Prime"
            }
        }

        fileprivate var directions: (zh: String, en: String) {
            switch self {
            case .clean: return ("现代球面定焦，边缘清晰，眩光克制", "clean spherical prime, clear edges and restrained flare")
            case .warm: return ("暖调球面定焦，柔和反差与顺滑散景", "warm spherical prime with gentle contrast and smooth bokeh")
            case .anamorphic: return ("变形电影镜头，横向条状眩光与椭圆散景", "anamorphic cine lens with horizontal streak flare and oval bokeh")
            case .vintage: return ("复古镜头，低反差与柔和高光扩散", "vintage lens with low contrast and soft highlight bloom")
            case .masterAnamorphic: return ("2倍变形镜头，椭圆散景、克制眩光", "2x anamorphic, oval bokeh and restrained flare")
            case .cSeries: return ("复古2倍变形镜头，椭圆散景与光源驱动的条状眩光", "vintage 2x anamorphic, oval bokeh and light-driven streak flare")
            case .summilux: return ("清晰细节与柔和自然肤色", "clear detail and gentle natural skin tones")
            case .orion: return ("2倍变形镜头，瀑布状散景与条状眩光", "2x anamorphic with waterfall bokeh and streak flare")
            case .primo70: return ("大画幅球面定焦，柔和自然质感", "large-format spherical prime with a gentle natural rendering")
            case .helios: return ("58mm复古定焦，离焦背景边缘呈旋转散景，焦内主体清晰", "58mm vintage prime, swirling off-axis defocused bokeh with a sharp subject")
            case .probe: return ("24mm微距探针，广角环境近摄", "24mm macro probe with wide-angle environmental close-ups")
            case .signature: return ("大画幅定焦，柔和散景、开放暗部与自然肤色", "large-format prime, soft bokeh, open shadows and natural skin tones")
            }
        }
    }

    public enum FocalLength: Int, Codable, CaseIterable {
        case mm8 = 8, mm12 = 12, mm14 = 14, mm15 = 15, mm16 = 16, mm18 = 18, mm21 = 21, mm24 = 24
        case mm25 = 25, mm27 = 27, mm28 = 28, mm29 = 29, mm32 = 32, mm35 = 35, mm40 = 40
        case mm47 = 47, mm50 = 50, mm55 = 55, mm58 = 58, mm60 = 60, mm65 = 65, mm75 = 75
        case mm80 = 80, mm85 = 85, mm95 = 95, mm100 = 100, mm125 = 125, mm135 = 135
        case mm150 = 150, mm180 = 180, mm200 = 200, mm250 = 250, mm280 = 280, mm300 = 300
        public static let standard: [Self] = [.mm14, .mm18, .mm24, .mm28, .mm35, .mm50, .mm65, .mm85, .mm100, .mm135, .mm200]
        public var title: String { "\(rawValue) mm" }
    }

    public enum Aperture: String, Codable, CaseIterable {
        case f12 = "1.2", f14 = "1.4", f2 = "2.0", f28 = "2.8", f4 = "4"
        case f56 = "5.6", f8 = "8", f11 = "11", f16 = "16"
        case f13 = "1.3", f15 = "1.5", f16wide = "1.6", f18 = "1.8", f19 = "1.9"
        case f22wide = "2.2", f23 = "2.3", f25 = "2.5", f26 = "2.6", f3 = "3"
        case f31 = "3.1", f32 = "3.2", f35 = "3.5", f14small = "14", f22 = "22", f32small = "32", f40 = "40"
        public var title: String { "f/\(rawValue)" }
        public var value: Double { Double(rawValue) ?? 4 }
    }

    public var body: Body?
    public var lens: Lens?
    public var focalLength: FocalLength?
    public var aperture: Aperture?
    public var laperPreset: Bool?

    public init(body: Body? = nil, lens: Lens? = nil, focalLength: FocalLength? = nil, aperture: Aperture? = nil,
                laperPreset: Bool? = nil) {
        self.body = body; self.lens = lens; self.focalLength = focalLength; self.aperture = aperture
        self.laperPreset = laperPreset
    }

    private enum CodingKeys: String, CodingKey { case body, lens, focalLength, aperture, laperPreset }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        body = try? values.decodeIfPresent(Body.self, forKey: .body)
        lens = try? values.decodeIfPresent(Lens.self, forKey: .lens)
        focalLength = try? values.decodeIfPresent(FocalLength.self, forKey: .focalLength)
        aperture = try? values.decodeIfPresent(Aperture.self, forKey: .aperture)
        laperPreset = try? values.decodeIfPresent(Bool.self, forKey: .laperPreset)
    }

    public var isAutomatic: Bool { body == nil && lens == nil && focalLength == nil && aperture == nil }

    /// Active 16:9 gate at a fixed 3m focus distance, also used by the renderer.
    public var horizontalViewAngle: Double {
        projection.horizontalViewAngle
    }

    /// Add a request-only instruction. The original editor document and its upstream text stay intact.
    public func applying(to prompt: String) -> String {
        guard !isAutomatic else { return prompt }
        let chinese = prompt.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
        var terms: [String] = []
        if let body {
            let name = "\(bodyTitle(body)) · \(body.format)"
            terms.append(chinese ? "\(name) 风格，\(body.directions.zh)" : "\(name) look, \(body.directions.en)")
        }
        if let lens { terms.append("\(lens.title), " + (chinese ? lens.directions.zh : lens.directions.en)) }
        if let focalLength {
            terms.append(chinese ? "\(focalLength.title) 焦距" : "\(focalLength.title) focal length")
        }
        if let aperture {
            let shallow = usesLaperPresets ? aperture.value < 2.8 : aperture.value <= 2.8
            let deep = aperture.value >= 8
            let depth = chinese ? (shallow ? "浅景深" : deep ? "深景深" : "适中景深")
                                : (shallow ? "shallow depth of field" : deep ? "deep focus" : "moderate depth of field")
            terms.append("\(stopTitle(aperture)), \(depth)")
        }
        let instruction = chinese
            ? "摄影指导：\(terms.joined(separator: "；"))。"
            : "Camera direction: \(terms.joined(separator: "; "))."
        return prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? instruction : prompt + "\n\n" + instruction
    }

    public static var previewSceneURL: URL? { previewResourceURL("reference.jpg") }

    public static func equipmentPortraitURL(_ name: String) -> URL? {
        previewResourceURL("Equipment/\(name).png")
    }

    public static func previewResourceURL(_ name: String) -> URL? {
        let file = "CanvasCinema/\(name)"
        let path = "ClipSlots_ClipSlotsKit.bundle/Resources/\(file)"
        let bundle = ClipSlotsResourceBundle.bundle
        let executableDirectory = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        return [
            Bundle.main.resourceURL?.appendingPathComponent(path),
            bundle?.resourceURL?.appendingPathComponent(file),
            bundle?.bundleURL.appendingPathComponent("Resources/\(file)"),
            executableDirectory?.appendingPathComponent(path)
        ].compactMap { $0 }.first { FileManager.default.isReadableFile(atPath: $0.path) }
    }
}
