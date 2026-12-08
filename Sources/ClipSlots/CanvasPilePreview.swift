import SwiftUI
import ClipSlotsKit

/// Animate the arrangement inside the pile, independently of its canvas transform.
/// Dragging, camera motion and the count badge all use the same immediate screen frame.
struct CanvasPilePreview<Content: View>: View {
    let members: [CanvasNode]
    let memberCount: Int
    let worldSize: CGSize
    let screenFrame: CGRect
    let zoom: CGFloat
    let expanded: Bool
    let entryFrames: [String: CGRect]
    let layoutScale: CGFloat
    let cornerRadius: CGFloat
    let ink: Color
    let fill: Color
    @ViewBuilder let content: (CanvasNode) -> Content

    var body: some View {
        let localFrame = CGRect(origin: .zero, size: worldSize)
        let poses = CanvasPileGalleryMotion.pilePoses(members, screenFrame: localFrame,
            zoom: 1, expansion: expanded ? 2 : 1)
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ForEach(Array(members.enumerated()), id: \.element.id) { index, member in
                    let pose = poses[member.id] ?? CanvasPileMemberPose(frame: localFrame)
                    let origin = entryFrames[member.id].map {
                        CGPoint(x: ($0.midX - screenFrame.minX) / zoom,
                                y: ($0.midY - screenFrame.minY) / zoom)
                    }
                    CanvasPilePreviewMember(
                        destination: CGPoint(x: pose.frame.midX, y: pose.frame.midY),
                        origin: origin, rotation: pose.rotation,
                        scale: pose.frame.width / max(member.width * layoutScale, 1),
                        shade: pose.shade, cornerRadius: cornerRadius,
                        delay: Double(index) * 0.018) { content(member) }
                        .zIndex(Double(index))
                }
            }
            .frame(width: worldSize.width, height: worldSize.height)
            .scaleEffect(zoom)
            .frame(width: screenFrame.width, height: screenFrame.height)

            Text("\(memberCount)")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(ink)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Capsule().fill(fill))
                .position(x: screenFrame.width - 12, y: screenFrame.height - 12)
                .zIndex(6)
                .localizedAccessibilityLabel("%@ 个堆叠成员", localizedArguments: { language in [String(describing: (memberCount))] })
        }
        .frame(width: screenFrame.width, height: screenFrame.height)
        .position(x: screenFrame.midX, y: screenFrame.midY)
        // Local member animations below explicitly opt back in. An inherited
        // transaction must never interpolate the pile away from its hit frame/edges.
        .transaction { $0.animation = nil }
    }
}

private struct CanvasPilePreviewMember<Content: View>: View {
    let destination: CGPoint
    let rotation: Double
    let scale: CGFloat
    let shade: Double
    let cornerRadius: CGFloat
    let delay: Double
    @ViewBuilder let content: () -> Content
    @State private var origin: CGPoint?
    @State private var arrived = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    init(destination: CGPoint, origin: CGPoint?, rotation: Double, scale: CGFloat,
         shade: Double, cornerRadius: CGFloat, delay: Double, @ViewBuilder content: @escaping () -> Content) {
        self.destination = destination
        self.rotation = rotation
        self.scale = scale
        self.shade = shade
        self.cornerRadius = cornerRadius
        self.delay = delay
        self.content = content
        // Entry snapshots are converted once. Subsequent pan/drag/zoom updates
        // cannot retarget an in-flight entry animation to another screen point.
        _origin = State(initialValue: origin)
    }

    private var reduceMotion: Bool { CanvasPileMotionAccessibility.shouldReduceMotion(systemReduceMotion) }
    private var reflow: Animation? {
        reduceMotion ? nil : .timingCurve(0.65, 0, 0.35, 1, duration: CanvasPileGeometry.reflowDuration)
    }
    var body: some View {
        content()
            .overlay(Color.black.opacity(shade))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .scaleEffect(scale)
            .rotationEffect(.degrees(arrived || origin == nil ? rotation : 0))
            .position(arrived || origin == nil ? destination : origin ?? destination)
            .animation(reflow, value: destination)
            .animation(reflow, value: rotation)
            .animation(reduceMotion ? nil : .timingCurve(0.65, 0, 0.35, 1,
                duration: CanvasPileGeometry.entryDuration).delay(delay), value: arrived)
            .onAppear { arrived = true }
    }
}
