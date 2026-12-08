import SwiftUI
import ClipSlotsKit

/// Shared workspace surfaces, sampled from reference 1; no animated decoration.
enum ModelCenterStyle {
    static var surface: Color { TapSkin.tone(0xffffff, 0x20201f) }
    static var sidebar: Color { TapSkin.tone(0xf3f2f0, 0x181817) }
    static var inset: Color { TapSkin.tone(0xf8f7f6, 0x272726) }
    static var border: Color { TapSkin.tone(0xe4e3e0, 0x3a3a37) }
    static var ink: Color { TapSkin.tone(0x222321, 0xf1f0ed) }
    static var muted: Color { TapSkin.tone(0x777873, 0xa4a49c) }
    static var success: Color { TapSkin.tone(0x258269, 0x78b59c) }
    static let radius: CGFloat = 8
    static let caption = Font.system(size: 10, weight: .regular, design: .monospaced)
    static let metric = Font.system(size: 24, weight: .semibold, design: .monospaced)
}

struct ModelCenterPanel<Content: View>: View {
    var title: String
    private let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !title.isEmpty {
                Text(title).font(ModelCenterStyle.caption).foregroundStyle(ModelCenterStyle.muted)
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .frame(maxWidth: .infinity, alignment: .leading).background(ModelCenterStyle.sidebar)
                Divider()
            }
            content.padding(14)
        }
        .background(ModelCenterStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: ModelCenterStyle.radius))
        .overlay(RoundedRectangle(cornerRadius: ModelCenterStyle.radius).stroke(ModelCenterStyle.border, lineWidth: 1))
    }
}

struct ModelCenterTab: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? ModelCenterStyle.ink : ModelCenterStyle.muted)
                .padding(.horizontal, 12).frame(height: 32)
                .background(selected ? ModelCenterStyle.surface : .clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? ModelCenterStyle.border : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

extension ModelWorkspaceStore {
    func credentialScopes(for profile: ModelProfile) -> [ModelCredentialScope] {
        if profile.isCLI { return [] }
        if profile.managedRuntime == .gateway { return [.agent, .canvasAgent] }
        if profile.managedRuntime == .cloud,
           let provider = CanvasCloudConfiguration.Provider.allCases.first(where: { ModelSpecialProfiles.cloud($0).id == profile.id }) {
            return provider.isAvailable ? [ModelSpecialProfiles.cloudScope(provider)] : []
        }
        return ModelCredentialScope.available.filter {
            $0 != .evaluation && $0.kind == profile.kind
        }
    }
    /// Metadata-only status. Never read a secret in order to paint a row.
    func credentialStatus(_ profile: ModelProfile, scope: ModelCredentialScope) -> String {
        guard let resolved = try? ModelHubResolver.resolve(profile, services: document.services ?? []) else { return "地址待完善" }
        if !resolved.requiresKey { return "无需密钥" }
        let id = ModelCredentialBinding.id(profileID: profile.id, scope: scope)
        guard let binding = document.credentialBindings?[id],
              binding.origin == ModelAPIEndpoint.origin(resolved.endpoint) else { return "未配置" }
        return binding.migrationSource == nil ? "已绑定" : "旧密钥待验证"
    }
}
