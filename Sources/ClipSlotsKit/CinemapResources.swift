import Foundation

public enum CinemapResources {
    public static var directory: URL? {
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("ClipSlots_ClipSlotsKit.bundle/Resources/CinemapOriginal"),
            Bundle.main.bundleURL.appendingPathComponent("ClipSlots_ClipSlotsKit.bundle/Resources/CinemapOriginal"),
            ClipSlotsResourceBundle.bundle?.resourceURL?.appendingPathComponent("CinemapOriginal"),
            ClipSlotsResourceBundle.bundle?.resourceURL?.appendingPathComponent("Resources/CinemapOriginal")
        ].compactMap { $0 }
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("www/index.html").path) }
    }
}
