import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import ClipSlotsKit

struct PaletteDraft: Identifiable {
    var id = UUID().uuidString
    var name = ""
    var colors = ["#24474B", "#4E776D", "#BFCABC", "#E6B990", "#904A36"]

    init() {}
    init(preset: CanvasFilmPreset) {
        if preset.isCustom == true { id = preset.id }
        name = preset.name
        colors = preset.colors ?? colors
    }
}

struct CanvasFilmPaletteEditor: View {
    let sourceImages: [SlotContent.SlotAttachment]
    let bounds: CGSize
    let save: (CanvasFilmPreset) -> Void
    let cancel: () -> Void
    @State private var draft: PaletteDraft
    @State private var selected = 0
    @State private var hue = 0.5
    @State private var saturation = 0.6
    @State private var brightness = 0.8
    @State private var hex = ""
    @State private var image: NSImage?
    @State private var sampler: CanvasPalettePixels?
    @State private var loading = false
    @State private var importFailure = false
    @State private var showLocal = false
    @State private var pendingSource: UUID?
    @State private var reorder: Int?

    init(draft: PaletteDraft, sourceImages: [SlotContent.SlotAttachment], bounds: CGSize,
         save: @escaping (CanvasFilmPreset) -> Void, cancel: @escaping () -> Void) {
        self.sourceImages = sourceImages.filter(\.canvasIsImageLike)
        self.bounds = bounds
        self.save = save; self.cancel = cancel
        _draft = State(initialValue: draft)
    }

    var body: some View {
        let width = min(784, bounds.width - 22), height = min(598, bounds.height - 24)
        let wheelSize = max(104, min(214, width * 0.31, height - 263))
        return VStack(spacing: 16) {
            HStack {
                Text("配色").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button(action: cancel) { Image(systemName: "xmark").frame(width: 30, height: 30) }
                    .buttonStyle(.plain).accessibilityLabel("关闭")
            }
            HStack(alignment: .top, spacing: 24) {
                sourcePane.frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 14) {
                    wheel.frame(width: wheelSize, height: wheelSize)
                    Slider(value: Binding(get: { brightness }, set: { brightness = $0; updateRGB() }), in: 0...1)
                        .controlSize(.small).accessibilityLabel("明度")
                    HStack {
                        Text("#")
                        TextField("HEX", text: $hex).textFieldStyle(.plain).font(.system(.body, design: .monospaced))
                            .onChange(of: hex) { raw in
                                let clean = raw.trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
                                guard clean.range(of: "^[0-9A-F]{6}$", options: .regularExpression) != nil,
                                      draft.colors.indices.contains(selected), draft.colors[selected] != "#" + clean else { return }
                                draft.colors[selected] = "#" + clean
                                synchronizeColor()
                            }
                        ColorPicker("", selection: Binding(get: {
                            Color(hue: hue, saturation: saturation, brightness: brightness)
                        }, set: { color in
                            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                            let value = CanvasPalettePixels.hex(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
                            draft.colors[selected] = value; synchronizeColor()
                        }), supportsOpacity: false)
                        .labelsHidden()
                    }
                    .padding(8).background(CanvasSkin.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                }.frame(width: wheelSize + 12)
            }
            swatches.frame(height: 74)
            HStack(spacing: 8) {
                TextField("配色名称", text: $draft.name)
                    .font(.system(size: 13)).textFieldStyle(.plain)
                    .padding(9).frame(maxWidth: 220)
                    .background(CanvasSkin.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("canvas-film-palette-name")
                Spacer()
                Button("取消", action: cancel).buttonStyle(CanvasFilmButtonStyle(primary: false))
                    .keyboardShortcut(.cancelAction)
                Button("保存色板", action: finish).buttonStyle(CanvasFilmButtonStyle(primary: true))
                    .keyboardShortcut(.defaultAction).disabled(loading)
                    .accessibilityIdentifier("canvas-film-save-palette")
            }
        }
        .padding(20)
        .frame(width: width, height: height)
        .foregroundStyle(CanvasSkin.chromeInk)
        .background(CanvasSkin.tone(0xffffff, 0x1c1c1c))
        .onAppear(perform: synchronizeColor)
        .fileImporter(isPresented: $showLocal, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result { read(attachment: nil, url: url, scoped: true) }
        }
        .alert("图片无法读取取色点，请重新上传", isPresented: $importFailure) { Button("确定", role: .cancel) {} }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("canvas-film-palette-editor")
    }

    private var sourcePane: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 16).fill(CanvasSkin.subtleFill)
            if let image {
                GeometryReader { proxy in
                    let ratio = min(proxy.size.width / image.size.width, proxy.size.height / image.size.height)
                    let width = image.size.width * ratio
                    let height = image.size.height * ratio
                    Image(nsImage: image).resizable()
                        .frame(width: width, height: height)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { value in
                            if let color = sampler?.sample(value.location.x / width, value.location.y / height) {
                                draft.colors[selected] = color; synchronizeColor()
                            }
                        })
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
            }
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if image == nil {
                sourceMenu { Label("上传图片", systemImage: "photo.badge.plus").font(.system(size: 14)) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                sourceMenu {
                    Image(systemName: "photo.badge.plus").frame(width: 32, height: 32)
                        .background(CanvasSkin.tone(0xffffff, 0x232323), in: RoundedRectangle(cornerRadius: 8))
                }.padding(8)
            }
        }
    }

