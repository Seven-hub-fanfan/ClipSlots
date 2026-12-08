import SwiftUI

struct ForgeDiskPie: View {
    let slices: [Slice]
    @Binding var highlighted: ForgeFootprint.Area?
    @Environment(\.colorScheme) private var scheme

    struct Slice: Identifiable, Sendable {
        let id: ForgeFootprint.Area
        let share: Double
        let shade: Int
        let region: ForgeDiskPartition.Region

        func path(side: CGFloat) -> Path {
            var path = Path()
            for (index, point) in region.outline.enumerated() {
                let scaled = CGPoint(x: point.x * side, y: point.y * side)
                if index == 0 { path.move(to: scaled) } else { path.addLine(to: scaled) }
            }
            path.closeSubpath()
            return path
        }
    }

    /// Called once when the footprint is created on the background refresh task.
    /// Zero and unavailable areas stay in the legend without a fabricated region.
    static func slices(for values: [ForgeFootprint.Area: Int64]) -> [Slice] {
        let measured = ForgeFootprint.Area.allCases.compactMap { area -> (ForgeFootprint.Area, Int64)? in
            guard let bytes = values[area], bytes > 0 else { return nil }
            return (area, bytes)
        }.sorted { a, b in a.1 == b.1 ? a.0.rawValue < b.0.rawValue : a.1 > b.1 }
        let total = measured.reduce(0.0) { $0 + Double($1.1) }
        guard total > 0 else { return [] }
        let shares = measured.map { Double($0.1) / total }
        let regions = ForgeDiskPartition.make(shares: shares)
        return regions.enumerated().map { index, region in
            Slice(id: measured[index].0, share: shares[index], shade: index, region: region)
        }
    }

    static func color(_ shade: Int, dark: Bool) -> Color {
        let colors: [[UInt32]] = [[0x363135, 0x626065, 0x9b989d], [0xdedbdf, 0xa5a2a8, 0x7b787f]]
        let rgb = colors[dark ? 1 : 0][min(max(0, shade), 2)]
        return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }
    static func label(_ share: Double) -> String {
        if share < 0.01 { return "<1%" }
        if share > 0.99 && share < 1 { return ">99%" }
        return share.formatted(.percent.precision(.fractionLength(0)))
    }

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let paths = slices.map { ($0.id, $0.path(side: side)) }
            ZStack {
                if slices.isEmpty {
                    Circle().fill(ModelCenterStyle.inset)
                    Circle().strokeBorder(ModelCenterStyle.border, style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
                    Image(systemName: "internaldrive").font(.system(size: 24, weight: .light))
                        .foregroundStyle(ModelCenterStyle.muted)
                }
                ForEach(slices) { slice in
                    if let path = paths.first(where: { $0.0 == slice.id })?.1 {
                        ZStack {
                            path.fill(Self.color(slice.shade, dark: scheme == .dark))
                            if let center = Self.labelPoint(slice, side: side, path: path) {
                                Text(Self.label(slice.share))
                                    .font(.system(size: side >= 270 ? 15 : side >= 190 ? 13 : 11, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(scheme == .dark && slice.shade < 2 ? Color.black : Color.white)
                                    .position(center)
                                    .allowsHitTesting(false)
                            }
                        }.opacity(highlighted == nil || highlighted == slice.id ? 1 : 0.48)
                    }
                }
            }
            .frame(width: side, height: side)
            .contentShape(Circle())
            .onContinuousHover { phase in
                let next: ForgeFootprint.Area?
                switch phase {
                case .active(let point): next = paths.first { $0.1.contains(point) }?.0
                case .ended: next = nil
                }
                if highlighted != next { highlighted = next }
            }
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }.accessibilityHidden(true)
    }

    static func area(at point: CGPoint, side: CGFloat, slices: [Slice]) -> ForgeFootprint.Area? {
        slices.first { $0.path(side: side).contains(point) }?.id
    }

    private static func labelPoint(_ slice: Slice, side: CGFloat, path: Path) -> CGPoint? {
        guard slice.share >= 0.05 else { return nil }
        let center = CGPoint(x: slice.region.center.x * side, y: slice.region.center.y * side)
        let dx: CGFloat = side >= 270 ? 21 : side >= 190 ? 18 : 15
        let dy: CGFloat = side >= 270 ? 9 : side >= 190 ? 8 : 7
        let corners = [CGPoint(x: center.x - dx, y: center.y - dy),
                       CGPoint(x: center.x + dx, y: center.y - dy),
                       CGPoint(x: center.x - dx, y: center.y + dy),
                       CGPoint(x: center.x + dx, y: center.y + dy)]
        return corners.allSatisfy { path.contains($0) } ? center : nil
    }
}
