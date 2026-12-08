import Foundation

extension CanvasCinemaOptics.Body {
    public var portraitID: String {
        switch self {
        case .alexa35: return "arri_alexa_35"
        case .miniLF: return "arri_alexa_mini_lf"
        case .vRaptor: return "red_v_raptor_8k"
        case .venice2: return "sony_venice_2"
        case .dxl2: return "panavision_dxl2"
        case .imax: return "imax_70mm"
        case .kodak5219: return "kodak_35mm_5219"
        case .super16: return "arriflex_416_16mm"
        case .panaflex: return "panavision_panaflex"
        case .fx6: return "sony_fx6"
        case .sl2s: return "leica_sl2s"
        case .x2d: return "hasselblad_x2d"
        case .alexa65: return "alexa65"
        }
    }
    public var sensorHeight: Double {
        switch self {
        case .alexa35: return 19.22
        case .miniLF: return 25.54
        case .vRaptor, .dxl2: return 21.60
        case .venice2, .sl2s: return 24
        case .imax: return 51.61
        case .kodak5219, .panaflex: return 18.70
        case .super16: return 7.50
        case .fx6: return 18.8
        case .x2d: return 32.9
        case .alexa65: return 25.59
        }
    }
    public var isFilm: Bool { [.imax, .kodak5219, .super16, .panaflex].contains(self) }
    public var specificationNote: String {
        switch self {
        case .kodak5219: return "5219 是胶片型号；采用 Super 35 四齿孔片门假设。"
        case .panaflex: return "采用 Super 35 四齿孔片门假设，实际片门需按机型配置确认。"
        case .imax: return "采用 SMPTE ST 417 的 65mm、15齿孔摄影片门；70mm 为发行格式名称。"
        case .fx6: return "35.7 × 18.8mm 来自租赁资料，模式有效面积未校准。"
        case .venice2, .sl2s: return "采用标称全画幅参考面积；实际录制模式可能裁切。"
        case .x2d: return "采用静态照片传感器面积，X2D 本身不支持视频录制。"
        default: return "采用公布的传感器／摄影片门尺寸，再裁切为 16:9。"
        }
    }
    public var specificationURL: String {
        switch self {
        case .alexa35: return "https://www.arri.com/en/camera-systems/cameras/alexa-35"
        case .miniLF: return "https://www.arri.com/en/camera-systems/cameras/alexa-mini-lf"
        case .alexa65: return "https://www.arri.com/en/camera-systems/cameras/alexa-65"
        case .vRaptor: return "https://docs.red.com/955-0199/955-0199_V1.3_Rev-A_RED_PS_V-RAPTOR_8K_VV_Operation_Guide/Content/C_TechSpecs/Specs_V-RAPTOR.htm"
        case .dxl2: return "https://en-gb.panavision.com/camera-and-optics/optics/product-detail/dxl2-millennium-dxl2"
        case .venice2: return "https://pro.sony/en_AU/products/digital-cinema-cameras/venice2"
        case .fx6: return "https://pro.sony/en_GB/products/handheld-camcorders/ilme-fx6"
        case .sl2s: return "https://leica-camera.com/en-int/photography/cameras/sl/sl2-s"
        case .x2d: return "https://store-eu.hasselblad.com/en-uk/products/x2d-100c"
        case .imax: return "https://doi.org/10.5594/SMPTE.ST417.2009"
        case .super16: return "https://www.arri.com/en/camera-systems/cameras/legacy-camera-systems/arriflex-416"
        case .kodak5219: return "https://www.kodak.com/en/motion/product/camera-films/500t-5219-7219/"
        case .panaflex: return "https://www.panavision.com/camera-and-optics/cameras/product-detail/panaflex-platinum"
        }
    }
}

