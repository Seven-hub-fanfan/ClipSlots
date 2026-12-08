import SwiftUI

/// Shared viewport. The project editor extends behind the pinned navigation.
struct WorkspaceStageSurface<Content: View>: View {
    var presentation: WorkspaceStagePresentation = .framed
    var usesNativeClip = false
    @ViewBuilder var content: () -> Content

    /// A single shape type keeps the canvas mounted when switching between home and editor.
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: presentation == .framed ? WorkspaceStageMetrics.radius : 0, style: .continuous)
    }

    var body: some View {
        viewport
            .contentShape(shape)
            .overlay {
                if presentation == .framed {
                    shape.strokeBorder(CanvasSkin.tone(0xdadada, 0x292929), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .padding(.top, presentation.topInset)
            .padding([.trailing, .bottom], presentation.gutter)
            .background(WorkspaceSidebarStyle.background)
    }

    @ViewBuilder private var viewport: some View {
        let filled = content()
            .environment(\.insideWorkspaceStage, true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        if usesNativeClip {
            filled
        } else {
            filled.clipShape(shape)
        }
    }
}

enum WorkspaceStagePresentation {
    case framed
    case fullBleed

    var topInset: CGFloat { self == .framed ? CinemapDesktopChrome.headerHeight : 0 }
    var gutter: CGFloat { self == .framed ? WorkspaceStageMetrics.gutter : 0 }
}

enum WorkspaceStageMetrics {
    static let gutter: CGFloat = 8
    static let radius: CGFloat = 16
    /// The quiet inset surface used behind workspace home content.
    static var homeBackground: Color { CanvasSkin.tone(0xfafafa, 0x111111) }

    /// Only a packaged project home already starts below the navigation.
    static func canvasHeaderClearance(insideStage: Bool, projectHomePresented: Bool) -> CGFloat {
        insideStage && projectHomePresented ? 0 : CinemapDesktopChrome.headerHeight
    }

    static func contains(_ point: CGPoint, in rect: CGRect) -> Bool {
        guard rect.contains(point) else { return false }
        if rect.insetBy(dx: radius, dy: 0).contains(point)
            || rect.insetBy(dx: 0, dy: radius).contains(point) { return true }
        return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).contains(point)
    }
}

private struct InsideWorkspaceStage: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var insideWorkspaceStage: Bool {
        get { self[InsideWorkspaceStage.self] }
        set { self[InsideWorkspaceStage.self] = newValue }
    }
}
