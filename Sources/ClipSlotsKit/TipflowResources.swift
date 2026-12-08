import Foundation

public enum TipflowResources {
    public static var iconURL: URL? {
        let relative = "ClipSlots_ClipSlotsKit.bundle/Resources/tipflow-icon.png"
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent(relative),
            Bundle.main.bundleURL.appendingPathComponent(relative),
            ClipSlotsResourceBundle.bundle?.url(forResource: "tipflow-icon", withExtension: "png", subdirectory: "Resources")
        ].compactMap { $0 }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