extension CanvasCinemaOptics.Lens {
    public var squeeze: Double { [.anamorphic, .masterAnamorphic, .cSeries, .orion].contains(self) ? 2 : 1 }
    public var usesTStops: Bool { self != .helios && self != .probe }
    public var focalLengths: [CanvasCinemaOptics.FocalLength] {
        let mm: [Int]
        switch self {
        case .anamorphic: mm = [25,32,40,50,65,75,100,135,180,300]
        case .masterAnamorphic: mm = [28,35,40,50,60,75,100,135,180]
        case .cSeries: mm = [35,40,50,60,75,100,150,180]
        case .clean: mm = [15,18,21,25,29,35,40,50,65,85,100,135,150,200]
        case .summilux: mm = [16,18,21,25,29,35,40,50,65,75,100,135]
        case .orion: mm = [18,21,25,28,32,40,50,65,80,100,135,200]
        case .vintage: mm = [18,24,35,50,55,85]
        case .warm: mm = [12,14,16,18,21,25,27,32,35,40,50,65,75,100,135,150,180,300]
        case .primo70: mm = [14,24,27,35,40,50,65,80,100,125,150,200,250]
        case .helios: mm = [58]
        case .probe: mm = [24]
        case .signature: mm = [12,15,18,21,25,29,35,40,47,58,75,95,125,150,200,280]
        }
        return mm.compactMap(CanvasCinemaOptics.FocalLength.init(rawValue:))
    }
    public func minimumStop(at mm: Int) -> Double {
        switch self {
        case .anamorphic: return mm == 65 ? 2.6 : mm == 180 ? 2.8 : mm == 300 ? 3.5 : 2.3
        case .masterAnamorphic: return mm == 180 ? 2.8 : 1.9
        case .cSeries: return [35:3,40:2.8,50:2.3,60:2.8,75:2.5,100:2.8,150:3.5,180:2.8][mm] ?? 3
        case .clean: return mm == 200 ? 2.2 : [15,150].contains(mm) ? 1.8 : 1.5
        case .summilux: return 1.4
        case .orion: return mm == 135 ? 2.2 : mm == 200 ? 3.2 : 2
        case .vintage: return [18:2.8,24:1.6,35:1.4,50:1.3,55:1.3,85:1.3][mm] ?? 1.4
        case .warm: return mm == 300 ? 2.8 : 2
        case .primo70: return mm == 14 ? 3.1 : mm >= 200 ? 2.8 : 2
        case .helios: return 2
        case .probe: return 14
        case .signature: return mm == 200 ? 2.5 : mm == 280 ? 2.8 : 1.8
        }
    }
    public func maximumStop(at mm: Int) -> Double {
        switch self {
        case .probe: return 40
        case .helios, .orion, .cSeries, .vintage, .primo70: return 16
        case .summilux where mm == 135: return 16
        default: return 22
        }
    }
    public func stops(at mm: Int) -> [CanvasCinemaOptics.Aperture] {
        let minimum = minimumStop(at: mm), maximum = maximumStop(at: mm)
        let conventional: Set<Double> = [1.2,1.4,2,2.8,4,5.6,8,11,16,22,32,40]
        return CanvasCinemaOptics.Aperture.allCases.filter {
            $0.value >= minimum && $0.value <= maximum && (conventional.contains($0.value) || $0.value == minimum)
        }.sorted { $0.value < $1.value }
    }
    /// Unknown counts stay circular. Counts below are confirmed for the family,
    /// except Helios, whose eight-blade count comes from model-specific specialists.
    public var irisBlades: Int {
        switch self {
        case .masterAnamorphic: return 15
        case .orion: return 14
        case .warm, .helios: return 8
        case .probe: return 7
        default: return 0
        }
    }
    public var specificationNote: String {
        switch self {
        case .cSeries: return "35mm 采用官方 T3 条目；另一 T2.3 条目待确认。收小上限未知，预览范围暂到 T16。"
        case .vintage: return "采用 TLS 改装规格，18mm 采用 T2.8 版本；不同批次有差异，收小上限未知，预览暂到 T16。"
        case .primo70: return "收小上限与叶片数未核实，预览范围暂到 T16。"
        case .anamorphic: return "采用 Cooke S35 规格；官方叶片数相互矛盾，预览采用圆形光瞳。"
        case .probe: return "固定 24mm、f/14–40。近摄仍为薄透镜示意，未标定探针结构、2:1倍率或有效光圈。"
        case .helios: return "固定 58mm、f/2–16；旋转散景为随离焦和视场变化的风格近似。"
        default: return "焦段与最大光圈按厂商系列规格；未提供实测像差、镀膜与逐焦段 PSF。"
        }
    }
    public var specificationURL: String {
        switch self {
        case .anamorphic: return "https://cookeoptics.com/lens/anamorphic-i/"
        case .masterAnamorphic: return "https://www.zeiss.com/photonics-and-optics/en/cinematography/lenses/arrizeiss.html"
        case .cSeries: return "https://en-gb.panavision.com/camera-and-optics/optics/product-detail/c-c-series"
        case .clean: return "https://www.zeiss.com/photonics-and-optics/en/cinematography/lenses/supreme-prime.html"
        case .summilux: return "https://www.leitz-cine.com/product/summilux-c"
        case .orion: return "https://atlaslensco.com/orion-series/"
        case .vintage: return "https://www.truelens.co.uk/canon-k35"
        case .warm: return "https://cookeoptics.com/lens/s4-i/"
        case .primo70: return "https://www.panavision.com/camera-and-optics/optics/product-detail/primo-70"
        case .helios: return "https://www.zenitcamera.com/archive/lenses/helios-44.html"
        case .probe: return "https://laowalens.com/special-lens-32"
        case .signature: return "https://www.arri.com/en/camera-systems/cine-lenses/signature-prime-lenses"
        }
    }
}

