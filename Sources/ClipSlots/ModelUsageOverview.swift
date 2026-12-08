import SwiftUI
import AppKit
import ClipSlotsKit

struct ForgeUsageDays {
    let start: Date
    let now: Date
    let calendar: Calendar
    let records: [ModelUsageRecord]
    let daily: [Int]

    init(days: Int, records: [ModelUsageRecord], now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: 1 - days, to: today) ?? today
        var counts = Array(repeating: 0, count: days)
        let included = records.filter { $0.date >= start && $0.date <= now }
        for record in included {
            let day = calendar.dateComponents([.day], from: start, to: record.date).day ?? -1
            if counts.indices.contains(day) { counts[day] += 1 }
        }
        self.start = start
        self.now = now
        self.calendar = calendar
        self.records = included
        daily = counts
    }
}

struct ModelUsageOverview: View {
    @ObservedObject var models: ModelWorkspaceStore
    let section: ForgeOverviewSection
    @Binding var days: Int
    let usage: ForgeUsageDays
    let width: CGFloat
    var onOpenActivity: () -> Void
    @AppStorage("clipflow.forgeDashboard.chart") private var dashboardChart = ForgeDashboardChart.calls.rawValue
    @State private var scope = ""
    @State private var outcome = ""
    @State private var search = ""
    @State private var expanded = false
    private var records: [ModelUsageRecord] {
        periodRecords.filter {
            (scope.isEmpty || $0.scope.rawValue == scope)
                && (outcome.isEmpty || $0.outcome.rawValue == outcome)
                && (search.isEmpty || ($0.modelName + " " + $0.modelID).localizedCaseInsensitiveContains(search))
        }.sorted { $0.date > $1.date }
    }
    private var periodRecords: [ModelUsageRecord] { usage.records }
    private var selectedChart: Binding<ForgeDashboardChart> {
        Binding(get: { ForgeDashboardChart(rawValue: dashboardChart) ?? .calls },
                set: { dashboardChart = $0.rawValue })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if section == .ranking || section == .activity {
                HStack {
                    Spacer(minLength: 4)
                    if section == .ranking {
                    HStack(spacing: 2) {
                        ForEach([7, 30, 90], id: \.self) { range in
                            ForgeSegment(title: "\(range) \(AppInterfaceStrings.text("天"))", selected: days == range) { days = range }
                        }
                    }.padding(2).background(ModelCenterStyle.inset, in: RoundedRectangle(cornerRadius: 8))
                    Button { Task { await models.refreshUsage() } } label: { Image(systemName: "arrow.clockwise") }
                        .help("刷新用量").accessibilityLabel("刷新用量")
                        .buttonStyle(ForgeActionStyle())
                    } else {
                        Button("导出 CSV", action: export).buttonStyle(ForgeActionStyle())
                            .disabled(records.isEmpty || models.usageError != nil)
                            .accessibilityIdentifier("model-usage-export")
                    }
                }
            }
            if let error = models.usageError {
                Label(error, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(.orange)
            }
            switch section {
            case .dashboard:
                dashboard
            case .activity:
                ForgeUsageTrendCard(usage: usage, days: $days, width: width, available: models.usageError == nil) {
                    Task { await models.refreshUsage() }
                }
                details
            case .ranking:
                ForgeModelRanking(records: periodRecords)
            case .storage:
                ForgeStoragePanel(width: width)
            }
        }.task { await models.refreshUsage() }
    }

