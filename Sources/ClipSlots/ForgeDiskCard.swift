import SwiftUI
import ClipSlotsKit

struct ForgeDiskCard: View {
    let footprint: ForgeFootprint?
    let width: CGFloat
    let refreshing: Bool
    @Binding var highlighted: ForgeFootprint.Area?
    var dashboardHeight: CGFloat? = nil
    let onRefresh: () -> Void
    private var wide: Bool { width >= 600 }
    private var inset: CGFloat { wide ? 22 : 14 }
    private var ink: Color { TapSkin.tone(0x1f2021, 0xefedef) }
    private var muted: Color { TapSkin.tone(0x939194, 0xaaa7ad) }

    var body: some View {
        if let dashboardHeight {
            ForgeDashboardPanel(minHeight: dashboardHeight) {
                ForgeDashboardStyle.title("磁盘分布")
            } actions: {
                Button(action: onRefresh) {
                    refreshIcon
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 24, height: 24)
                        .background(ForgeDashboardStyle.buttonFill, in: Circle())
                        .overlay(Circle().strokeBorder(ForgeDashboardStyle.hairline))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppInterfaceStrings.text("刷新占用"))
                .disabled(refreshing)
            } content: {
                if let footprint {
                    compactDistribution(footprint, height: dashboardHeight)
                } else {
                    ProgressView().controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: dashboardHeight - ForgeDashboardStyle.railHeight - 2)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("forge-dashboard-storage")
        } else {
            detailCard
        }
    }

    private var detailCard: some View {
        Group {
            if let footprint {
                distribution(footprint)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    AppLocalizedText("磁盘分布").font(.system(size: 16, weight: .semibold))
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 160)
                }
            }
        }
        .foregroundStyle(ink)
        .padding(.horizontal, inset)
        .padding(.top, wide ? 36 : 20)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ModelCenterStyle.surface, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(TapSkin.tone(0xf0eff0, 0x373534), lineWidth: 0.7))
        .overlay(alignment: .topTrailing) {
            Button(action: onRefresh) {
                refreshIcon
            }
            .buttonStyle(ForgeActionStyle())
            .accessibilityLabel(AppInterfaceStrings.text("刷新占用"))
            .disabled(refreshing).padding(9)
        }
    }

    private var refreshIcon: some View {
        Image(systemName: "arrow.clockwise").opacity(refreshing ? 0 : 1)
            .overlay { if refreshing { ProgressView().controlSize(.small) } }
    }

    private func compactDistribution(_ footprint: ForgeFootprint, height: CGFloat) -> some View {
        let total = footprint.disk.isEmpty ? nil : footprint.disk.values.reduce(0, +)
        let side = min(258, max(1, width - 40), max(1, height - ForgeDashboardStyle.railHeight - 156))
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    if footprint.disk.count < ForgeFootprint.Area.allCases.count {
                        ForgeDashboardStyle.title("已测磁盘")
                    }
                    Text(Self.size(total)).font(.system(size: 24, weight: .semibold, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
                Spacer(minLength: 1)
                VStack(alignment: .trailing, spacing: 3) {
                    AppLocalizedText("App 内存").font(.system(size: 10)).foregroundStyle(muted)
                    Text(Self.size(footprint.resident)).font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                }.fixedSize()
            }.frame(height: 40, alignment: .bottom)
            ForgeDiskPie(slices: footprint.slices, highlighted: $highlighted)
                .frame(width: side, height: side)
                .frame(maxWidth: .infinity)
            diskLegend(footprint, gap: 2, rowHeight: 21)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14).padding(.bottom, 11)
        .foregroundStyle(ink)
    }

    private func distribution(_ footprint: ForgeFootprint) -> some View {
        let available = max(0, width - 2 * inset)
        let side = min(330, max(130, available * (wide ? 0.52 : 0.45)))
        let summaryWidth = min(254, max(170, available - side - 16))
        let chart = ForgeDiskPie(slices: footprint.slices, highlighted: $highlighted)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                summary(footprint).frame(width: summaryWidth, height: max(220, side - 15), alignment: .topLeading)
                chart.frame(width: side, height: side)
            }
            VStack(alignment: .leading, spacing: 18) {
                summary(footprint)
                chart.frame(width: min(264, available), height: min(264, available))
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func summary(_ footprint: ForgeFootprint) -> some View {
        let total = footprint.disk.isEmpty ? nil : footprint.disk.values.reduce(0, +)
        return VStack(alignment: .leading, spacing: 0) {
            Text(Self.size(total)).font(.system(size: wide ? 32 : 27, weight: .semibold))
                .tracking(-0.9).monospacedDigit().lineLimit(1)
            AppLocalizedText(footprint.disk.count == ForgeFootprint.Area.allCases.count ? "磁盘分布" : "已测磁盘")
                .font(.system(size: 14, weight: .medium)).padding(.top, 1)

            diskLegend(footprint, gap: wide ? 12 : 6, rowHeight: 24)
                .padding(.horizontal, -5).padding(.top, wide ? 23 : 18)

            Spacer(minLength: 24)
            VStack(alignment: .leading, spacing: 5) {
                AppLocalizedText("App 内存").font(.system(size: 12)).foregroundStyle(muted)
                Text(Self.size(footprint.resident)).font(.system(size: 16, weight: .semibold)).monospacedDigit()
            }.padding(.bottom, wide ? 9 : 0)
        }
    }

    private func diskLegend(_ footprint: ForgeFootprint, gap: CGFloat, rowHeight: CGFloat) -> some View {
        VStack(spacing: gap) {
                ForEach(ForgeFootprint.Area.allCases) { area in
                    let slice = footprint.slices.first { $0.id == area }
                    let bytes = footprint.disk[area]
                    let percent = slice.map { ForgeDiskPie.label($0.share) } ?? (bytes == nil ? "—" : "0%")
                    HStack(spacing: wide ? 9 : 6) {
                        Image(systemName: area.icon).font(.system(size: wide ? 14 : 12, weight: .medium))
                            .frame(width: wide ? 18 : 14)
                        Text(AppInterfaceStrings.text(area.shortTitle) + " · " + percent)
                            .font(.system(size: wide ? 15 : 13)).lineLimit(1).minimumScaleFactor(0.85)
                        Spacer(minLength: 4)
                        Text(Self.size(bytes)).font(.system(size: wide ? 12 : 11, weight: .medium))
                            .foregroundStyle(ink.opacity(0.7)).lineLimit(1).monospacedDigit().layoutPriority(1)
                    }
                    .padding(.horizontal, 5).frame(minHeight: rowHeight)
                    .background(highlighted == area ? ModelCenterStyle.inset : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                    .onHover { over in
                        if over, slice != nil { highlighted = area }
                        else if highlighted == area { highlighted = nil }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel([AppInterfaceStrings.text(area.rawValue), Self.size(bytes), percent].joined(separator: ", "))
                }
        }
    }

    private static func size(_ bytes: Int64?) -> String {
        guard let bytes else { return "—" }
        return bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }
}
