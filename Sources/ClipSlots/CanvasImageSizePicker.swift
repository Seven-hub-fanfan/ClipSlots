import SwiftUI
import ClipSlotsKit

struct CanvasImageSizePicker: View {
    let selection: CanvasImageConfiguration.Selection
    var model: CrateModelCatalog.ModelInfo? = nil
    let onPick: (String, String) -> Void
    var body: some View {
        CanvasSizePresetGrid(qualities: CanvasImageConfiguration.qualities(for: model),
            ratios: CanvasImageConfiguration.ratios(for: model), quality: selection.quality,
            ratio: selection.ratio, pickQuality: { onPick(selection.ratio, $0) },
            pickRatio: { onPick($0, selection.quality) })
            .canvasGenerationParameterCard()
    }
}

extension View {
    func canvasGenerationParameterCard(width: CGFloat = 320) -> some View {
        padding(16).frame(width: width)
            .font(.system(size: 12)).foregroundColor(CanvasSkin.chromeInk)
            .background(CanvasSkin.tone(0xffffff, 0x333333).opacity(0.8), in: RoundedRectangle(cornerRadius: 20))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }
}

/// The same panel grid is driven by each provider's own advertised values.
struct CanvasSizePresetGrid: View {
    private typealias TapSkin = CanvasSkin
    let qualities: [String]
    let ratios: [String]
    let quality: String
    let ratio: String
    var allowAdaptive = false
    let pickQuality: (String) -> Void
    let pickRatio: (String) -> Void
    @State private var hovered: String?
    @Namespace private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !qualities.isEmpty {
                AppLocalizedText("画质").font(.system(size: 12, weight: .medium)).foregroundColor(mutedInk)
                HStack(spacing: 4) {
                    ForEach(qualities, id: \.self) { entry in
                    Button { pickQuality(entry) } label: {
                        Text(entry.uppercased()).font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity).frame(height: 32)
                            .background {
                                if quality == entry {
                                    RoundedRectangle(cornerRadius: 6).fill(selectionFill)
                                        .matchedGeometryEffect(id: "quality", in: highlight)
                                        .allowsHitTesting(false)
                                }
                            }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityIdentifier("canvas-image-quality-" + entry)
                        .accessibilityAddTraits(quality == entry ? [.isSelected] : [])
                    }
                }
                .padding(2).background(sectionFill, in: RoundedRectangle(cornerRadius: 8))
            }
            if !ratios.isEmpty {
            HStack {
                AppLocalizedText("比例").font(.system(size: 12, weight: .medium)).foregroundColor(mutedInk)
                if allowAdaptive {
                    Spacer(minLength: 0)
                    Button(localized: "自适应") { pickRatio("") }
                        .buttonStyle(.plain).font(.system(size: 11, weight: ratio.isEmpty ? .semibold : .regular))
                        .foregroundColor(ratio.isEmpty ? TapSkin.chromeInk : mutedInk)
                        .accessibilityAddTraits(ratio.isEmpty ? [.isSelected] : [])
                }
            }.padding(.top, 8)
            HStack(alignment: .top, spacing: 6) {
                tile("1:1", height: 52).frame(width: 56)
                VStack(spacing: 4) {
                    HStack(spacing: 4) {
                        ForEach(Array(CanvasImageConfiguration.ratios[1...4]), id: \.self) { tile($0) }
                    }
                    HStack(spacing: 4) {
                        ForEach(Array(CanvasImageConfiguration.ratios[5...7]), id: \.self) { tile($0) }
                        Color.clear.frame(maxWidth: .infinity).frame(height: 43)
                    }
                }
            }.padding(4).background(sectionFill, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: ratio + "|" + quality)
    }
    private var mutedInk: Color { TapSkin.tone(0x767676, 0x858585) }
    private var sectionFill: Color { TapSkin.tone(0xefefef, 0x3b3b3b).opacity(0.65) }
    private var selectionFill: Color { TapSkin.tone(0xe0e0e0, 0x484848).opacity(0.75) }
    private func tile(_ ratio: String, height: CGFloat = 43) -> some View {
        Button { pickRatio(ratio) } label: {
            VStack(spacing: ratio == "1:1" ? 4 : 2) {
                CanvasAspectGlyph(ratio: ratio, size: ratio == "1:1" ? 20 : 14)
                Text(ratio).font(.system(size: ratio == "1:1" ? 12 : 10))
            }
            .frame(maxWidth: .infinity).frame(height: height)
            .foregroundColor(self.ratio == ratio ? TapSkin.chromeInk : mutedInk)
            .background {
                if self.ratio == ratio {
                    RoundedRectangle(cornerRadius: 6).fill(selectionFill)
                        .matchedGeometryEffect(id: "ratio", in: highlight)
                        .allowsHitTesting(false)
                } else if hovered == ratio {
                    RoundedRectangle(cornerRadius: 6).fill(selectionFill.opacity(0.5))
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .disabled(!ratios.contains(ratio))
            .onHover { if $0 { hovered = ratio } else if hovered == ratio { hovered = nil } }
            .localizedAccessibilityLabel("画面比例 %@", ratio)
            .accessibilityIdentifier("canvas-ratio-" + ratio)
            .accessibilityAddTraits(self.ratio == ratio ? [.isSelected] : [])
    }
}

struct CanvasGenerationCountPicker: View {
    let count: Int
    let onPick: (Int) -> Void
    @State private var hovered: Int?
    var body: some View {
        VStack(spacing: 4) {
            ForEach(1...4, id: \.self) { value in
                Button { onPick(value) } label: {
                    HStack {
                        Text("×\(value)")
                        Spacer()
                        if value == count { Image(systemName: "checkmark") }
                    }.font(.system(size: 12)).padding(.horizontal, 12).frame(height: 30)
                        .background(value == count || hovered == value ? CanvasSkin.subtleFill : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .onHover { hovered = $0 ? value : nil }
                    .localizedAccessibilityLabel("生成 %@ 次", localizedArguments: { language in [String(describing: (value))] })
                    .accessibilityIdentifier("canvas-count-option-\(value)")
            }
        }.padding(4).frame(width: 96)
            .foregroundColor(CanvasSkin.chromeInk)
            .background(CreativeMenuStyle.fill, in: RoundedRectangle(cornerRadius: 12))
    }
}
