import AppKit
import AVFoundation
import AVKit
import SwiftUI
import ClipSlotsKit

enum CanvasFilmArtwork {
    private static let images = NSCache<NSString, NSImage>()

    static func url(_ file: String) -> URL? {
        guard !file.isEmpty, !file.contains("/"), !file.contains("\\"), !file.contains("..") else { return nil }
        return CanvasCinemaOptics.previewResourceURL("FilmGuide/\(file)")
    }

    static func load(_ file: String) -> NSImage? {
        if let cached = images.object(forKey: file as NSString) { return cached }
        guard let location = url(file), let image = NSImage(contentsOf: location) else { return nil }
        images.countLimit = 85
        images.setObject(image, forKey: file as NSString)
        return image
    }

    @ViewBuilder static func image(_ key: String) -> some View {
        if let picture = load("\(key).png") {
            Image(nsImage: picture).resizable().scaledToFit().accessibilityHidden(true)
        }
    }

    static let official: [CanvasFilmPreset] = {
        guard let location = url("presets.json"), let bytes = try? Data(contentsOf: location),
              let items = try? JSONDecoder().decode([CanvasFilmPreset].self, from: bytes) else { return [] }
        return items.filter(\.isValid)
    }()
}

struct CanvasFilmPreview: View {
    let preset: CanvasFilmPreset
    var motion = false
    var guideLines = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                CanvasSkin.tone(0xf1f1f0, 0x171717)
                if let cover = preset.cover, let image = CanvasFilmArtwork.load(cover) {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
                if motion, let preview = preset.preview, let url = CanvasFilmArtwork.url(preview) {
                    CanvasFilmLoop(url: url).id(url)
                }
                if let colors = preset.colors {
                    CanvasFilmSwatches(colors: colors)
                        .frame(height: preset.cover == nil ? geometry.size.height : min(22, geometry.size.height * 0.23))
                }
                if guideLines, let lines = preset.lines, !lines.isEmpty {
                    Canvas { context, size in
                        var strokes = Path()
                        for line in lines {
                            strokes.move(to: CGPoint(x: line.x1 * size.width, y: line.y1 * size.height))
                            strokes.addLine(to: CGPoint(x: line.x2 * size.width, y: line.y2 * size.height))
                        }
                        context.stroke(strokes, with: .color(.black.opacity(0.45)), lineWidth: 2.4)
                        context.stroke(strokes, with: .color(.white.opacity(0.8)),
                                       style: StrokeStyle(lineWidth: 0.8, dash: [4, 3]))
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }.accessibilityHidden(true)
    }
}

struct CanvasFilmSwatches: View {
    let colors: [String]
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(colors.enumerated()), id: \.offset) { _, hex in
                color(hex).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    static func value(_ hex: String) -> UInt32 { UInt32(hex.dropFirst(), radix: 16) ?? 0 }
    private func color(_ hex: String) -> Color {
        let value = Self.value(hex)
        return Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255)
    }
}

private struct CanvasFilmLoop: NSViewRepresentable {
    let url: URL
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView {
        let native = PlayerSurface(frame: .zero)
        native.wantsLayer = true
        native.video.player = context.coordinator.player
        native.video.videoGravity = .resizeAspectFill
        native.layer?.addSublayer(native.video)
        return native
    }
    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.url != url else { return }
        coordinator.player.pause()
        coordinator.loop = nil
        coordinator.player.removeAllItems()
        coordinator.url = url
        coordinator.loop = AVPlayerLooper(player: coordinator.player, templateItem: AVPlayerItem(url: url))
        coordinator.player.play()
    }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.player.pause()
        coordinator.loop = nil
        coordinator.player.removeAllItems()
    }
    final class PlayerSurface: NSView {
        let video = AVPlayerLayer()
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video.frame = bounds
            CATransaction.commit()
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    final class Coordinator {
        let player: AVQueuePlayer = {
            let player = AVQueuePlayer()
            player.isMuted = true
            return player
        }()
        var loop: AVPlayerLooper?
        var url: URL?
    }
}

/// Small library metadata only. Preview media is bundled, and selected
/// content is snapshotted into each canvas instead of pointing into defaults.
@MainActor
final class CanvasFilmPersonalLibrary: ObservableObject {
    static let shared = CanvasFilmPersonalLibrary()
    private let key = "canvas.film.personal.v1"
    private let settings: UserDefaults
    @Published private var value: Record

    private struct Record: Codable {
        var favorites: Set<String> = []
        var recent: [CanvasFilmPreset] = []
        var custom: [CanvasFilmPreset] = []
    }

    init() {
        let fixture = ProcessInfo.processInfo.environment["CLIPSLOTS_CANVAS_REGRESSION"] == "1"
        if fixture, let testDefaults = UserDefaults(suiteName: "com.clipslots.film-fixture.\(ProcessInfo.processInfo.processIdentifier)") {
            settings = testDefaults
        } else {
            settings = .standard
        }
        value = settings.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(Record.self, from: $0) } ?? Record()
    }

    func personal(_ tool: CanvasFilmTool) -> [CanvasFilmPreset] {
        let official = CanvasFilmArtwork.official.filter { $0.tool == tool && starred($0) }
        return value.custom.filter { $0.tool == tool && $0.isValid } + official
    }

    func recent(_ tool: CanvasFilmTool) -> [CanvasFilmPreset] { value.recent.filter { $0.tool == tool && $0.isValid } }
    func starred(_ preset: CanvasFilmPreset) -> Bool { value.favorites.contains(preset.id) }

    func toggle(_ preset: CanvasFilmPreset) {
        if value.favorites.remove(preset.id) == nil { value.favorites.insert(preset.id) }
        persist()
    }

    func used(_ preset: CanvasFilmPreset) {
        value.recent.removeAll { $0.id == preset.id }
        value.recent.insert(preset, at: 0)
        if value.recent.count > 50 { value.recent.removeLast(value.recent.count - 50) }
        persist()
    }

    func save(_ preset: CanvasFilmPreset) {
        guard preset.isCustom == true, preset.isValid else { return }
        if let index = value.custom.firstIndex(where: { $0.id == preset.id }) { value.custom[index] = preset }
        else { value.custom.insert(preset, at: 0) }
        persist()
    }

    func remove(_ preset: CanvasFilmPreset) {
        guard preset.isCustom == true else { return }
        value.custom.removeAll { $0.id == preset.id }
        value.favorites.remove(preset.id)
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(value) { settings.set(data, forKey: key) }
    }
}
