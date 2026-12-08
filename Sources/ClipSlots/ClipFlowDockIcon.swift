import AppKit
import ClipSlotsKit

@MainActor
enum ClipFlowAppArtwork {
    static let bundled = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) }
    static let light = ClipFlowBrandResources.lightDockIconURL
        .flatMap { NSImage(contentsOf: $0) }

    static func image(isDark: Bool, fallback: @autoclosure () -> NSImage) -> NSImage {
        (isDark ? nil : light) ?? bundled ?? fallback()
    }
}

@MainActor
final class ClipFlowDockIcon {
    private var observation: NSKeyValueObservation?
    private var showsLightArtwork = false

    func start(in application: NSApplication) {
        guard observation == nil else { return }
        update(in: application)
        // Effective appearance also changes when macOS switches themes while
        // ClipFlow is set to follow the system.
        observation = application.observe(\.effectiveAppearance, options: [.new]) { [weak self] app, _ in
            DispatchQueue.main.async { [weak self] in self?.update(in: app) }
        }
    }

    private func update(in application: NSApplication) {
        let light = application.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        guard light != showsLightArtwork else { return }
        if light {
            guard let lightArtwork = ClipFlowAppArtwork.light else { return }
            application.applicationIconImage = lightArtwork
        } else {
            // AppKit restores the bundled black icon; no second dark copy.
            application.applicationIconImage = nil
        }
        showsLightArtwork = light
    }
}
