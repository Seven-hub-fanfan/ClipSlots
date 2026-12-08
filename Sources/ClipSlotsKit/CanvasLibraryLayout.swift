import Foundation

/// Shared by rendering, pointer bounds and layout regression checks.
public enum CanvasLibraryLayout {
    public static let defaultWidth: CGFloat = directoryWidth + 24 + cardWidth
    public static let directoryWidth: CGFloat = 152
    public static let cardWidth: CGFloat = 234
    public static let cardHeight: CGFloat = 209
    public static let previewHeight: CGFloat = 176
    public static let maximumColumns = 3
    public static func preferredWidth(saved: CGFloat) -> CGFloat {
        // The previous first-open width reserved an extra 96pt beside a single card.
        if abs(saved - 506) < 0.5 { return defaultWidth }
        return max(defaultWidth, saved)
    }
    public static func width(preferred: CGFloat, available: CGFloat, maximized: Bool = false) -> CGFloat {
        if maximized { return max(0, available) }
        return min(max(defaultWidth, preferred), max(0, min(928, available - 24)))
    }
    public static func directoryWidth(for width: CGFloat) -> CGFloat {
        directoryWidth
    }
    public static func columns(width: CGFloat, previewSize: CGFloat, maximized: Bool = false) -> Int {
        let fitted = max(1, Int((width - directoryWidth(for: width) - 24 + 12) / (cardWidth + 12)))
        return maximized ? fitted : min(maximumColumns, fitted)
    }
    public static func cardWidth(for width: CGFloat) -> CGFloat {
        cardWidth
    }
    public static func frame(preferredWidth: CGFloat, viewport: CGSize, maximized: Bool = false) -> CGRect {
        CGRect(x: 0, y: 0, width: width(preferred: preferredWidth, available: viewport.width, maximized: maximized),
               height: max(0, viewport.height))
    }
    /// Usable canvas area beside the library.
    public static func referenceViewport(viewport: CGRect, panel: CGRect?) -> CGRect {
        guard let panel, viewport.intersects(panel) else { return viewport }
        let candidates = [
            CGRect(x: panel.maxX + 16, y: viewport.minY, width: max(0, viewport.maxX - panel.maxX - 16), height: viewport.height),
            CGRect(x: viewport.minX, y: viewport.minY, width: max(0, panel.minX - viewport.minX - 16), height: viewport.height),
            CGRect(x: viewport.minX, y: panel.maxY + 16, width: viewport.width, height: max(0, viewport.maxY - panel.maxY - 16)),
            CGRect(x: viewport.minX, y: viewport.minY, width: viewport.width, height: max(0, panel.minY - viewport.minY - 16))
        ].map { $0.intersection(viewport) }.filter { !$0.isNull }
        return candidates.max { $0.width * $0.height < $1.width * $1.height } ?? viewport
    }
}
