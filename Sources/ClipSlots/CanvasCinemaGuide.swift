import AppKit
import SwiftUI
import ClipSlotsKit

struct CanvasCinemaGuideTrigger: View {
    let expanded: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            CanvasFilmArtwork.image("Trigger")
                .frame(width: 17, height: 17)
                .frame(width: 32, height: 32)
                .background(hovering || expanded ? CanvasSkin.subtleFill : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .localizedHelp("影视指导")
        .localizedAccessibilityLabel("影视指导")
        .accessibilityIdentifier("canvas-cinema-guide")
        .canvasControlRegion("composer-cinema-guide")
    }
}

extension CanvasFilmTool {
    var controlID: String { self == .camera ? "lens" : rawValue }
    var icon: String {
        switch self {
        case .style: return "film"; case .palette: return "paintpalette.fill"; case .composition: return "viewfinder"
        case .rhythm: return "waveform"; case .camera: return "camera.aperture"
        }
    }
}

struct CanvasCinemaGuideRibbon: View {
    static let height: CGFloat = 56
    let node: CanvasNode
    let tools: [CanvasFilmTool]
    let onOpen: (CanvasFilmTool) -> Void
    let onClear: (CanvasFilmTool) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(tools) { tool in
                CanvasFilmRibbonTile(tool: tool, preset: node.filmDirection?[tool],
                                     optics: tool == .camera ? node.cinemaOptics : nil,
                                     rig: tool == .camera ? node.libTVCamera : nil,
                                     open: { onOpen(tool) }, clear: { onClear(tool) })
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .canvasControlRegion("composer-cinema-strip")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("canvas-cinema-guide-strip")
    }

}

private struct CanvasFilmRibbonTile: View {
    let tool: CanvasFilmTool
    let preset: CanvasFilmPreset?
    let optics: CanvasCinemaOptics?
    let rig: CanvasLibTVCamera?
    let open: () -> Void
    let clear: () -> Void
    @State private var hovering = false
    @State private var settled = false
    private var selected: Bool { preset != nil || optics != nil || rig != nil }
    private var title: String? {
        if let preset { return preset.name }
        if let rig { return rig.title }
        guard let optics else { return nil }
        let fields = [optics.body.map(optics.bodyTitle), optics.lens?.title, optics.focalLength.map { "\($0.rawValue)mm" },
                      optics.aperture.map(optics.stopTitle)]
        let result = fields.compactMap { $0 }.joined(separator: " · ")
        return result.isEmpty ? nil : result
    }