    private var dashboard: some View {
        let geometry = ForgeDashboardLayout(width: width)
        let layout = geometry.sideBySide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: ForgeDashboardLayout.gap))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: ForgeDashboardLayout.gap))
        let available = models.usageError == nil
        return VStack(spacing: ForgeDashboardLayout.gap) {
            ForgeDashboardMetrics(usage: usage, width: width, available: available)
            layout {
                dashboardChartPanel(geometry, available: available)
                    .frame(width: geometry.mainWidth)
                ForgeStoragePanel(width: geometry.sideWidth,
                                  dashboardHeight: geometry.sideBySide ? geometry.middleHeight : nil)
                    .frame(width: geometry.sideWidth)
            }
            ForgeDashboardRecentCalls(records: periodRecords, width: width, available: available,
                                      openActivity: onOpenActivity)
        }
    }

    @ViewBuilder private func dashboardChartPanel(_ geometry: ForgeDashboardLayout, available: Bool) -> some View {
        switch selectedChart.wrappedValue {
        case .calls:
            ForgeUsageTrendCard(usage: usage, days: $days, width: geometry.mainWidth, available: available,
                                dashboardChart: selectedChart, minHeight: geometry.middleHeight) {
                Task { await models.refreshUsage() }
            }
        case .ranking:
            ForgeModelRanking(records: available ? periodRecords : [],
                              dashboard: .init(chart: selectedChart, days: $days, height: geometry.middleHeight))
        }
    }
    private var details: some View {
        ModelCenterPanel("") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        TextField("筛选模型", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                        Picker("用途", selection: $scope) {
                            Text("全部用途").tag("")
                            ForEach(ModelCredentialScope.available.filter { $0 != .evaluation }) { Text($0.title).tag($0.rawValue) }
                        }.labelsHidden().frame(width: 142)
                        Picker("状态", selection: $outcome) {
                            Text("全部状态").tag("")
                            Text("成功").tag("succeeded"); Text("失败").tag("failed")
                            Text("取消").tag("cancelled"); Text("未知 / 进行中").tag("unknown")
                        }.labelsHidden().frame(width: 115)
                        Spacer(minLength: 0)
                    }
                    if records.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "chart.bar.xaxis").font(.system(size: 24)).foregroundStyle(ModelCenterStyle.muted)
                            Text(models.usageError == nil ? "此范围内暂无调用记录" : "记录暂不可用").font(.system(size: 13))
                        }.frame(maxWidth: .infinity).padding(.vertical, 28)
                    } else {
                        if width < 535 {
                            ScrollView(.horizontal) { usageTable.frame(width: 520) }
                        } else { usageTable }
                    }
                }
            }
    }
    private var usageTable: some View {
        VStack(spacing: 0) {
            HStack {
                Text("时间 / 用途").frame(width: 116, alignment: .leading)
                Text("模型").frame(maxWidth: .infinity, alignment: .leading)
                Text("TOKEN 输入 / 输出").frame(width: 116, alignment: .trailing)
                Text("预估消费").frame(width: 108, alignment: .trailing)
                Text("状态").frame(width: 58)
            }.font(ModelCenterStyle.caption).foregroundStyle(ModelCenterStyle.muted).padding(.vertical, 9)
            Divider()
            ForEach(Array(records.prefix(expanded ? 500 : 12))) { record in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.date.formatted(date: .numeric, time: .shortened)).font(.system(size: 10, design: .monospaced))
                        Text(record.scope.title).font(.system(size: 10)).foregroundStyle(ModelCenterStyle.muted)
                    }.frame(width: 116, alignment: .leading)
                    Text(record.modelName).font(.system(size: 12)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(record.inputTokens.map(String.init) ?? "—") / \(record.outputTokens.map(String.init) ?? "—")")
                        .font(ModelCenterStyle.caption).frame(width: 116, alignment: .trailing)
                    Text(record.estimatedCost.map { "\(record.currency ?? "") \(String(format: "%.4f", $0))" } ?? "未计价")
                        .font(ModelCenterStyle.caption).frame(width: 108, alignment: .trailing)
                    Text(outcomeTitle(record.outcome)).font(.system(size: 10))
                        .foregroundStyle(record.outcome == .succeeded ? ModelCenterStyle.success : ModelCenterStyle.muted)
                        .frame(width: 58)
                }.padding(.vertical, 10)
                Divider().opacity(0.6)
            }
            if records.count > 12 {
                Button(expanded ? "收起" : "展开明细（最多 500 条）") { expanded.toggle() }.padding(.top, 12)
            }
        }
    }
    private func outcomeTitle(_ value: ModelUsageRecord.Outcome) -> String {
        switch value { case .succeeded: return "成功"; case .failed: return "失败"; case .cancelled: return "取消"; case .unknown: return "未知" }
    }
    private func export() {
        let snapshot = records
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ClipFlow-用量-\(Date().formatted(.iso8601.year().month().day().dateSeparator(.dash))).csv"
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            do { try ModelUsageLedger.csv(snapshot).write(to: url, atomically: true, encoding: .utf8) }
            catch { models.message = "用量导出失败，请检查目标目录权限。" }
        }
    }
}