extension CanvasCinemaOptics {
    /// The Laper camera picker uses independent creative parameters.
    /// Older ClipFlow rigs keep their lens-specific physical detents.
    public static let laperDefaults = CanvasCinemaOptics(
        body: .alexa35, lens: .warm, focalLength: .mm35, aperture: .f28, laperPreset: true
    )
    public static let laperApertures: [Aperture] = [.f12, .f14, .f2, .f28, .f4, .f56, .f8, .f11, .f16]
    public var usesLaperPresets: Bool { laperPreset == true }
    public func bodyTitle(_ body: Body) -> String { usesLaperPresets ? body.laperTitle : body.title }

    public var resolvedFocal: FocalLength {
        if usesLaperPresets { return focalLength ?? .mm35 }
        return focalLength ?? lens?.focalLengths.min { abs($0.rawValue - 35) < abs($1.rawValue - 35) } ?? .mm35
    }
    public var resolvedAperture: Aperture {
        if usesLaperPresets { return aperture ?? .f28 }
        return aperture ?? lens?.stops(at: resolvedFocal.rawValue).first(where: { $0.value >= 4 }) ?? .f4
    }
    public var focalChoices: [FocalLength] {
        usesLaperPresets ? FocalLength.standard : lens?.focalLengths ?? FocalLength.standard
    }
    public var apertureChoices: [Aperture] {
        usesLaperPresets ? Self.laperApertures : lens?.stops(at: resolvedFocal.rawValue) ?? Self.laperApertures
    }
    public func stopTitle(_ value: Aperture) -> String {
        if usesLaperPresets {
            return value == .f4 ? "f/4.0" : value == .f8 ? "f/8.0" : value.title
        }
        return lens?.usesTStops == true ? "T\(value.rawValue)" : value.title
    }
    /// Only an explicit user change normalizes values. Decoding never rewrites historical projects.
    public mutating func selectLens(_ value: Lens?) {
        lens = value
        if let focalLength, !focalChoices.contains(focalLength) {
            self.focalLength = focalChoices.min { abs($0.rawValue - focalLength.rawValue) < abs($1.rawValue - focalLength.rawValue) }
        }
        selectFocal(focalLength)
    }
    public mutating func selectFocal(_ value: FocalLength?) {
        focalLength = value
        if let aperture, !apertureChoices.contains(aperture) {
            self.aperture = apertureChoices.min { abs($0.value - aperture.value) < abs($1.value - aperture.value) }
        }
    }
    public var isHistoricalCombination: Bool {
        (focalLength.map { !focalChoices.contains($0) } ?? false) ||
        (aperture.map { !apertureChoices.contains($0) } ?? false) || body == .alexa65
    }
    public var projection: CanvasCinemaProjection { CanvasCinemaProjection(optics: self) }
}

/// Ideal thin-lens geometry. Units exposed here are millimetres and metres.
/// Cine T-stop is used as N only under an explicitly stated unit-transmission assumption.
public struct CanvasCinemaProjection {
    public let gateWidth: Double, gateHeight: Double, focalMM: Double, fNumber: Double, squeeze: Double
    public let focusMetres: Double
    public init(optics: CanvasCinemaOptics, focusMetres: Double = 3) {
        squeeze = optics.lens?.squeeze ?? 1
        let width = optics.body?.sensorWidth ?? 36, height = optics.body?.sensorHeight ?? 24
        gateWidth = min(width, height * (16.0 / 9) / squeeze)
        gateHeight = gateWidth * squeeze / (16.0 / 9)
        focalMM = Double(optics.resolvedFocal.rawValue)
        fNumber = optics.resolvedAperture.value
        self.focusMetres = max(focusMetres, focalMM / 1000 + 0.001)
    }
    public var imageDistanceMM: Double { focalMM * focusMetres * 1000 / (focusMetres * 1000 - focalMM) }
    public var horizontalViewAngle: Double { 2 * atan(gateWidth * squeeze / (2 * imageDistanceMM)) * 180 / .pi }
    public var pupilRadiusMetres: Double { focalMM / (2000 * fNumber) }
    public func circleOfConfusionMM(at depthMetres: Double) -> Double {
        let s = focusMetres * 1000, z = max(0.001, depthMetres) * 1000
        return focalMM * focalMM * abs(z - s) / (fNumber * z * (s - focalMM))
    }
    /// Viewing assumption: acceptable CoC = active gate diagonal / 1500.
    public var depthOfField: (near: Double, far: Double) {
        let c = hypot(gateWidth, gateHeight) / 1500
        let h = focalMM * focalMM / (fNumber * c) + focalMM, s = focusMetres * 1000
        return (h * s / (h + s - focalMM) / 1000,
                h > s - focalMM ? h * s / (h - s + focalMM) / 1000 : .infinity)
    }
}
