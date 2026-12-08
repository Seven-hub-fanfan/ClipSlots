import Foundation
import ClipSlotsKit

struct ForgeUsageTrendData: Equatable {
    struct Bucket: Equatable {
        let start: Date
        let end: Date
        var succeeded = 0
        var other = 0
        var total: Int { succeeded + other }
    }

    let buckets: [Bucket]
    let latest: Int?
    let tickStep: Int
    let maximum: Int
    let calendar: Calendar

    init(usage: ForgeUsageDays, available: Bool = true) {
        calendar = usage.calendar
        let days = usage.daily.count
        let subdivisions = days == 7 ? 8 : days == 30 ? 2 : 1
        let daysPerBucket = days == 90 ? 2 : 1
        var values: [Bucket] = []
        for day in stride(from: 0, to: days, by: daysPerBucket) {
            guard let start = usage.calendar.date(byAdding: .day, value: day, to: usage.start),
                  let end = usage.calendar.date(byAdding: .day, value: min(days, day + daysPerBucket), to: usage.start) else { continue }
            // Divide between actual local midnights; spring and autumn clock
            // changes neither drop records nor create overlapping intervals.
            let length = end.timeIntervalSince(start) / Double(subdivisions)
            for part in 0..<subdivisions {
                values.append(.init(start: start.addingTimeInterval(Double(part) * length),
                                    end: part == subdivisions - 1 ? end : start.addingTimeInterval(Double(part + 1) * length)))
            }
        }
        if available {
            for record in usage.records {
                var lo = 0, hi = values.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if values[mid].end <= record.date { lo = mid + 1 } else { hi = mid }
                }
                guard values.indices.contains(lo), values[lo].start <= record.date else { continue }
                if record.outcome == .succeeded { values[lo].succeeded += 1 }
                else { values[lo].other += 1 }
            }
        }
        self.buckets = values
        latest = available ? values.lastIndex(where: { $0.start <= usage.now }) : nil
        let peak = values.map(\.total).max() ?? 0
        var step = 1
        var multiplier = 1
        while step * 6 < peak {
            if step == multiplier { step = 2 * multiplier }
            else if step == 2 * multiplier { step = 5 * multiplier }
            else { multiplier *= 10; step = multiplier }
        }
        tickStep = step
        maximum = step * 6
    }

    func layers(of bucket: Bucket, rows: Int) -> (succeeded: Int, total: Int) {
        guard bucket.total > 0 else { return (0, 0) }
        let total = min(rows, max(bucket.succeeded > 0 && bucket.other > 0 ? 2 : 1,
                                  Int((Double(bucket.total) / Double(maximum) * Double(rows)).rounded())))
        guard bucket.succeeded > 0 else { return (0, total) }
        guard bucket.other > 0 else { return (total, total) }
        let lower = Int((Double(bucket.succeeded) / Double(bucket.total) * Double(total)).rounded())
        return (max(1, min(total - 1, lower)), total)
    }
}

struct ForgeUsageTrendLayout: Equatable {
    let left: CGFloat
    let width: CGFloat
    let plotWidth: CGFloat
    let columns: Int
    let rows: Int
    let pitch: CGFloat
    let side: CGFloat
    let gutter: CGFloat
    let plotHeight: CGFloat
    let dateGroups: [Range<Int>]
    static let axisHeight: CGFloat = 43

    init(width: CGFloat, columns: Int, dailyLabels: Bool) {
        self.width = max(width, 1)
        let columnCount = max(columns, 1)
        self.columns = columnCount
        left = min(max(width / 13, 52), 57, width / 3)
        plotWidth = max(1, width - left)
        pitch = plotWidth / CGFloat(columnCount)
        let desiredHeight = min(346, max(158, plotWidth * 0.437))
        rows = min(36, max(10, Int((desiredHeight / pitch).rounded())))
        gutter = min(pitch * 0.23, max(0.75, min(1.65, pitch * 0.115)))
        side = pitch - gutter
        plotHeight = pitch * CGFloat(rows)

        let target = min(dailyLabels ? 7 : 12, columnCount, max(2, Int(plotWidth / 54)))
        dateGroups = (0..<target).map { index in
            let first = index * columnCount / target
            let end = (index + 1) * columnCount / target
            return first..<end
        }
    }

    func index(at point: CGPoint, latest: Int?) -> Int? {
        guard let latest, point.x >= left, point.x < width, point.y >= 0, point.y < plotHeight else { return nil }
        let index = min(columns - 1, Int((point.x - left) / pitch))
        return index <= latest ? index : nil
    }

    func x(ofColumn index: Int) -> CGFloat { left + (CGFloat(index) + 0.5) * pitch }
    func x(ofGroup group: Range<Int>) -> CGFloat {
        left + CGFloat(group.lowerBound + group.upperBound) / 2 * pitch
    }
}
