import Foundation

/// Original ClipFlow artwork used by native surfaces.
public enum ClipFlowBrandResources {
    public static func titlebarMarkURL(isDark: Bool) -> URL? {
        ClipSlotsResourceBundle.bundle?.url(forResource: isDark ? "titlebar-mark-dark" : "titlebar-mark-light",
                                            withExtension: "png",
                                            subdirectory: "Resources/ClipFlowBrand")
    }

    public static var lightDockIconURL: URL? {
        ClipSlotsResourceBundle.bundle?.url(forResource: "dock-icon-light",
                                            withExtension: "png",
                                            subdirectory: "Resources/ClipFlowBrand")
    }

    public static var workspaceLoadingURL: URL? {
        ClipSlotsResourceBundle.bundle?.url(forResource: "workspace-loading-c1",
                                            withExtension: "webp",
                                            subdirectory: "Resources/ClipFlowBrand")
    }
}
