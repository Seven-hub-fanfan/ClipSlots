import SwiftUI
import ClipSlotsKit

struct CanvasByteArtistParameterPanel: View {
    let spec: ByteArtistQuickParameters
    let fields: [String: String]
    let edit: (String?, (inout [String: String]) -> Void) -> Void
    let advanced: () -> Void
    @State private var width = ""
    @State private var height = ""
    @State private var videoTime = ""

    private var ratio: String {
        Self.summary(spec: spec, fields: fields).ratio
    }
    static func summary(spec: ByteArtistQuickParameters, fields: [String: String]) -> (ratio: String, label: String) {
        let size = spec.kind == .image ? spec.value("size", fields: fields).uppercased()
            : spec.value("resolution", fields: fields)
        let pixels = spec.kind == .image ? spec.dimensions(spec.value("size", fields: fields)) : nil
        let ratio = spec.kind == .video ? spec.value("aspect_ratio", fields: fields)
            : (pixels.map { "\($0.width):\($0.height)" } ?? spec.selectedImageRatio(fields))
        let shownRatio = pixels == nil ? ratio : ""
        let chips = [shownRatio == "adaptive" ? "自适应" : shownRatio, size].filter { !$0.isEmpty }
        return (ratio, chips.isEmpty ? "参数" : chips.joined(separator: " · "))
    }
    private var timeKey: String? {
        ["duration", "frames"].first { spec.properties[$0] != nil }
    }
    private var dimensionText: String { "\(width)x\(height)" }

    var body: some View {
        panel.onAppear {
            if let dimension = spec.dimensions(value("size")) {
                width = String(dimension.width); height = String(dimension.height)
            }
            videoTime = timeKey.map(value) ?? ""
        }
    }

    private func value(_ key: String) -> String { spec.value(key, fields: fields) }
    private func set(_ key: String, _ value: String, presentationRatio: String? = nil) {
        edit(presentationRatio) { $0[key] = value }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if spec.kind == .image {
                CanvasSizePresetGrid(qualities: spec.areaSizes,
                    ratios: spec.supportsImageRatio ? ByteArtistQuickParameters.ratios : [],
                    quality: value("size"), ratio: spec.selectedImageRatio(fields), allowAdaptive: true,
                    pickQuality: { set("size", $0) }, pickRatio: { selected in
                        edit(selected) {
                            if spec.dimensions(value("size")) != nil, let area = spec.areaSizes.last { $0["size"] = area }
                            spec.setImageRatio(selected, fields: &$0)
                        }
                    })
                if let limits = spec.dimensionLimits {
                    DisclosureGroup(localizedContent: { _ in "精确尺寸 · \(limits.lowerBound)–\(limits.upperBound) px" }) {
                        HStack(spacing: 6) {
                            TextField(localized: "宽", text: $width).accessibilityIdentifier("canvas-ba-width")
                            Text("×")
                            TextField(localized: "高", text: $height).accessibilityIdentifier("canvas-ba-height")
                            Button(localized: "应用") {
                                guard let size = spec.dimensions(dimensionText) else { return }
                                edit("\(size.width):\(size.height)") {
                                    $0["size"] = dimensionText
                                    spec.setImageRatio("", fields: &$0)
                                }
                            }.disabled(spec.dimensions(dimensionText) == nil)
                        }.textFieldStyle(.roundedBorder)
                    }
                }
                if !spec.choices("output_format").isEmpty {
                    section("输出格式", values: spec.choices("output_format"), selected: value("output_format")) { set("output_format", $0) }
                }
            } else {
                if !spec.choices("resolution").isEmpty {
                    section("分辨率", values: spec.choices("resolution"), selected: value("resolution")) { set("resolution", $0) }
                }
                if !spec.choices("aspect_ratio").isEmpty {
                    aspectSection(spec.choices("aspect_ratio"), selected: ratio) {
                        set("aspect_ratio", $0, presentationRatio: $0)
                    }
                }
                if let timeKey {
                    HStack {
                        AppLocalizedText(timeKey == "frames" ? "帧数" : "时长")
                        TextField("", text: $videoTime).textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("canvas-ba-time-value")
                        Button(localized: "应用") { set(timeKey, videoTime) }
                            .disabled((try? ByteArtistContract.validateField(videoTime, schema: spec.properties[timeKey] ?? .null)) == nil)
                    }
                }
                if spec.properties["with_audio"] != nil {
                    Toggle(localized: "生成音频", isOn: Binding(get: { value("with_audio") == "true" },
                        set: { set("with_audio", $0 ? "true" : "false") }))
                }
            }
            Divider().overlay(CreativeMenuStyle.border)
            Button(action: advanced) {
                Label(localized: "BA 输入与任务", systemImage: "slider.horizontal.3")
            }.buttonStyle(.plain).foregroundColor(CanvasSkin.chromeInkDim)
        }
        .canvasGenerationParameterCard()
    }

    private func section(_ name: String, values: [String], selected: String, choose: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AppLocalizedText(name).foregroundColor(CanvasSkin.chromeInkDim)
            HStack(spacing: 4) {
                ForEach(values, id: \.self) { entry in
                    Button { choose(entry) } label: {
                        Text(entry.uppercased()).font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity).frame(height: 30)
                            .background(selected == entry ? CreativeMenuStyle.hover : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityIdentifier("canvas-ba-parameter-\(entry)")
                        .accessibilityAddTraits(selected == entry ? .isSelected : [])
                }
            }.padding(3).background(CanvasSkin.subtleFill, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func aspectSection(_ values: [String], selected: String, choose: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AppLocalizedText("比例").foregroundColor(CanvasSkin.chromeInkDim)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 4) {
                ForEach(values, id: \.self) { value in
                    Button { choose(value) } label: {
                        VStack(spacing: 4) {
                            CanvasAspectGlyph(ratio: value, size: 17)
                            AppLocalizedText(value.isEmpty || value == "adaptive" ? "自适应" : value)
                                .font(.system(size: 10))
                        }
                        .frame(maxWidth: .infinity).frame(height: 42)
                        .background(selected == value ? CreativeMenuStyle.hover : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityIdentifier("canvas-ba-ratio-\(value)")
                        .accessibilityAddTraits(selected == value ? .isSelected : [])
                }
            }.padding(4).background(CanvasSkin.subtleFill, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
