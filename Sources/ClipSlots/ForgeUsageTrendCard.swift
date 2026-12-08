import SwiftUI
import AppKit
import ClipSlotsKit

private enum ForgeTrendStyle {
    static var paper: Color { ForgeDashboardStyle.paper }
    static var hairline: Color { ForgeDashboardStyle.hairline }
    static var emptyCell: Color { TapSkin.tone(0xf5f5f5, 0x2a2a28) }
    static var otherCell: Color { TapSkin.tone(0xe0e0df, 0x62625d) }
    static var successCell: Color { TapSkin.tone(0x191919, 0xecebe8) }
    static var axisInk: Color { ForgeDashboardStyle.caption }
    static var axisMark: Color { TapSkin.tone(0xc9c9c5, 0x777770) }
    static var tooltipHeader: Color { TapSkin.tone(0xf6f6f5, 0x343431) }
}

struct ForgeUsageTrendCard: View {
    let usage: ForgeUsageDays
    @Binding var days: Int
    let width: CGFloat
    let available: Bool
    var dashboardChart: Binding<ForgeDashboardChart>? = nil
    var minHeight: CGFloat? = nil
    var refresh: () -> Void

    var body: some View {
        let series = ForgeUsageTrendData(usage: usage, available: available)
        let layout = ForgeUsageTrendLayout(width: width - 38, columns: series.buckets.count, dailyLabels: days == 7)
        ForgeDashboardPanel(minHeight: minHeight) {
            HStack(spacing: 8) {
                if let dashboardChart {
                    ForgeDashboardChartPicker(choice: dashboardChart)
                } else {
                    ForgeDashboardStyle.title("调用趋势")
                }
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(ForgeTrendStyle.axisMark)
                    .help(AppInterfaceStrings.text("成功与其他调用状态"))
                    .accessibilityHidden(true)
            }
        } actions: {
            Menu {
                Button(action: refresh) { AppLocalizedText("刷新用量") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: 24, height: 24)
            .background(ForgeDashboardStyle.buttonFill, in: Circle())
            .overlay(Circle().strokeBorder(ForgeTrendStyle.hairline).allowsHitTesting(false))
            .foregroundStyle(ForgeTrendStyle.axisInk)
            .accessibilityLabel(AppInterfaceStrings.text("调用趋势选项"))
        } content: {
            VStack(spacing: 21) {
                controls
                ForgeUsageTrendPlot(data: series, layout: layout)
                    .id(days)
            }
            .padding(.horizontal, 18)
            .padding(.top, 17)
            .padding(.bottom, 9)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("forge-usage-trend")
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 13) {
                total
                Spacer(minLength: 5)
                legend
                Spacer(minLength: 5)
                ForgeDashboardPeriodPicker(days: $days)
            }
            VStack(alignment: .leading, spacing: 9) {
                ViewThatFits(in: .horizontal) {
                    HStack { total; Spacer(minLength: 8); ForgeDashboardPeriodPicker(days: $days) }
                    VStack(alignment: .leading, spacing: 8) { total; ForgeDashboardPeriodPicker(days: $days) }
                }
                legend
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(ModelCenterStyle.ink)
    }

    private var total: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            AppLocalizedText("总调用").font(.system(size: 12)).foregroundStyle(ForgeTrendStyle.axisInk)
            Text(verbatim: available ? usage.records.count.formatted() : "—")
                .font(.system(size: 25, weight: .semibold, design: .monospaced))
                .accessibilityIdentifier("forge-trend-total")
        }.fixedSize()
    }

    private var legend: some View {
        HStack(spacing: 18) {
            legendItem("其他状态", color: ForgeTrendStyle.otherCell)
            legendItem("成功", color: ForgeTrendStyle.successCell)
        }.fixedSize()
    }

    private func legendItem(_ label: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            AppLocalizedText(label)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(ForgeTrendStyle.axisInk)
        }
    }

}

private struct ForgeUsageTrendPlot: View {
    let data: ForgeUsageTrendData
    let layout: ForgeUsageTrendLayout
    @State private var hover: Int?

