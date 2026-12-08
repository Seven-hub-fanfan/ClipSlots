import SwiftUI
import ClipSlotsKit

enum ForgeOverviewSection: String {
    case dashboard = "仪表盘", activity = "调用明细", ranking = "模型排行榜", storage = "本机占用"

    var icon: String {
        switch self {
        case .dashboard: return "speedometer"
        case .activity: return "waveform.path"
        case .ranking: return "chart.bar.xaxis"
        case .storage: return "internaldrive"
        }
    }
}

enum ForgeConfigSection: String {
    case defaults = "默认模型", profiles = "API 配置", credentials = "用途与密钥", catalog = "模型目录", services = "服务与 CLI"

    var icon: String {
        switch self {
        case .defaults: return "bolt.horizontal"
        case .profiles: return "network"
        case .credentials: return "key"
        case .catalog: return "books.vertical"
        case .services: return "terminal"
        }
    }
}

struct SettingsModelSection: View {
    @ObservedObject var models: ModelWorkspaceStore
    let category: SettingsCategory
    @Binding var days: Int
    let width: CGFloat
    let openActivity: () -> Void
    @State private var profile: ModelProfile?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let message = models.message {
                HStack(spacing: 8) {
                    Label(message, systemImage: "info.circle").textSelection(.enabled)
                    Spacer(minLength: 6)
                    Button { models.message = nil } label: { Image(systemName: "xmark") }
                        .localizedAccessibilityLabel("关闭")
                }
                .padding(10).background(ModelCenterStyle.inset, in: RoundedRectangle(cornerRadius: 8))
            }
            if let section = category.overview {
                ModelUsageOverview(models: models, section: section, days: $days,
                    usage: ForgeUsageDays(days: days, records: models.usageRecords), width: width,
                    onOpenActivity: openActivity)
            } else if let section = category.configuration {
                ModelHubConfigurationView(models: models, section: section) { profile = $0 }
            }
        }
        .foregroundStyle(ModelCenterStyle.ink)
        .task { await models.load() }
        .sheet(item: $profile) { ModelProfileEditor(profile: $0, models: models) }
    }
}
