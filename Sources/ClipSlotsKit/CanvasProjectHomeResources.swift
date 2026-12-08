import Foundation

/// Offline, source-bound TapNow project-home assets.
public enum CanvasProjectHomeResources {
    public static var directory: URL? {
        let relative = "ClipSlots_ClipSlotsKit.bundle/Resources/CanvasProjectHome"
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent(relative),
            Bundle.main.bundleURL.appendingPathComponent(relative),
            ClipSlotsResourceBundle.bundle?.resourceURL?
                .appendingPathComponent("Resources/CanvasProjectHome")
        ].compactMap { $0 }
        return candidates.first {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("index.html").path)
        }
    }
}