    private var plotHeight: CGFloat { layout.plotHeight }
    private var elapsedHover: Int? {
        guard let hover, let latest = data.latest, hover <= latest, data.buckets.indices.contains(hover) else { return nil }
        return hover
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForgeUsageTrendGrid(data: data, layout: layout).equatable()
                .allowsHitTesting(false)
            dateAxis
                .allowsHitTesting(false)
            ForgeTrendHoverSurface { point in
                let index = point.flatMap {
                    layout.index(at: CGPoint(x: $0.x + layout.left, y: $0.y), latest: data.latest)
                }
                if index != hover { hover = index }
            }
                .frame(width: layout.plotWidth, height: plotHeight)
                .offset(x: layout.left)
                .accessibilityHidden(true)
            if let index = elapsedHover {
                hoverOverlay(index).allowsHitTesting(false)
            }
        }
        .frame(width: layout.width, height: plotHeight + ForgeUsageTrendLayout.axisHeight, alignment: .topLeading)
        .focusable()
        .onMoveCommand { direction in
            if direction == .left { adjust(-1) }
            else if direction == .right { adjust(1) }
        }
        .onExitCommand { hover = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AppInterfaceStrings.text("调用趋势"))
        .accessibilityValue(accessibleValue)
        .accessibilityAdjustableAction { direction in
            if direction == .increment { adjust(1) }
            else if direction == .decrement { adjust(-1) }
        }
        .accessibilityIdentifier("forge-trend-plot")
    }

    private func adjust(_ delta: Int) {
        guard let latest = data.latest else { return }
        hover = elapsedHover.map { min(latest, max(0, $0 + delta)) } ?? (delta > 0 ? 0 : latest)
    }

    private var accessibleValue: String {
        guard let index = elapsedHover else {
            return data.latest == nil ? AppInterfaceStrings.text("记录暂不可用") :
                "\(AppInterfaceStrings.text("总调用")): \(data.buckets.reduce(0) { $0 + $1.total })"
        }
        let bucket = data.buckets[index]
        return "\(tooltipDate(bucket)), \(AppInterfaceStrings.text("成功")) \(bucket.succeeded), \(AppInterfaceStrings.text("其他状态")) \(bucket.other)"
    }

    private var dateAxis: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(layout.dateGroups.enumerated()), id: \.offset) { index, group in
                let bucketIndex = group.lowerBound
                if data.buckets.indices.contains(bucketIndex) {
                    let highlighted = elapsedHover.map(group.contains) ?? false
                    Text(verbatim: formatDate(data.buckets[bucketIndex].start, full: false))
                        .font(.system(size: 11, weight: highlighted ? .semibold : .medium, design: .monospaced))
                        .foregroundStyle(highlighted ? ModelCenterStyle.ink : ForgeTrendStyle.axisInk)
                        .lineLimit(1)
                        .position(x: layout.x(ofGroup: group), y: plotHeight + 27)
                }
                if index > 0 {
                    Circle().fill(ForgeTrendStyle.axisMark).frame(width: 2, height: 2)
                        .position(x: layout.left + CGFloat(group.lowerBound) * layout.pitch, y: plotHeight + 27)
                }
            }
        }.frame(width: layout.width, height: plotHeight + ForgeUsageTrendLayout.axisHeight)
    }

    private func hoverOverlay(_ index: Int) -> some View {
        let bucket = data.buckets[index]
        let x = layout.x(ofColumn: index)
        let y = min(plotHeight - 1, max(1, plotHeight * (1 - CGFloat(bucket.total) / CGFloat(data.maximum))))
        let boxWidth: CGFloat = min(166, max(120, layout.plotWidth - 12))
        let margin: CGFloat = 9
        let right = x + margin
        let left = x - boxWidth - margin
        let boxX = max(0, min(layout.width - boxWidth, right + boxWidth <= layout.width ? right : left))
        let boxY = min(max(0, plotHeight - 109), max(0, y - 17))
        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                let guide = Path { path in
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: plotHeight))
                }
                context.stroke(guide, with: .color(ForgeTrendStyle.axisMark),
                               style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1, 4]))
                context.fill(Path(ellipseIn: CGRect(x: x - 5.5, y: y - 5.5, width: 11, height: 11)),
                             with: .color(ForgeTrendStyle.paper))
                context.fill(Path(ellipseIn: CGRect(x: x - 3.4, y: y - 3.4, width: 6.8, height: 6.8)),
                             with: .color(ForgeTrendStyle.successCell))
            }.frame(width: layout.width, height: plotHeight)

            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: tooltipDate(bucket))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ModelCenterStyle.ink)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 31, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(ForgeTrendStyle.tooltipHeader)
                VStack(alignment: .leading, spacing: 9) {
                    hoverItem("其他状态", value: bucket.other, color: ForgeTrendStyle.otherCell)
                    hoverItem("成功", value: bucket.succeeded, color: ForgeTrendStyle.successCell)
                }.padding(10)
            }
            .frame(width: boxWidth)
            .background(ForgeTrendStyle.paper)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(ForgeTrendStyle.hairline))
            .shadow(color: .black.opacity(0.08), radius: 5, y: 2)
            .offset(x: boxX, y: boxY)
        }
    }

    private func hoverItem(_ title: String, value: Int, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 4, height: 4)
            AppLocalizedText(title).font(.system(size: 11)).foregroundStyle(ForgeTrendStyle.axisInk)
            Spacer(minLength: 5)
            Text(verbatim: value.formatted())
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(ModelCenterStyle.ink)
        }
    }

    private func formatDate(_ date: Date, full: Bool) -> String {
        let locale = AppInterfaceLanguage.current().locale
        let style = Date.FormatStyle(locale: locale, calendar: data.calendar, timeZone: data.calendar.timeZone)
            .month(full ? .abbreviated : .defaultDigits).day()
        return date.formatted(style)
    }

    private func tooltipDate(_ bucket: ForgeUsageTrendData.Bucket) -> String {
        let start = formatDate(bucket.start, full: true)
        let calendar = data.calendar
        let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: bucket.start))
        if bucket.start == calendar.startOfDay(for: bucket.start), let nextDay, bucket.end >= nextDay {
            let lastDay = bucket.end.addingTimeInterval(-1)
            return calendar.isDate(bucket.start, inSameDayAs: lastDay) ? start :
                "\(start) – \(formatDate(lastDay, full: true))"
        }
        let time = Date.FormatStyle(locale: AppInterfaceLanguage.current().locale, calendar: calendar,
                                    timeZone: calendar.timeZone).hour().minute()
        let end = nextDay == bucket.end ? "24:00" : bucket.end.formatted(time)
        return "\(start) · \(bucket.start.formatted(time))–\(end)"
    }
}