    private func sourceMenu<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Menu {
            Button("本地上传") { showLocal = true }
            if !sourceImages.isEmpty {
                Menu("资产库上传") {
                    ForEach(sourceImages) { input in
                        Button(input.name) { read(attachment: input, url: nil, scoped: false) }
                    }
                }
            }
        } label: { label() }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("上传图片")
    }

    private var wheel: some View {
        GeometryReader { geometry in
            let r = min(geometry.size.width, geometry.size.height) / 2
            ZStack {
                Circle().fill(AngularGradient(colors: (0...12).map {
                    Color(hue: Double($0) / 12, saturation: 1, brightness: brightness)
                }, center: .center))
                Circle().fill(RadialGradient(colors: [Color(white: brightness), Color(white: brightness).opacity(0)],
                                             center: .center, startRadius: 0, endRadius: r))
                Circle().strokeBorder(.white, lineWidth: 2).frame(width: 15, height: 15)
                    .shadow(color: .black.opacity(0.55), radius: 2)
                    .position(x: r + CGFloat(cos(hue * 2 * .pi) * saturation) * r,
                              y: r + CGFloat(sin(hue * 2 * .pi) * saturation) * r)
            }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let x = Double(value.location.x - r), y = Double(value.location.y - r)
                let angle = atan2(y, x) / (2 * .pi)
                hue = angle < 0 ? angle + 1 : angle
                saturation = Double(min(1, hypot(x, y) / max(1, r)))
                updateRGB()
            })
            .accessibilityLabel("色轮")
        }
    }

    private var swatches: some View {
        HStack(spacing: 0) {
            ForEach(draft.colors.indices, id: \.self) { index in
                let color = draft.colors[index]
                let rgb = CanvasFilmSwatches.value(color)
                Button { selected = index; synchronizeColor() } label: {
                    ZStack(alignment: .bottomLeading) {
                        Color(nsColor: NSColor(srgbRed: Double((rgb >> 16) & 255) / 255,
                                               green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255, alpha: 1))
                        VStack(alignment: .leading, spacing: 2) {
                            if index == 0 { Text("主色").font(.system(size: 10)) }
                            Text(verbatim: color).font(.system(size: 9, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.6)
                        }
                        .foregroundStyle(.white).shadow(color: .black, radius: 2).padding(7)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(Rectangle().strokeBorder(.white, lineWidth: selected == index ? 2 : 0))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("颜色 \(index + 1)，\(color)")
                .onDrag { reorder = index; return NSItemProvider(object: color as NSString) }
                .onDrop(of: [.text], isTargeted: nil) { _ in moveColor(to: index) }
                .contextMenu {
                    if index != 0 { Button("设为主色") { reorder = index; _ = moveColor(to: 0) } }
                    if draft.colors.count > 1 {
                        Button("移除颜色", role: .destructive) {
                            draft.colors.remove(at: index)
                            selected = min(selected, draft.colors.count - 1); synchronizeColor()
                        }
                    }
                }
            }
            if draft.colors.count < 12 {
                Button {
                    draft.colors.append(draft.colors[selected])
                    selected = draft.colors.count - 1; synchronizeColor()
                } label: { Image(systemName: "plus").frame(width: 34).frame(maxHeight: .infinity) }
                    .buttonStyle(.plain).background(CanvasSkin.subtleFill).accessibilityLabel("添加颜色")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 11))
    }

    private func moveColor(to index: Int) -> Bool {
        guard let from = reorder, draft.colors.indices.contains(from), draft.colors.indices.contains(index) else { return false }
        let color = draft.colors.remove(at: from)
        draft.colors.insert(color, at: index)
        reorder = nil; selected = index; synchronizeColor()
        return true
    }

    private func synchronizeColor() {
        guard draft.colors.indices.contains(selected) else { return }
        let color = draft.colors[selected], rgb = CanvasFilmSwatches.value(color)
        let native = NSColor(srgbRed: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
                             blue: Double(rgb & 255) / 255, alpha: 1)
        hue = native.hueComponent; saturation = native.saturationComponent; brightness = native.brightnessComponent
        hex = String(color.dropFirst())
    }

    private func updateRGB() {
        let native = NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
        let value = CanvasPalettePixels.hex(native.redComponent, native.greenComponent, native.blueComponent)
        draft.colors[selected] = value; hex = String(value.dropFirst())
    }

    private func read(attachment: SlotContent.SlotAttachment?, url: URL?, scoped: Bool) {
        let token = UUID()
        pendingSource = token; loading = true
        Task {
            let inline = attachment?.data
            let file = url ?? (attachment?.storagePath ?? attachment?.path).map { URL(fileURLWithPath: $0) }
            let loaded = await Task.detached(priority: .userInitiated) {
                CanvasPalettePixels.read(data: inline, url: file, scoped: scoped)
            }.value
            guard pendingSource == token else { return }
            loading = false
            guard let loaded else { importFailure = true; return }
            sampler = loaded
            image = NSImage(cgImage: loaded.image, size: NSSize(width: loaded.width, height: loaded.height))
            draft.colors = loaded.palette()
            selected = 0; synchronizeColor()
        }
    }

    private func finish() {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = CanvasFilmPreset(id: draft.id, tool: .palette, name: name.isEmpty ? "自定义配色" : String(name.prefix(100)),
                                      direction: "", colors: draft.colors, isCustom: true)
        if preset.isValid { save(preset) }
    }
}

private struct CanvasPalettePixels: @unchecked Sendable {
    let image: CGImage
    let pixels: Data
    var width: Int { image.width }
    var height: Int { image.height }

    static func read(data: Data?, url: URL?, scoped: Bool) -> Self? {
        let accessing = scoped && url?.startAccessingSecurityScopedResource() == true
        defer { if accessing { url?.stopAccessingSecurityScopedResource() } }
        let source = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            ?? url.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
        guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
            kCGImageSourceCreateThumbnailWithTransform: true
        ] as CFDictionary) else { return nil }
        var data = Data(count: image.width * image.height * 4)
        let color = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let done = data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Bool in
            guard let cg = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                                     bitsPerComponent: 8, bytesPerRow: image.width * 4, space: color,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            cg.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        return done ? .init(image: image, pixels: data) : nil
    }

    func sample(_ x: CGFloat, _ y: CGFloat) -> String {
        let col = min(width - 1, max(0, Int(x * CGFloat(width))))
        let row = min(height - 1, max(0, Int(y * CGFloat(height))))
        let i = (row * width + col) * 4
        return Self.hex(Double(pixels[i]) / 255, Double(pixels[i + 1]) / 255, Double(pixels[i + 2]) / 255)
    }

    func palette() -> [String] {
        var counts: [Int: (r: Int, g: Int, b: Int, count: Int)] = [:]
        for i in stride(from: 0, to: pixels.count, by: 20) where pixels[i + 3] > 200 {
            let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
            let key = (r / 40) * 64 + (g / 40) * 8 + b / 40
            let old = counts[key] ?? (0, 0, 0, 0)
            counts[key] = (old.r + r, old.g + g, old.b + b, old.count + 1)
        }
        let colors = counts.sorted {
            $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
        }.prefix(5).map { item -> String in
            let v = item.value, limit = Double(v.count * 255)
            return Self.hex(Double(v.r) / limit, Double(v.g) / limit, Double(v.b) / limit)
        }
        return colors.isEmpty ? ["#202020"] : colors
    }

    static func hex(_ red: Double, _ green: Double, _ blue: Double) -> String {
        func byte(_ component: Double) -> Int { Int((min(1, max(0, component)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}
