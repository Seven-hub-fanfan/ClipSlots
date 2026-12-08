import Foundation
import CoreGraphics

public enum CanvasStructurePlacement {
    /// Keep the graph's internal geometry and find a nearby place for the entire
    /// copy. Prefer a clear position in the current viewport.
    public static func translation(bounds: CGRect, desiredOrigin: CGPoint, viewport: CGRect,
                                   occupied: [CGRect], zoom: CGFloat) -> CGSize {
        let gap = 30 / max(0.05, zoom)
        let nearby = occupied.filter { $0.intersects(viewport.insetBy(dx: -bounds.width, dy: -bounds.height)) }
        let preferred = CGRect(origin: desiredOrigin, size: bounds.size)
        let visible = viewport.insetBy(dx: min(gap / 3, viewport.width / 8),
                                      dy: min(gap / 3, viewport.height / 8))
        func clamped(_ point: CGPoint) -> CGPoint {
            CGPoint(x: min(max(point.x, visible.minX), max(visible.minX, visible.maxX - bounds.width)),
                    y: min(max(point.y, visible.minY), max(visible.minY, visible.maxY - bounds.height)))
        }
        func clear(_ point: CGPoint) -> Bool {
            let rect = CGRect(origin: point, size: bounds.size).insetBy(dx: -gap / 3, dy: -gap / 3)
            return nearby.allSatisfy { !$0.intersects(rect) }
        }
        var x = [desiredOrigin.x], y = [desiredOrigin.y]
        for frame in nearby.sorted(by: { abs($0.midX - preferred.midX) + abs($0.midY - preferred.midY)
            < abs($1.midX - preferred.midX) + abs($1.midY - preferred.midY) }).prefix(28) {
            x += [frame.maxX + gap, frame.minX - bounds.width - gap]
            y += [frame.maxY + gap, frame.minY - bounds.height - gap]
        }
        var best: CGPoint?, closest = CGFloat.infinity
        for px in x {
            for py in y {
                let point = clamped(CGPoint(x: px, y: py))
                let distance = hypot(point.x - desiredOrigin.x, point.y - desiredOrigin.y)
                if distance < closest && clear(point) { best = point; closest = distance }
            }
        }
        if best == nil {
            // Crowded or oversized selections still get a distinct, reachable
            // header. Each repeat starts from the same predictable staircase.
            let step = 44 / max(0.05, zoom)
            var exits: [CGPoint] = []
            for i in 0...nearby.count {
                for sign: CGFloat in [1, -1] {
                    let p = CGPoint(x: desiredOrigin.x + step * CGFloat(i) * sign,
                                    y: desiredOrigin.y + step * CGFloat(i) * sign)
                    if viewport.insetBy(dx: gap, dy: gap).contains(p) { exits.append(p) }
                }
            }
            best = exits.first(where: { candidate in
                nearby.allSatisfy { hypot($0.minX - candidate.x, $0.minY - candidate.y) >= step * 0.75 }
            }) ?? (nearby.isEmpty ? clamped(desiredOrigin) : CGPoint(
                x: (nearby.map(\.maxX).max() ?? desiredOrigin.x) + gap, y: clamped(desiredOrigin).y))
        }
        let point = best ?? preferred.origin
        return CGSize(width: point.x - bounds.minX, height: point.y - bounds.minY)
    }
}