/// Tracks only the grid, while leaving scrolling and any click below it to the
/// surrounding SwiftUI view. Its callback changes state only when crossing a column.
struct ForgeTrendHoverSurface: NSViewRepresentable {
    var update: (CGPoint?) -> Void

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.update = update
        return host
    }

    func updateNSView(_ nsView: Host, context: Context) { nsView.update = update }

    final class Host: NSView {
        var update: ((CGPoint?) -> Void)?
        private var tracking: NSTrackingArea?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }
        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseMoved(with event: NSEvent) { update?(convert(event.locationInWindow, from: nil)) }
        override func mouseExited(with event: NSEvent) { update?(nil) }
    }
}

private struct ForgeUsageTrendGrid: View, Equatable {
    let data: ForgeUsageTrendData
    let layout: ForgeUsageTrendLayout

    var body: some View {
        Canvas { context, _ in
            var empty = Path(), other = Path(), successful = Path(), ticks = Path(), stems = Path()
            for (column, bucket) in data.buckets.enumerated() {
                let layers = data.layers(of: bucket, rows: layout.rows)
                let x = layout.left + CGFloat(column) * layout.pitch + layout.gutter / 2
                for row in 0..<layout.rows {
                    let y = layout.plotHeight - CGFloat(row + 1) * layout.pitch + layout.gutter / 2
                    let rect = CGRect(x: x, y: y, width: layout.side, height: layout.side)
                    if row < layers.succeeded { successful.addRect(rect) }
                    else if row < layers.total { other.addRect(rect) }
                    else { empty.addRect(rect) }
                }
            }
            context.fill(empty, with: .color(ForgeTrendStyle.emptyCell))
            context.fill(other, with: .color(ForgeTrendStyle.otherCell))
            context.fill(successful, with: .color(ForgeTrendStyle.successCell))
            for step in 0...6 {
                let y = min(layout.plotHeight - 5, max(6, layout.plotHeight * (1 - CGFloat(step) / 6)))
                let dotX = layout.left - 17
                ticks.addEllipse(in: CGRect(x: dotX - 1.5, y: y - 1.5, width: 3, height: 3))
                stems.move(to: CGPoint(x: dotX + 2, y: y))
                stems.addLine(to: CGPoint(x: layout.left - 0.5, y: y))
                context.draw(Text(verbatim: tickLabel(step * data.tickStep))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(ForgeTrendStyle.axisInk),
                             at: CGPoint(x: dotX - 8, y: y), anchor: .trailing)
            }
            context.stroke(stems, with: .color(ForgeTrendStyle.hairline), lineWidth: 1)
            context.fill(ticks, with: .color(ForgeTrendStyle.axisMark))
        }.frame(width: layout.width, height: layout.plotHeight)
    }

    private func tickLabel(_ value: Int) -> String {
        guard value >= 1000 else { return value.formatted() }
        return (Double(value) / 1000).formatted(.number.precision(.fractionLength(0...1))) + "k"
    }
}
