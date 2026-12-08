import Foundation
import CoreGraphics

public enum CanvasNodeSizing {
    public static let defaultShortSide: CGFloat = 320

    /// Unlike catalog labels, an explicit aspect contains only the two sides.
    public static func explicitRatio(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^\d+(?:\.\d+)?\s*[:：/]\s*\d+(?:\.\d+)?$"#, options: .regularExpression) != nil,
              aspectRatio(value) != nil else { return nil }
        return value.filter { !$0.isWhitespace }.replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "/", with: ":")
    }

    /// Catalog values can include a resolution suffix, e.g. "16:9 4K".
    public static func aspectRatio(_ value: String) -> CGFloat? {
        guard let expression = try? NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)\s*[:：/]\s*(\d+(?:\.\d+)?)"#),
              let match = expression.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let left = Range(match.range(at: 1), in: value), let right = Range(match.range(at: 2), in: value),
              let width = Double(value[left]), let height = Double(value[right]),
              width > 0, height > 0, width.isFinite, height.isFinite else { return nil }
        let aspect = CGFloat(width / height)
        return (0.125...8).contains(aspect) ? aspect : nil
    }

    public static func size(ratio: String, shortSide: CGFloat = defaultShortSide) -> CGSize? {
        guard let aspect = aspectRatio(ratio) else { return nil }
        let base = shortSide.isFinite ? min(640, max(160, shortSide)) : defaultShortSide
        return aspect >= 1 ? CGSize(width: base * aspect, height: base) : CGSize(width: base, height: base / aspect)
    }

    public static func initialSize(for kind: CanvasNodeKind) -> CGSize {
        if kind.cardForm == .tool { return CanvasNode.defaultSize(for: kind) }
        if kind == .slot { return initialSize(for: .video) }
        if kind == .text { return CGSize(width: defaultShortSide, height: defaultShortSide) }
        return size(ratio: CanvasNode.defaultRatio(for: kind)) ?? CGSize(width: defaultShortSide, height: defaultShortSide)
    }

    /// Restore both legacy defaults to the full video size. In crowded
    /// layouts only the upgraded slot changes position; edges still use its ID.
    static func upgradeSlotPosters(nodes: inout [CanvasNode], groups: inout [CanvasNodeGroup], piles: [CanvasPile]) {
        let legacy = CanvasNode.defaultSize
        let compact = CGSize(width: legacy.width, height: legacy.width * 9 / 16)
        let affected = nodes.indices.filter {
            nodes[$0].kind == .slot && (nodes[$0].frame.size == legacy || nodes[$0].frame.size == compact)
                && CanvasGroupGeometry.isValid(nodes[$0].frame)
        }
        guard !affected.isEmpty else { return }
        let poster = initialSize(for: .slot)
        let pileMembers = Set(piles.flatMap(\.memberIDs))
        let pileFrames = piles.map { CanvasPileGeometry.frame($0, nodes: nodes) }
        let groupIndex = Dictionary(uniqueKeysWithValues: groups.indices.map { (groups[$0].id, $0) })
        let owners = Dictionary(uniqueKeysWithValues: groups.indices.flatMap { index in
            groups[index].nodeIDs.map { ($0, index) }
        })

        for index in affected {
            let old = nodes[index].frame
            // Preserve the row's centerline for compact 16:9 cards.
            let preferred = old.size == compact
                ? CGPoint(x: old.midX - poster.width / 2, y: old.midY - poster.height / 2)
                : old.origin
            var ancestors: [Int] = []
            var owner = owners[nodes[index].id]
            while let index = owner, ancestors.count < CanvasGroupHierarchy.maximumDepth {
                ancestors.append(index)
                owner = groups[index].parentGroupID.flatMap { groupIndex[$0] }
            }
            let boundaries = ancestors.compactMap { groups[$0].containerFrame }
            let allowed = boundaries.first.map { bounds in
                boundaries.dropFirst().reduce(bounds) { $0.intersection($1) }.insetBy(dx: 20, dy: 20)
            }
            let obstacles = nodes.indices.compactMap { other in
                other != index && !pileMembers.contains(nodes[other].id) ? nodes[other].frame : nil
            } + pileFrames
            let blocked = obstacles.filter(CanvasGroupGeometry.isValid).map { $0.insetBy(dx: -28, dy: -28) }
            let frame = allowed.flatMap { vacantPoster(near: preferred, size: poster, blocked: blocked, within: $0) }
                ?? vacantPoster(near: preferred, size: poster, blocked: blocked)
                ?? CGRect(origin: preferred, size: poster)
            nodes[index].x = frame.minX
            nodes[index].y = frame.minY
            nodes[index].width = poster.width
            nodes[index].height = poster.height

            var enclosing = frame.insetBy(dx: -20, dy: -20)
            for ancestor in ancestors {
                guard let bounds = groups[ancestor].containerFrame else { continue }
                let updated = bounds.union(enclosing)
                if updated != bounds && CanvasGroupHierarchy.validWorldFrame(updated) {
                    groups[ancestor].containerFrame = updated
                    enclosing = updated
                }
            }
        }
    }

    /// Jump across each obstruction instead of nudging by fixed steps. Prefer
    /// the nearest free position on the current row or column.
    private static func vacantPoster(near preferred: CGPoint, size: CGSize, blocked: [CGRect],
                                     within bounds: CGRect? = nil) -> CGRect? {
        let start: CGPoint
        if let bounds {
            guard CanvasGroupGeometry.isValid(bounds), bounds.width >= size.width, bounds.height >= size.height else { return nil }
            start = CGPoint(x: min(bounds.maxX - size.width, max(bounds.minX, preferred.x)),
                            y: min(bounds.maxY - size.height, max(bounds.minY, preferred.y)))
        } else { start = preferred }

        var best: CGRect?
        var bestDistance: CGFloat = .infinity
        for direction in 0..<4 {
            var frame = CGRect(origin: start, size: size)
            for _ in 0...blocked.count {
                if let bounds, !bounds.contains(frame) { break }
                let hits = blocked.filter {
                    frame.minX < $0.maxX && frame.maxX > $0.minX &&
                    frame.minY < $0.maxY && frame.maxY > $0.minY
                }
                guard !hits.isEmpty else {
                    let dx = frame.minX - preferred.x, dy = frame.minY - preferred.y
                    let distance = dx * dx + dy * dy
                    if distance < bestDistance { best = frame; bestDistance = distance }
                    break
                }
                // Directions are evaluated left/right before up/down so a
                // tie keeps connected nodes on the same horizontal run.
                switch direction {
                case 0: frame.origin.x = (hits.map(\.minX).min() ?? frame.minX) - size.width - 0.01
                case 1: frame.origin.x = hits.map(\.maxX).max() ?? frame.minX
                case 2: frame.origin.y = (hits.map(\.minY).min() ?? frame.minY) - size.height - 0.01
                default: frame.origin.y = hits.map(\.maxY).max() ?? frame.minY
                }
            }
            if bestDistance == 0 { break }
        }
        return best
    }
}
