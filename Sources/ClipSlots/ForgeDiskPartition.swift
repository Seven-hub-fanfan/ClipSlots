import Foundation
import CoreGraphics

/// A capacity-constrained partition of a disk. Coordinates stay normalized so
/// resizing and hover never rerun the solver. No plotting/runtime dependency.
enum ForgeDiskPartition {
    struct Region: Sendable {
        let outline: [CGPoint]
        let center: CGPoint
        /// Fraction before the decorative gutters and corner rounding.
        let fraction: Double
    }

    private struct Point {
        var x: Double
        var y: Double
        static func + (a: Self, b: Self) -> Self { .init(x: a.x + b.x, y: a.y + b.y) }
        static func - (a: Self, b: Self) -> Self { .init(x: a.x - b.x, y: a.y - b.y) }
        static func * (a: Self, b: Double) -> Self { .init(x: a.x * b, y: a.y * b) }
        func dot(_ b: Self) -> Double { x * b.x + y * b.y }
        var length: Double { hypot(x, y) }
        var normalized: CGPoint { CGPoint(x: (x + 1) / 2, y: (y + 1) / 2) }
    }

    private static let circle: [Point] = (0..<360).map {
        let angle = Double($0) * 2 * .pi / 360
        return Point(x: cos(angle), y: sin(angle))
    }
    private static let circleArea = area(circle)

    /// The caller supplies one to three positive, descending shares.
    static func make(shares: [Double]) -> [Region] {
        guard !shares.isEmpty, shares.count <= 3,
              shares.allSatisfy({ $0.isFinite && $0 > 0 }) else { return [] }
        let sum = shares.reduce(0, +)
        guard sum.isFinite, sum > 0 else { return [] }
        let targets = shares.map { $0 / sum }
        if targets.count == 1 {
            return [Region(outline: circle.map(\.normalized), center: CGPoint(x: 0.5, y: 0.5), fraction: 1)]
        }
        var sites = [Point(x: 0.42, y: 0.24), Point(x: -0.66, y: -0.03), Point(x: 0.12, y: -0.83)]
        sites = Array(sites.prefix(targets.count))
        let compact = min(1, max(0, (targets[0] - 0.65) / 0.32))
        sites[1] = sites[1] * (1 - compact) + Point(x: -0.67, y: -0.50) * compact
        if sites.count == 3 {
            sites[2] = sites[2] * (1 - compact) + Point(x: -0.35, y: -0.80) * compact
        }
        let polygons = solve(sites: sites, targets: targets)
        return zip(polygons, targets).map { polygon, share in
            let rawArea = area(polygon)
            guard rawArea > 1e-16 else {
                return Region(outline: [], center: .zero, fraction: rawArea / circleArea)
            }
            // Offset each edge inward, then round by an erosion/dilation pair.
            // Reduce offsets for very thin cells instead of drawing a false
            // minimum percentage or allowing a tiny cell to invert.
            var gap = share >= 0.04 ? 0.027 : 0.016
            var inset = erode(polygon, by: gap)
            for _ in 0..<32 where area(inset) <= 1e-16 {
                gap *= 0.5
                inset = erode(polygon, by: gap)
            }
            var radius = min(0.13, sqrt(rawArea) * 0.18)
            var core = erode(inset, by: radius)
            for _ in 0..<48 where area(core) <= 1e-16 {
                radius *= 0.75
                core = erode(inset, by: radius)
            }
            let rounded = core.count >= 3 ? dilate(core, by: radius) : inset
            return Region(outline: rounded.map(\.normalized), center: centroid(rounded).normalized,
                          fraction: rawArea / circleArea)
        }
    }

    private static func cells(sites: [Point], weights: [Double]) -> [[Point]] {
        sites.indices.map { i in
            var polygon = circle
            for j in sites.indices where j != i {
                let normal = (sites[j] - sites[i]) * 2
                let bound = sites[j].dot(sites[j]) - sites[i].dot(sites[i]) + weights[i] - weights[j]
                polygon = clip(polygon, normal: normal, bound: bound)
            }
            return polygon
        }
    }

