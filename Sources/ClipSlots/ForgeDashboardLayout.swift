import SwiftUI
import ClipSlotsKit

enum ForgeDashboardChart: String, CaseIterable, Identifiable {
    case calls, ranking
    var id: Self { self }
    var title: String { self == .calls ? "调用趋势" : "模型排行榜" }
    var icon: String { self == .calls ? "waveform.path" : "chart.bar.xaxis" }
}

struct ForgeDashboardLayout {
    static let gap: CGFloat = 12
    let sideBySide: Bool
    let mainWidth: CGFloat
    let sideWidth: CGFloat
    let middleHeight: CGFloat

    init(width: CGFloat) {
        sideBySide = width >= 748
        let span = width - Self.gap
        sideWidth = sideBySide ? (span * 0.31).rounded(.down) : width
        mainWidth = sideBySide ? span - sideWidth : width
        let plotWidth = mainWidth - 38
        let tallestPlot = [56, 60, 45].map {
            ForgeUsageTrendLayout(width: plotWidth, columns: $0, dailyLabels: false).plotHeight
        }.max() ?? 0
        // Reserve the same height for every chart and period. The earliest
        // responsive row wraps its legend; narrower cards also wrap the picker.
        let controls: CGFloat = mainWidth >= 580 ? 30 : mainWidth >= 330 ? 55 : 90
        middleHeight = max(340, ceil(tallestPlot + controls + 134))
    }
}

enum ForgeDashboardStyle {
    static var rail: Color { TapSkin.tone(0xf3f2f1, 0x292927) }
    static var paper: Color { ModelCenterStyle.surface }
    static var hairline: Color { TapSkin.tone(0xecebe9, 0x41413d) }
    static var caption: Color { TapSkin.tone(0x7d7e79, 0xa2a29a) }
    static var buttonFill: Color { TapSkin.tone(0xf5f4f3, 0x30302d) }
    static let railHeight: CGFloat = 42
    static let outerRadius: CGFloat = 12
    static let innerRadius: CGFloat = 10

    static func title(_ title: String) -> some View {
        AppLocalizedText(title)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .tracking(0.35)
            .foregroundStyle(caption)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The dashboard panels use the same rail and inset surface as the trend card.
struct ForgeDashboardPanel<Title: View, Actions: View, Content: View>: View {
    var minHeight: CGFloat? = nil
    @ViewBuilder var title: () -> Title
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                title()
                Spacer(minLength: 8)
                actions()
            }
            .padding(.horizontal, 16)
            .frame(height: ForgeDashboardStyle.railHeight)
            content()
                .frame(maxWidth: .infinity, minHeight: minHeight.map { max(0, $0 - ForgeDashboardStyle.railHeight - 2) },
                       alignment: .topLeading)
                .background(ForgeDashboardStyle.paper, in: RoundedRectangle(cornerRadius: ForgeDashboardStyle.innerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: ForgeDashboardStyle.innerRadius)
                        .strokeBorder(ForgeDashboardStyle.hairline).allowsHitTesting(false)
                }
        }
        .padding(1)
        .frame(maxWidth: .infinity)
        .background(ForgeDashboardStyle.rail, in: RoundedRectangle(cornerRadius: ForgeDashboardStyle.outerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: ForgeDashboardStyle.outerRadius)
                .strokeBorder(ForgeDashboardStyle.hairline).allowsHitTesting(false)
        }
    }
}

struct ForgeDashboardChartPicker: View {
    @Binding var choice: ForgeDashboardChart
    @State private var presented = false

    var body: some View {
        Button { presented.toggle() } label: {
            HStack(spacing: 7) {
                ForgeDashboardStyle.title(choice.title)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ForgeDashboardStyle.caption)
            }
            .padding(.trailing, 4)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(AppInterfaceStrings.text("切换图表"))
        .accessibilityLabel(AppInterfaceStrings.text("切换图表"))
        .accessibilityValue(AppInterfaceStrings.text(choice.title))
        .accessibilityIdentifier("forge-dashboard-chart-picker")
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(spacing: 2) {
                ForEach(ForgeDashboardChart.allCases) { chart in
                    Button {
                        presented = false
                        choice = chart
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: chart.icon).frame(width: 17)
                            AppLocalizedText(chart.title)
                            Spacer()
                            if chart == choice { Image(systemName: "checkmark") }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(AppControlButtonStyle(role: .row))
                    .accessibilityAddTraits(chart == choice ? [.isSelected] : [])
                    .accessibilityIdentifier("forge-dashboard-chart-\(chart.rawValue)")
                }
            }
            .padding(7).frame(width: 172)
            .background(ForgeDashboardStyle.paper)
        }
    }
}

struct ForgeDashboardPeriodPicker: View {
    @Binding var days: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach([7, 30, 90], id: \.self) { range in
                let selected = days == range
                Button { days = range } label: {
                    Text(verbatim: "\(range) \(AppInterfaceStrings.text("天"))")
                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? ModelCenterStyle.ink : ForgeDashboardStyle.caption)
                        .padding(.horizontal, 9)
                        .frame(minWidth: 49, minHeight: 26)
                        .background(selected ? ForgeDashboardStyle.paper : .clear, in: Capsule())
                        .overlay { Capsule().strokeBorder(selected ? ForgeDashboardStyle.hairline : .clear) }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("forge-trend-period-\(range)")
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(ForgeDashboardStyle.rail, in: Capsule())
        .fixedSize()
    }
}
