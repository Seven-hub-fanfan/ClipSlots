import SwiftUI
import ClipSlotsKit

struct ForgeDashboardMetrics: View {
    let usage: ForgeUsageDays
    let width: CGFloat
    let available: Bool

    private enum Metric: Int, CaseIterable, Identifiable {
        case successful, tokens, media, cost
        var id: Self { self }
        var title: String {
            switch self {
            case .successful: return "成功调用"
            case .tokens: return "已报告 Token"
            case .media: return "媒体产物"
            case .cost: return "预估消费"
            }
        }
    }

    var body: some View {
        let snapshot = snapshot()
        let count = width >= 640 ? 4 : 2
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: count), spacing: 12) {
            ForEach(Metric.allCases) { metric in
                HStack(alignment: .center, spacing: 5) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForgeDashboardStyle.title(metric.title)
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .accessibilityRemoveTraits(.isHeader)
                        Text(verbatim: snapshot.totals[metric.rawValue])
                            .font(.system(size: 24, weight: .semibold, design: .monospaced))
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .foregroundStyle(ModelCenterStyle.ink)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 0)
                    if width >= 510 {
                        sparkline(snapshot.series[metric.rawValue]).frame(width: width >= 900 ? 47 : 34, height: 32)
                    }
                }
                .padding(.horizontal, 13)
                .frame(minHeight: 76)
                .background(ForgeDashboardStyle.paper, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(ForgeDashboardStyle.hairline))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func snapshot() -> (totals: [String], series: [[Double]]) {
        let count = max(1, min(12, usage.daily.count))
        let blank = Array(repeating: Array(repeating: 0.0, count: count), count: 4)
        guard available else { return (Array(repeating: "—", count: 4), blank) }
        var series = blank
        var successes = 0
        var totalTokens: Int? = nil
        var totalMedia: Int? = nil
        var costs: [String: Double] = [:]
        for record in usage.records {
            guard let day = usage.calendar.dateComponents([.day], from: usage.start, to: record.date).day,
                  usage.daily.indices.contains(day) else { continue }
            let column = day * count / usage.daily.count
            if record.outcome == .succeeded {
                successes += 1
                series[Metric.successful.rawValue][column] += 1
            }
            for tokens in [record.inputTokens, record.outputTokens].compactMap({ $0 }) {
                let (sum, overflow) = (totalTokens ?? 0).addingReportingOverflow(tokens)
                totalTokens = overflow ? Int.max : sum
                series[Metric.tokens.rawValue][column] += Double(tokens)
            }
            if let media = record.mediaOutputs {
                let (sum, overflow) = (totalMedia ?? 0).addingReportingOverflow(media)
                totalMedia = overflow ? Int.max : sum
                series[Metric.media.rawValue][column] += Double(media)
            }
            if let amount = record.estimatedCost, let currency = record.currency {
                costs[currency, default: 0] += amount
                series[Metric.cost.rawValue][column] += amount
            }
        }
        if costs.count != 1 { series[Metric.cost.rawValue] = blank[Metric.cost.rawValue] }
        let costLabel = costs.keys.sorted().map { $0 + " " + String(format: "%.4f", costs[$0] ?? 0) }
            .joined(separator: " · ")
        return ([successes.formatted(), totalTokens?.formatted() ?? "—", totalMedia?.formatted() ?? "—",
                 costLabel.isEmpty ? "—" : costLabel], series)
    }

    private func sparkline(_ values: [Double]) -> some View {
        Canvas { context, size in
            guard let peak = values.max(), peak.isFinite, peak > 0 else { return }
            let pitch = size.width / CGFloat(values.count)
            for (index, value) in values.enumerated() where value > 0 {
                let height = max(3, CGFloat(value / peak) * size.height)
                let bar = CGRect(x: (CGFloat(index) + 0.5) * pitch - 0.8,
                                 y: size.height - height, width: 1.6, height: height)
                let color = ModelCenterStyle.ink.opacity(value == peak ? 0.72 : 0.22)
                context.fill(Path(roundedRect: bar, cornerRadius: 0.8), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

struct ForgeDashboardRecentCalls: View {
    let records: [ModelUsageRecord]
    let width: CGFloat
    let available: Bool
    var openActivity: () -> Void

    private var showsTokens: Bool { width >= 560 }
    private var showsCost: Bool { width >= 705 }

    var body: some View {
        ForgeDashboardPanel {
            ForgeDashboardStyle.title("最近调用")
        } actions: {
            Button(action: openActivity) {
                HStack(spacing: 5) {
                    AppLocalizedText("查看全部").font(.system(size: 11, weight: .medium))
                    Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .medium))
                }
                .padding(.horizontal, 8).frame(minHeight: 26)
                .background(ForgeDashboardStyle.paper, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(ForgeDashboardStyle.hairline))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("forge-dashboard-open-activity")
        } content: {
            VStack(spacing: 0) {
                row {
                    AppLocalizedText("时间 / 用途")
                } model: {
                    AppLocalizedText("模型")
                } status: {
                    AppLocalizedText("状态")
                } tokens: {
                    AppLocalizedText("Token 输入 / 输出")
                } cost: {
                    AppLocalizedText("预估消费")
                }
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(ForgeDashboardStyle.caption)
                .frame(height: 34)
                Divider()
                if !available || records.isEmpty {
                    AppLocalizedText(available ? "此范围内暂无调用记录" : "记录暂不可用")
                        .font(.system(size: 12))
                        .foregroundStyle(ModelCenterStyle.muted)
                        .frame(maxWidth: .infinity, minHeight: 62)
                } else {
                    let latest = records.sorted { $0.date > $1.date }.prefix(6)
                    ForEach(latest) { record in
                        row {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: record.date.formatted(.dateTime.month().day().hour().minute()))
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .lineLimit(1).minimumScaleFactor(0.75)
                                AppLocalizedText(record.scope.title).font(.system(size: 10))
                                    .foregroundStyle(ForgeDashboardStyle.caption).lineLimit(1)
                            }
                        } model: {
                            Text(verbatim: record.modelName).lineLimit(1)
                        } status: {
                            statusPill(record.outcome)
                        } tokens: {
                            Text(verbatim: "\(record.inputTokens.map { $0.formatted() } ?? "—") / \(record.outputTokens.map { $0.formatted() } ?? "—")")
                                .font(ModelCenterStyle.caption).lineLimit(1).minimumScaleFactor(0.75)
                        } cost: {
                            Text(verbatim: record.estimatedCost.map { "\(record.currency ?? "") \(String(format: "%.4f", $0))" } ?? "—")
                                .font(ModelCenterStyle.caption).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .font(.system(size: 12))
                        .frame(height: 40)
                        if record.id != latest.last?.id { Divider().opacity(0.55) }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("forge-dashboard-recent")
    }

    private func row<Time: View, Model: View, Status: View, Tokens: View, Cost: View>(
        @ViewBuilder _ time: () -> Time, @ViewBuilder model: () -> Model, @ViewBuilder status: () -> Status,
        @ViewBuilder tokens: () -> Tokens, @ViewBuilder cost: () -> Cost
    ) -> some View {
        HStack(spacing: 10) {
            time().frame(width: showsTokens ? 122 : 92, alignment: .leading)
            model().frame(maxWidth: .infinity, alignment: .leading)
            status().frame(width: 57, alignment: .leading)
            if showsTokens { tokens().frame(width: 112, alignment: .trailing) }
            if showsCost { cost().frame(width: 92, alignment: .trailing) }
        }.padding(.horizontal, 15)
    }

    private func statusPill(_ outcome: ModelUsageRecord.Outcome) -> some View {
        let title: String
        switch outcome {
        case .succeeded: title = "成功"
        case .failed: title = "失败"
        case .cancelled: title = "取消"
        case .unknown: title = "未知"
        }
        let color = outcome == .succeeded ? ModelCenterStyle.success : ModelCenterStyle.muted
        return HStack(spacing: 4) {
            Circle().fill(color).frame(width: 4, height: 4).accessibilityHidden(true)
            AppLocalizedText(title).lineLimit(1)
        }
        .foregroundStyle(color)
        .font(.system(size: 10, weight: .medium))
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(color.opacity(0.09), in: Capsule())
    }
}
