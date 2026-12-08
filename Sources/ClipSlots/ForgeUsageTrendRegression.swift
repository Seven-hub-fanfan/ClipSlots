#if DEBUG
import AppKit
import SwiftUI
import ClipSlotsKit
import Vision

@MainActor enum ForgeUsageTrendRegression {
    private struct FixtureView: View {
        let records: [ModelUsageRecord]
        let now: Date
        let calendar: Calendar
        let width: CGFloat
        @State private var days = 30
        var body: some View {
            ForgeUsageTrendCard(usage: .init(days: days, records: records, now: now, calendar: calendar),
                days: $days, width: width, available: true, refresh: {})
                .frame(width: width)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(ModelCenterStyle.sidebar)
        }
    }

    static func run(root: URL, check: (Bool, String) -> Void) async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2025, month: 6, day: 30, hour: 20))!
        let today = calendar.startOfDay(for: now)
        var profile = ModelProfile(); profile.name = "趋势样本"
        // Uneven, repeatable bursts with sparse days between peaks. These records
        // exist only in the isolated native test and are never saved to a ledger.
        let successPattern = [1, 3, 6, 15, 12, 4, 1, 0, 8, 7, 15, 3, 3, 1, 0, 21, 10, 8, 3, 1,
                              2, 3, 12, 9, 4, 4, 0, 1, 22, 11, 5, 4, 3, 0, 2, 6, 10, 15, 8, 3,
                              2, 1, 3, 25, 9, 6, 9, 4, 2, 1, 3, 5, 4, 2, 0, 4, 9, 16, 4, 2]
        let otherPattern = [9, 12, 8, 12, 21, 9, 19, 31, 6, 8, 13, 8, 3, 4, 15, 18, 48, 20, 0, 7,
                            5, 18, 27, 20, 12, 5, 21, 5, 10, 8, 13, 7, 12, 5, 12, 24, 20, 30, 10, 2,
                            13, 17, 10, 11, 27, 8, 17, 4, 18, 23, 11, 6, 8, 2, 3, 9, 15, 6, 17, 27]
        let records: [ModelUsageRecord] = (-89...0).flatMap { day -> [ModelUsageRecord] in
            let date = calendar.date(byAdding: .day, value: day, to: today)!
            return (0..<2).flatMap { part -> [ModelUsageRecord] in
                let index = ((day + 89) * 2 + part) % successPattern.count
                let time = date.addingTimeInterval(Double(part * 12 + 1) * 3600)
                return (0..<successPattern[index]).map { _ in .init(profile: profile, startedAt: time, outcome: .succeeded) }
                    + (0..<otherPattern[index]).map { index in
                        .init(profile: profile, startedAt: time, outcome: [.failed, .cancelled, .unknown][index % 3])
                    }
            }
        }
        func usage(_ days: Int) -> ForgeUsageDays { .init(days: days, records: records, now: now, calendar: calendar) }
        for (days, columns) in [(7, 56), (30, 60), (90, 45)] {
            let snapshot = usage(days)
            let data = ForgeUsageTrendData(usage: snapshot)
            check(data.buckets.count == columns, "\(days) days has the intended fixed time buckets")
            check(data.buckets.reduce(0) { $0 + $1.succeeded } == snapshot.records.filter { $0.outcome == .succeeded }.count
                && data.buckets.reduce(0) { $0 + $1.other } == snapshot.records.filter { $0.outcome != .succeeded }.count,
                "\(days) days aggregates each real call exactly once into the correct status layer")
            check(data.maximum >= data.buckets.map(\.total).max() ?? 0 && data.maximum == 6 * data.tickStep,
                  "\(days) days has a consistent and complete count scale")
        }
        let data = ForgeUsageTrendData(usage: usage(30))
        let layout = ForgeUsageTrendLayout(width: 776, columns: data.buckets.count, dailyLabels: false)
        check(layout.rows >= 24 && layout.dateGroups.count == 12 && layout.gutter > 0 &&
              abs(layout.side + layout.gutter - layout.pitch) < 0.001, "reference sized plot has an even square-cell grid and 12 date labels")
        check(layout.index(at: CGPoint(x: layout.x(ofColumn: 38), y: 15), latest: data.latest) == 38 &&
              layout.index(at: CGPoint(x: layout.left - 1, y: 15), latest: data.latest) == nil &&
              layout.index(at: CGPoint(x: layout.width - 1, y: layout.plotHeight + 2), latest: data.latest) == nil,
              "hover is aligned with columns and excludes both axes")
        let empty = ForgeUsageTrendData(usage: .init(days: 7, records: [], now: now, calendar: calendar))
        check(empty.buckets.allSatisfy { $0.total == 0 } && empty.latest == 54 && empty.maximum == 6,
              "empty history keeps a zero grid; future time buckets are not selectable")
        let unavailable = ForgeUsageTrendData(usage: usage(30), available: false)
        check(unavailable.latest == nil && unavailable.buckets.allSatisfy { $0.total == 0 },
              "unavailable data cannot produce false counts or hover details")
        var dst = Calendar(identifier: .gregorian); dst.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let spring = dst.date(from: DateComponents(year: 2025, month: 3, day: 9, hour: 23))!
        let dstCalls = (0..<23).map { hour in
            ModelUsageRecord(profile: profile, startedAt: dst.startOfDay(for: spring).addingTimeInterval(Double(hour) * 3600), outcome: .succeeded)
        }
        let dstSeries = ForgeUsageTrendData(usage: .init(days: 7, records: dstCalls, now: spring, calendar: dst))
        check(dstSeries.buckets.reduce(0) { $0 + $1.total } == 23
              && zip(dstSeries.buckets, dstSeries.buckets.dropFirst()).allSatisfy { $0.end == $1.start },
              "daylight saving transition preserves every hour and contiguous bucket borders")

        let pastAppearance = NSApp.appearance
        defer { NSApp.appearance = pastAppearance }
        for (name, width, height, dark) in [("light", 814.0, 505.0, false), ("dark", 814.0, 505.0, true), ("narrow", 426.0, 415.0, false)] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            NSApp.appearance = appearance
            let host = NSHostingView(rootView: FixtureView(records: records, now: now, calendar: calendar, width: width))
            let window = NSWindow(contentRect: NSRect(x: 80, y: 95, width: width + 24, height: height),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host; window.appearance = appearance
            window.acceptsMouseMovedEvents = true
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            defer { window.close() }
            func settle() async { try? await Task.sleep(for: .milliseconds(240)) }
            await settle()
            func trackingView(_ view: NSView) -> ForgeTrendHoverSurface.Host? {
                if let view = view as? ForgeTrendHoverSurface.Host { return view }
                return view.subviews.lazy.compactMap { trackingView($0) }.first
            }
            func capture(_ suffix: String? = nil) -> String {
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return "" }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                if let suffix {
                    try? bitmap.representation(using: .png, properties: [:])?
                        .write(to: root.appendingPathComponent("trend-\(name)\(suffix).png"))
                }
                guard let image = bitmap.cgImage else { return "" }
                let request = VNRecognizeTextRequest()
                request.recognitionLanguages = ["zh-Hans", "en-US"]
                do {
                    try VNImageRequestHandler(cgImage: image).perform([request])
                    return (request.results?.compactMap { $0.topCandidates(1).first?.string } ?? [])
                        .joined(separator: " ").replacingOccurrences(of: ",", with: "")
                } catch { return "" }
            }
            func showsTotal(_ text: String, days: Int) -> Bool {
                // Vision may split a number around the localized grouping separator.
                text.filter { !$0.isWhitespace && !",，.．".contains($0) }
                    .contains(String(usage(days).records.count))
            }
            func move(_ point: CGPoint, in tracking: ForgeTrendHoverSurface.Host) {
                if let event = NSEvent.mouseEvent(with: .mouseMoved, location: tracking.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 0, pressure: 0) {
                    tracking.mouseMoved(with: event)
                }
            }
            func clickPeriod(_ distanceFromRight: CGFloat) async {
                let top: CGFloat = 87
                let point = CGPoint(x: width + 24 - distanceFromRight,
                                    y: host.isFlipped ? top : host.bounds.height - top)
                let location = host.convert(point, to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                        NSApp.postEvent(event, atStart: false)
                    }
                }
                await settle()
            }
            if let tracking = trackingView(host) { move(CGPoint(x: -2, y: 18), in: tracking); await settle() }
            let initial = capture("")
            check(showsTotal(initial, days: 30) && initial.contains("总调用"),
                  "\(name) rendered card reports the actual 30-day total")
            if let tracking = trackingView(host) {
                let index = 22
                move(CGPoint(x: (CGFloat(index) + 0.5) * tracking.bounds.width / 60, y: 42), in: tracking)
                await settle()
                let hover = capture("-hover").filter { !$0.isWhitespace }
                check(hover.contains("6月12日") && hover.contains("12:00"), "\(name) native tracking pins the tooltip to June 12's correct bucket")
                move(CGPoint(x: -2, y: 18), in: tracking)
                await settle()
                check(!capture().filter({ !$0.isWhitespace }).contains("6月12日"), "\(name) tooltip clears outside the plot")
            } else { check(false, "\(name) has native plot geometry") }
            await clickPeriod(155)
            check(showsTotal(capture("-7days"), days: 7), "\(name) switches the real card to 7 days")
            await clickPeriod(57)
            check(showsTotal(capture("-90days"), days: 90), "\(name) switches the real card to 90 days")
        }
    }
}
#endif