    private static func solve(sites: [Point], targets: [Double]) -> [[Point]] {
        let count = targets.count
        var weights = Array(repeating: 0.0, count: count)
        func fractions(_ w: [Double]) -> [Double] {
            cells(sites: sites, weights: w).map { area($0) / circleArea }
        }
        for _ in 0..<80 {
            let values = fractions(weights)
            let error = zip(targets, values).map(-)
            if (error.map({ abs($0) }).max() ?? 0) < 0.0000005 { break }
            let step = 0.0001
            var jacobian = Array(repeating: Array(repeating: 0.0, count: count - 1), count: count - 1)
            for col in 0..<(count - 1) {
                var shifted = weights
                shifted[col] += step
                let next = fractions(shifted)
                for row in 0..<(count - 1) { jacobian[row][col] = (next[row] - values[row]) / step }
            }
            let delta = linearSolve(jacobian, Array(error.dropLast()))
            let previousLoss = error.reduce(0) { $0 + $1 * $1 }
            var accepted = false
            if let delta {
                var scale = 1.0
                for _ in 0..<15 {
                    var next = weights
                    for i in delta.indices { next[i] += delta[i] * scale }
                    let residual = zip(targets, fractions(next)).map(-)
                    if residual.reduce(0, { $0 + $1 * $1 }) < previousLoss {
                        weights = next
                        accepted = true
                        break
                    }
                    scale *= 0.5
                }
            }
            if !accepted {
                for i in weights.indices { weights[i] += error[i] * 0.5 }
            }
            let anchor = weights[count - 1]
            weights = weights.map { $0 - anchor }
        }
        return cells(sites: sites, weights: weights)
    }

    private static func linearSolve(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
        if rhs.count == 1 {
            guard abs(matrix[0][0]) > 1e-12 else { return nil }
            return [rhs[0] / matrix[0][0]]
        }
        let a = matrix[0][0], b = matrix[0][1], c = matrix[1][0], d = matrix[1][1]
        let determinant = a * d - b * c
        guard abs(determinant) > 1e-12 else { return nil }
        return [(rhs[0] * d - b * rhs[1]) / determinant, (a * rhs[1] - rhs[0] * c) / determinant]
    }

    private static func clip(_ polygon: [Point], normal: Point, bound: Double) -> [Point] {
        guard var a = polygon.last else { return [] }
        var result: [Point] = []
        result.reserveCapacity(polygon.count + 1)
        var da = bound - a.dot(normal)
        for b in polygon {
            let db = bound - b.dot(normal)
            if (da >= 0) != (db >= 0) {
                result.append(a + (b - a) * (da / (da - db)))
            }
            if db >= 0 { result.append(b) }
            a = b
            da = db
        }
        return result
    }

    private static func erode(_ polygon: [Point], by distance: Double) -> [Point] {
        guard polygon.count >= 3 else { return [] }
        var result = polygon
        for i in polygon.indices {
            let a = polygon[i], edge = polygon[(i + 1) % polygon.count] - a
            guard edge.length > 1e-12 else { continue }
            let normal = Point(x: edge.y, y: -edge.x) * (1 / edge.length)
            result = clip(result, normal: normal, bound: a.dot(normal) - distance)
            if result.count < 3 { return [] }
        }
        return result
    }

    private static func dilate(_ polygon: [Point], by radius: Double) -> [Point] {
        guard polygon.count >= 3 else { return [] }
        var result: [Point] = []
        for i in polygon.indices {
            let p = polygon[i]
            let previous = p - polygon[(i + polygon.count - 1) % polygon.count]
            let next = polygon[(i + 1) % polygon.count] - p
            guard previous.length > 1e-12, next.length > 1e-12 else { continue }
            let start = atan2(-previous.x, previous.y)
            var sweep = atan2(-next.x, next.y) - start
            while sweep < -1e-10 { sweep += 2 * .pi }
            sweep = max(0, sweep)
            let steps = max(1, Int(ceil(sweep / (.pi / 28))))
            for k in 0...steps {
                let angle = start + sweep * Double(k) / Double(steps)
                result.append(p + Point(x: cos(angle), y: sin(angle)) * radius)
            }
        }
        return result
    }

    private static func area(_ polygon: [Point]) -> Double {
        guard polygon.count >= 3 else { return 0 }
        var twiceArea = 0.0
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            twiceArea += a.x * b.y - a.y * b.x
        }
        return max(0, twiceArea / 2)
    }

    private static func centroid(_ polygon: [Point]) -> Point {
        let signedArea = area(polygon)
        guard signedArea > 1e-16 else { return polygon.first ?? Point(x: 0, y: 0) }
        var value = Point(x: 0, y: 0)
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            value = value + (a + b) * (a.x * b.y - a.y * b.x)
        }
        return value * (1 / (6 * signedArea))
    }
}
