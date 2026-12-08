import Foundation
import ClipSlotsKit

enum AppearanceDefaults {
    static let key = "appearanceMode"
    static let theme = ThemeMode.dark

    static func register(in defaults: UserDefaults) {
        defaults.register(defaults: [
            key: theme.rawValue,
            SlotNumberStyle.preferenceKey: SlotNumberStyle.defaultStyle.rawValue,
            GroupTabAppearance.preferenceKey: GroupTabAppearance.defaultStyle.rawValue,
        ])
    }

    static var currentRawValue: String {
        get { UserDefaults.standard.string(forKey: key) ?? theme.rawValue }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

enum LaunchDefaults {
    static let appliedBuildKey = "launch.defaults.appliedBuild"

    static func applyForUpdate(defaults: UserDefaults = .standard, build: String? = nil) {
        AppearanceDefaults.register(in: defaults)
        let version = build ?? Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? AppVersion.fallback
        guard defaults.string(forKey: appliedBuildKey) != version else { return }
        defaults.set(AppSkin.minimal.rawValue, forKey: AppSkin.defaultsKey)
        for key in [AgentBackendScope.sidebar.preferenceKey, AgentBackendScope.workspace.preferenceKey]
            where defaults.string(forKey: key) == nil {
            defaults.set(AgentBackendKind.deepseek.rawValue, forKey: key)
        }
        defaults.set(version, forKey: appliedBuildKey)
    }
}