    var body: some View {
        Button { settled = false; open() } label: {
            HStack(spacing: 8) {
                if let preset {
                    CanvasFilmPreview(preset: preset).frame(width: 42, height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                } else {
                    CanvasFilmArtwork.image(tool.rawValue.capitalized)
                        .frame(width: tool == .camera ? 34 : 42, height: 32)
                        .opacity(selected ? 1 : 0.7)
                }
                Group {
                    if let title { Text(verbatim: title) }
                    else { AppLocalizedText(tool.title) }
                }
                .lineLimit(1)
                .font(.system(size: 12))
                .foregroundStyle(selected ? CanvasSkin.chromeInk : CanvasSkin.chromeInkDim)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 8).padding(.trailing, 10)
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .localizedAccessibilityLabel(tool.title)
        .accessibilityValue(title ?? "")
        .accessibilityIdentifier("canvas-cinema-guide-\(tool.controlID)")
        .background(CanvasSkin.tone(hovering ? 0xe1e1df : 0xe6e6e5,
                                    hovering ? 0x343434 : 0x2c2c2c), in: RoundedRectangle(cornerRadius: 16))
        .overlay(alignment: .trailing) {
            if selected && hovering {
                Button { settled = false; clear() } label: {
                    Image(systemName: "xmark").font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 16, height: 16).background(.black.opacity(0.53), in: Circle())
                        .frame(width: 24, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.trailing, 3)
                .localizedAccessibilityLabel("清除")
                .accessibilityIdentifier("canvas-cinema-clear-\(tool.controlID)")
            }
        }
        .overlay(alignment: .top) {
            if selected && settled {
                preview.frame(width: 200, height: 112)
                    .background(CanvasSkin.tone(0xffffff, 0x202020))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(CanvasSkin.border))
                    .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
                    .offset(y: -120)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .zIndex(settled ? 2 : 0)
        .onHover { hovering = $0 }
        .task(id: hovering) {
            settled = false
            guard hovering, selected else { return }
            try? await Task.sleep(nanoseconds: 60_000_000)
            if !Task.isCancelled { settled = true }
        }
    }

    @ViewBuilder private var preview: some View {
        if let rig {
            VStack(alignment: .leading, spacing: 5) {
                cameraValue("camera.fill", rig.selected(.camera)?.name)
                cameraValue("video.fill", rig.selected(.lens)?.name)
                cameraValue("viewfinder", rig.selected(.focal)?.name)
                cameraValue("camera.aperture", rig.selected(.aperture)?.name)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        } else if let optics {
            VStack(alignment: .leading, spacing: 5) {
                cameraValue("camera.fill", optics.body.map(optics.bodyTitle))
                cameraValue("video.fill", optics.lens?.title)
                cameraValue("viewfinder", optics.focalLength.map { "\($0.rawValue)mm" })
                cameraValue("camera.aperture", optics.aperture.map(optics.stopTitle))
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        } else if let preset {
            CanvasFilmPreview(preset: preset, motion: tool == .rhythm, guideLines: true)
        }
    }

    private func cameraValue(_ icon: String, _ value: String?) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).frame(width: 14)
            Text(verbatim: value ?? "Auto").lineLimit(1)
        }.font(.system(size: 12)).frame(height: 17)
    }
}

struct CanvasCinemaLensPanel: View {
    static var surface: Color { CanvasSkin.tone(0xf7f7f6, 0x161616) }
    let width: CGFloat
    let maxHeight: CGFloat
    let onCancel: () -> Void
    let onApply: (CanvasCinemaOptics) -> Void
    @State private var draft: CanvasCinemaOptics
    @State private var baseline: CanvasCinemaOptics?
    @State private var split: CGFloat = 0.5
    @State private var showOpticalInfo = false
    @State private var nearScene = false
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    private var language: AppInterfaceLanguage { AppInterfaceLanguage.resolve(languageRaw) }
    private var scene: CanvasCinemaRenderer.Scene { nearScene ? .closeUp : .reference }
    private var projection: CanvasCinemaProjection { .init(optics: draft, focusMetres: scene.focusMetres) }
    private var bodyChoices: [CanvasCinemaOptics.Body?] {
        choicesIncludingSelection(CanvasCinemaOptics.Body.allCases, selected: draft.body)
    }
    private var resetSettings: CanvasCinemaOptics { draft.usesLaperPresets ? .laperDefaults : .init() }

    init(settings: CanvasCinemaOptics, width: CGFloat, maxHeight: CGFloat, onCancel: @escaping () -> Void,
         onApply: @escaping (CanvasCinemaOptics) -> Void) {
        _draft = State(initialValue: settings)
        self.width = width
        self.maxHeight = maxHeight
        self.onCancel = onCancel
        self.onApply = onApply
    }

    var body: some View {
        let height = min(maxHeight, max(372, width * 0.647))
        let scale = min(width / 970, height / 627)
        let monitorWidth = min(width * 0.458, height * 0.717)
        let bezel = monitorWidth * 0.022
        let monitorHeight = (monitorWidth - 2 * bezel) * 9 / 16 + 2 * bezel
        let monitorTop = height * 0.114
        let columnsHeight = height * 0.312
        ZStack(alignment: .top) {
            HStack {
                AppLocalizedText("相机设置").font(.system(size: max(13, 14 * scale), weight: .semibold))
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark").font(.system(size: max(10, 12 * scale), weight: .medium))
                        .foregroundStyle(CanvasSkin.tone(0x595959, 0xb7b7b7))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .localizedAccessibilityLabel("关闭")
                .accessibilityIdentifier("canvas-cinema-cancel")
            }
            .padding(.horizontal, max(13, 20 * scale))
            .position(x: width / 2, y: height * 0.044 + 2)

            monitor(width: monitorWidth, bezel: bezel)
                .position(x: width / 2, y: monitorTop + monitorHeight / 2)

            CanvasCinemaCameraThumbnails(bodies: bodyChoices,
                                         index: choiceIndex(bodyChoices, selection: $draft.body),
                                         width: width * 0.157, height: monitorHeight * 0.95)
                .id(bodyChoices)
                .position(x: width * 0.167, y: monitorTop + monitorHeight / 2)

            let meterHeight = monitorHeight * 0.91
            CanvasCinemaAperturePreview(optics: draft, projection: projection, height: meterHeight)
                .frame(width: width * 0.169, height: meterHeight)
                .position(x: width * 0.844, y: monitorTop + monitorHeight / 2)

            selectors(columnWidth: width * 0.222, cardHeight: height * 0.142, scale: scale)
                .frame(height: columnsHeight)
                .position(x: width / 2, y: height * 0.577 + columnsHeight / 2)

            footer(scale: scale)
                .padding(.horizontal, max(14, 17 * scale))
                .position(x: width / 2, y: height * 0.947)
        }
        .frame(width: width, height: height)
        .foregroundStyle(CanvasSkin.chromeInk)
        .background(Self.surface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("canvas-cinema-lens-panel")
    }

    private func translate(_ key: String) -> String { AppInterfaceStrings.text(key, language: language) }

    private func selectors(columnWidth: CGFloat, cardHeight: CGFloat, scale: CGFloat) -> some View {
        HStack(spacing: 0) {
            wheel("相机", symbol: "camera.fill", id: "body", choices: CanvasCinemaOptics.Body.allCases,
                  selection: $draft.body, title: { draft.bodyTitle($0) }, width: columnWidth, height: cardHeight, scale: scale,
                  style: .equipment, picture: { CanvasCinemaPortraits.image($0.portraitID) })
            wheel("镜头", symbol: "video.fill", id: "lens", choices: CanvasCinemaOptics.Lens.allCases,
                  selection: Binding(get: { draft.lens }, set: { draft.selectLens($0) }),
                  title: \.title, width: columnWidth, height: cardHeight, scale: scale,
                  style: .equipment, picture: { CanvasCinemaPortraits.image($0.rawValue) })
            wheel("焦段", symbol: "viewfinder", id: "focal", choices: draft.focalChoices,
                  selection: Binding(get: { draft.focalLength }, set: { value in
                      if value.map({ draft.focalChoices.contains($0) }) ?? true { draft.selectFocal(value) }
                  }), title: { "\($0.rawValue)mm" }, width: columnWidth, height: cardHeight, scale: scale,
                  style: .specification)
            wheel("光圈", symbol: "camera.aperture", id: "aperture", choices: draft.apertureChoices,
                  selection: Binding(get: { draft.aperture }, set: { value in
                      if value.map({ draft.apertureChoices.contains($0) }) ?? true { draft.aperture = value }
                  }), title: { draft.stopTitle($0) }, width: columnWidth, height: cardHeight, scale: scale,
                  style: .specification)
        }
        .overlay {
            Canvas { context, size in
                var path = Path()
                for i in 1...3 {
                    let x = columnWidth * CGFloat(i)
                    path.move(to: .init(x: x, y: size.height * 0.23))
                    path.addLine(to: .init(x: x, y: size.height * 0.83))
                }
                context.stroke(path, with: .color(CanvasSkin.tone(0xd8d8d6, 0x303030)), lineWidth: 0.8)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func footer(scale: CGFloat) -> some View {
        HStack(spacing: 4) {
            Button { draft = resetSettings; nearScene = false; baseline = nil } label: {
                Image(systemName: "arrow.counterclockwise").frame(width: 30, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(draft == resetSettings && !nearScene && baseline == nil)
            .localizedHelp("重置相机").localizedAccessibilityLabel("重置相机")
            .accessibilityIdentifier("canvas-cinema-reset")
            Button {
                if baseline != nil { baseline = nil }
                else { split = 0.5; baseline = draft }
            } label: {
                Image(systemName: baseline == nil ? "rectangle.split.2x1" : "rectangle.split.2x1.fill")
                    .frame(width: 30, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .localizedHelp(baseline == nil ? "锁定 A" : "结束对比")
            .localizedAccessibilityLabel(baseline == nil ? "锁定 A" : "结束对比")
            .accessibilityIdentifier("canvas-cinema-pin")
            Spacer()
            Button(localized: "确认") { onApply(draft) }
                .buttonStyle(.plain)
                .font(.system(size: max(12, 14 * scale), weight: .medium))
                .foregroundStyle(CanvasSkin.tone(0xffffff, 0x131313))
                .frame(width: max(56, 72 * scale), height: max(30, 34 * scale))
                .background(CanvasSkin.tone(0x222222, 0xfdfdfd), in: RoundedRectangle(cornerRadius: max(8, 10 * scale)))
                .contentShape(Rectangle())
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("canvas-cinema-apply")
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(CanvasSkin.chromeInkDim)
    }

    private func monitor(width: CGFloat, bezel: CGFloat) -> some View {
        let pictureWidth = width - 2 * bezel
        return preview(radius: width * 0.067)
            .frame(width: pictureWidth, height: pictureWidth * 9 / 16)
            .padding(bezel)
            .background(.black, in: RoundedRectangle(cornerRadius: width * 0.087, style: .continuous))
    }

    private func preview(radius: CGFloat) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                CanvasCinemaScene(optics: draft, scene: scene, size: size)
                    .accessibilityIdentifier("canvas-cinema-live-frame")
                if let baseline {
                    CanvasCinemaScene(optics: baseline, scene: scene, size: size)
                        .mask(alignment: .leading) { Rectangle().frame(width: size.width * split) }
                    comparisonHandle(size: size)
                    HStack {
                        badge("A · \(baseline.body.map(baseline.bodyTitle) ?? translate("自动"))")
                        Spacer()
                        badge("B · \(draft.body.map(draft.bodyTitle) ?? translate("自动"))")
                    }
                    .padding(11)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                }
                viewfinderStatus(width: size.width)
                    .padding(size.width * 0.024)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("canvas-cinema-preview")
    }

    private func viewfinderStatus(width: CGFloat) -> some View {
        let angle = Int(projection.horizontalViewAngle.rounded())
        let compact = width < 240
        let height = max(14, width * 0.071)
        let shape = RoundedRectangle(cornerRadius: height / 2, style: .circular)
        return HStack(spacing: compact ? 3 : 7) {
            Text("16:9").padding(.horizontal, 3)
                .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
            Spacer(minLength: 1)
            Text(verbatim: draft.focalLength.map { "\($0.rawValue)mm" } ?? "Auto")
            Spacer(minLength: 1)
            Text(verbatim: draft.aperture.map(draft.stopTitle) ?? "Auto")
                .accessibilityIdentifier("canvas-cinema-stop-readout")
            Spacer(minLength: 1)
            Text("\(angle)°\(compact ? "" : " FOV")")
                .accessibilityIdentifier("canvas-cinema-fov")
            if !compact {
                Spacer(minLength: 1)
                Button { nearScene.toggle() } label: { Text(nearScene ? "0.5m" : "1.5m") }
                    .buttonStyle(.plain)
                    .help("切换人像与近摄预览")
                    .accessibilityIdentifier("canvas-cinema-scene-distance")
            }
            Button { showOpticalInfo.toggle() } label: {
                Image(systemName: "info.circle").frame(width: compact ? 11 : 14)
            }
            .buttonStyle(.plain)
            .localizedAccessibilityLabel("光学模拟")
            .accessibilityIdentifier("canvas-cinema-optical-info")
            .popover(isPresented: $showOpticalInfo) { opticalInfo }
        }
        .font(.system(size: min(11, max(6, width * 0.021)), weight: .medium, design: .monospaced))
        .lineLimit(1).minimumScaleFactor(0.7)
        .foregroundStyle(.white)
        .padding(.horizontal, max(5, width * 0.029))
        .frame(height: height)
        .background(.ultraThinMaterial.opacity(0.72), in: shape)
        .background(.black.opacity(0.32), in: shape)
        .overlay(shape.strokeBorder(.white.opacity(0.15)).allowsHitTesting(false))
        .environment(\.colorScheme, .dark)
    }

    private var opticalInfo: some View {
        return VStack(alignment: .leading, spacing: 10) {
            Text("光学模拟").font(.headline)
            Text(String(format: "有效画幅 %.2f × %.2f mm · %@ · %.1fm 对焦",
                        projection.gateWidth, projection.gateHeight,
                        projection.squeeze == 2 ? "2× 变形 / 16:9 裁切" : "球面 / 16:9 裁切", projection.focusMetres))
            Text("取景和离焦按薄透镜模型计算。人像示例由对焦主体和背景图层组成；超出样片取景范围时延展边缘。A/B 使用同一机位与曝光。")
            Text("景深范围采用画幅对角线 / 1500 的弥散圈标准。")
            Button(nearScene ? "返回人像预览" : "查看近摄预览") { nearScene.toggle(); showOpticalInfo = false }
            if let body = draft.body {
                Text(body.specificationNote)
                if let url = URL(string: body.specificationURL) { Link(body.title + " · 规格来源", destination: url) }
            }
            if let lens = draft.lens {
                Text(lens.specificationNote)
                if lens.usesTStops && !draft.usesLaperPresets {
                    Text("T 值用于曝光；未知透过率时暂以 f = T 估算景深，不能视作实测光瞳。")
                }
                if let url = URL(string: lens.specificationURL) { Link(lens.title + " · 规格来源", destination: url) }
            }
            Text("色彩、眩光、旋转散景和胶片颗粒为风格近似，未使用厂商 LUT 或实测 PSF。组合未校验卡口、像场覆盖、暗角或实际录制模式。")
            if draft.usesLaperPresets {
                AppLocalizedText {
                    $0 == .english
                        ? "Camera, lens, focal length, and aperture are set independently. The viewfinder uses the values you select, even if the lens does not support them."
                        : "机身、镜头、焦段和光圈可独立选择。即使镜头不支持所选档位，取景器也会按选定值模拟。"
                }
                .accessibilityIdentifier("canvas-cinema-independent-settings-info")
            } else if draft.isHistoricalCombination {
                Text("当前保留旧项目的自由参数组合；重新选择镜头后按系列规格联动。")
            }
        }
        .font(.system(size: 12))
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .padding(18).frame(width: 360)
    }

    private func comparisonHandle(size: CGSize) -> some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(.clear).contentShape(Rectangle())
            Rectangle().fill(.white.opacity(0.88)).frame(width: 1)
                .offset(x: size.width * split)
                .allowsHitTesting(false)
            Image(systemName: "chevron.left.chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(.black.opacity(0.7), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.4)))
                .position(x: size.width * split, y: size.height / 2)
                .allowsHitTesting(false)
        }
        .gesture(DragGesture(minimumDistance: 0).onChanged {
            split = max(0.05, min(0.95, $0.location.x / max(1, size.width)))
        })
        .accessibilityElement()
        .localizedAccessibilityLabel("对比分割线")
        .accessibilityValue("\(Int(split * 100))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: split = min(0.95, split + 0.05)
            case .decrement: split = max(0.05, split - 0.05)
            @unknown default: break
            }
        }
        .accessibilityIdentifier("canvas-cinema-split")
    }

    private func badge(_ title: String) -> some View {
        Text(verbatim: title)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.black.opacity(0.58), in: Capsule())
    }

    private func choicesIncludingSelection<Value: Hashable>(_ choices: [Value], selected: Value?) -> [Value?] {
        let available = choices + (selected.map { choices.contains($0) ? [] : [$0] } ?? [])
        return (draft.usesLaperPresets ? [] : [nil]) + available.map(Optional.some)
    }

    private func choiceIndex<Value: Hashable>(_ options: [Value?], selection: Binding<Value?>) -> Binding<Int> {
        Binding(get: { options.firstIndex(of: selection.wrappedValue) ?? 0 }, set: {
            guard options.indices.contains($0) else { return }
            selection.wrappedValue = options[$0]
        })
    }

    private func wheel<Value: Hashable>(
        _ label: String, symbol: String, id: String, choices: [Value], selection: Binding<Value?>,
        title: (Value) -> String, width: CGFloat, height: CGFloat, scale: CGFloat, style: CanvasCinemaWheel.Style,
        picture: ((Value) -> NSImage?)? = nil
    ) -> some View {
        let options = choicesIncludingSelection(choices, selected: selection.wrappedValue)
        let items = options.map {
            guard let value = $0 else { return CanvasCinemaWheelItem(title: "Auto", isAutomatic: true) }
            return CanvasCinemaWheelItem(title: title(value), picture: picture?(value))
        }
        return CanvasCinemaWheel(title: label, symbol: symbol, id: id, items: items, style: style,
                                columnWidth: width, height: height, scale: scale,
                                index: choiceIndex(options, selection: selection), wraps: !draft.usesLaperPresets)
            // A different set of lens detents retires its old input state.
            .id(items.map(\.title))
            .frame(width: width)
    }
}

enum CanvasCinemaPortraits {
    private static let images: [String: NSImage] = {
        let ids = (CanvasCinemaOptics.Body.allCases + [.alexa65]).map(\.portraitID) + CanvasCinemaOptics.Lens.allCases.map(\.rawValue)
        return Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            CanvasCinemaOptics.equipmentPortraitURL(id).flatMap { NSImage(contentsOf: $0) }.map { (id, $0) }
        })
    }()
    static func image(_ id: String) -> NSImage? { images[id] }
}

private struct CanvasCinemaPanelMaterial: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(LinearGradient(colors: [CanvasSkin.tone(0xf0f0ef, 0x272725), CanvasSkin.tone(0xe7e8e6, 0x20201f)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(CanvasSkin.tone(0xc9ccca, 0x50504d), lineWidth: 1))
    }
}

private struct CanvasCinemaAperturePreview: View {
    let optics: CanvasCinemaOptics
    let projection: CanvasCinemaProjection
    let height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var closure: Double {
        let lo = optics.apertureChoices.first?.value ?? 1.2
        let hi = optics.apertureChoices.last?.value ?? 16
        return min(1, max(0, log(projection.fNumber / lo) / max(0.2, log(hi / lo))))
    }
    private var range: (near: Double, far: Double) { projection.depthOfField }
    private var span: Double { range.far - range.near }
    private var depthLabel: String {
        if optics.usesLaperPresets {
            return projection.fNumber < 2.8 ? "浅景深" : projection.fNumber < 8 ? "均衡景深" : "深景深"
        }
        return span < 0.36 ? "浅景深" : span < 1.5 ? "适中景深" : "深景深"
    }
    private var depth: String {
        return String(format: "%.2f–", range.near) + (range.far.isFinite ? String(format: "%.2fm", range.far) : "∞")
    }

    var body: some View {
        let size = min(76, height * 0.35)
        let fraction = 0.07 + 0.88 * (1 - exp(-span / max(0.3, projection.focusMetres)))
        VStack(spacing: 2) {
            CanvasCinemaIris(closure: closure)
                .frame(width: size, height: size)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: closure)
                .padding(.bottom, height * 0.027)
            Text(optics.stopTitle(optics.resolvedAperture))
                .font(.system(size: min(18, height * 0.093), weight: .bold, design: .monospaced))
            AppLocalizedText(depthLabel)
                .font(.system(size: max(7, min(11, height * 0.059)), weight: .medium))
                .foregroundStyle(CanvasSkin.chromeInkDim).lineLimit(1)
            Spacer(minLength: 4)
            CanvasCinemaDepthBand(fraction: fraction)
                .frame(height: height * 0.17)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: fraction)
        }
        .padding(.horizontal, height * 0.069).padding(.vertical, height * 0.081)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CanvasCinemaPanelMaterial())
        .help(depth)
        .accessibilityElement(children: .ignore)
        .localizedAccessibilityLabel("光圈")
        .accessibilityValue("\(optics.stopTitle(optics.resolvedAperture)), \(depth)")
        .accessibilityIdentifier("canvas-cinema-aperture-meter")
    }
}

struct CanvasCinemaIris: View, Animatable {
    var closure: Double
    var animatableData: Double {
        get { closure }
        set { closure = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let ring = size.width * 0.445
            let opening = ring * CGFloat(0.85 - 0.65 * closure)
            func point(_ angle: Double, _ radius: CGFloat) -> CGPoint {
                CGPoint(x: center.x + CGFloat(cos(angle)) * radius, y: center.y + CGFloat(sin(angle)) * radius)
            }
            func circle(_ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
            }
            context.fill(circle(ring * 0.92), with: .radialGradient(
                Gradient(colors: [CanvasSkin.tone(0xcacac8, 0x545454), CanvasSkin.tone(0xaaaaa8, 0x282828)]),
                center: center, startRadius: opening, endRadius: ring))
            context.stroke(circle(ring * 1.06), with: .color(CanvasSkin.chromeInkDim.opacity(0.28)), lineWidth: 0.9)
            context.stroke(circle(ring * 0.92), with: .color(CanvasSkin.chromeInkDim.opacity(0.53)), lineWidth: 1)
            for i in 0..<9 {
                let angle = Double(i) * 2 * .pi / 9 + closure * 0.58
                var blade = Path()
                blade.move(to: point(angle, opening))
                blade.addQuadCurve(to: point(angle + 0.87 + closure * 0.23, ring * 0.92),
                                  control: point(angle + 0.40, (opening + ring) / 2))
                context.stroke(blade, with: .color(CanvasSkin.chromeInkDim.opacity(0.78)), lineWidth: 1)
            }
            context.fill(circle(opening), with: .color(CanvasSkin.tone(0xdadad7, 0x0d0d0d)))
            context.stroke(circle(opening), with: .color(CanvasSkin.chromeInk.opacity(0.86)), lineWidth: 1.6)
        }
        .accessibilityHidden(true)
    }
}

struct CanvasCinemaDepthBand: View, Animatable {
    var fraction: Double
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let band = size.width * fraction
            let mid = size.width / 2
            var cone = Path()
            cone.move(to: .init(x: 2, y: size.height / 2))
            cone.addLine(to: .init(x: size.width - 2, y: 2))
            cone.addLine(to: .init(x: size.width - 2, y: size.height - 2))
            cone.closeSubpath()
            context.stroke(cone, with: .color(CanvasSkin.chromeInkDim.opacity(0.25)), lineWidth: 0.7)
            let zone = CGRect(x: mid - band / 2, y: 0, width: band, height: size.height)
            context.fill(Path(zone), with: .color(CanvasSkin.chromeInkDim.opacity(0.24)))
            for x in [zone.minX, zone.maxX] {
                context.fill(Path(CGRect(x: x, y: 0, width: 0.75, height: size.height)),
                             with: .color(CanvasSkin.chromeInkDim.opacity(0.48)))
            }
            context.fill(Path(roundedRect: CGRect(x: mid - 0.8, y: 4, width: 1.6, height: size.height - 8),
                              cornerRadius: 0.8), with: .color(CanvasSkin.chromeInk))
        }
        .background(CanvasSkin.tone(0xdedfdc, 0x111111), in: RoundedRectangle(cornerRadius: 5))
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(CanvasSkin.chromeInkDim.opacity(0.1)))
        .accessibilityHidden(true)
    }
}

private struct CanvasCinemaScene: View {
    let optics: CanvasCinemaOptics
    let scene: CanvasCinemaRenderer.Scene
    let size: CGSize
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color(white: 0.07)
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
                    .frame(width: size.width, height: size.height)
            }
            if image == nil && !failed {
                ProgressView().controlSize(.small).padding(8)
                    .background(.black.opacity(0.45), in: Circle())
            }
            if failed {
                Text("光学预览暂不可用").font(.system(size: 11)).foregroundStyle(.white)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .accessibilityHidden(true)
        .task(id: CanvasCinemaRenderer.Request(optics: optics, scene: scene)) {
            failed = false
            do {
                let quick = try await CanvasCinemaRenderer.shared.frame(.init(optics: optics, scene: scene, refined: false))
                try Task.checkCancellation()
                image = quick.image
                try await Task.sleep(nanoseconds: 75_000_000)
                let final = try await CanvasCinemaRenderer.shared.frame(.init(optics: optics, scene: scene))
                try Task.checkCancellation()
                image = final.image
            } catch is CancellationError {
                // A newer request owns the view; keep the last frame visible.
            } catch {
                image = nil; failed = true
                NSLog("[CinemaPreview] %@", String(describing: error))
            }
        }
    }
}
