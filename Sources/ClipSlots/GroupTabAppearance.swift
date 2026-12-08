import SwiftUI

enum GroupTabAppearance: String, CaseIterable, Identifiable {
    case connected, gentle, wild
    static let preferenceKey = "groupTabAppearance"
    static let defaultStyle = Self.wild
    var id: String { rawValue }
    var title: String {
        switch self {
        case .connected: return "圆角连接"
        case .gentle: return "轻柔胶囊"
        case .wild: return "狂野流体"
        }
    }
    static func resolve(_ raw: String?) -> Self { Self(rawValue: raw ?? "") ?? defaultStyle }
    var height: CGFloat { self == .wild ? 30 : 28 }
    var radius: CGFloat { self == .gentle ? 14 : (self == .wild ? 10 : 8) }
    var spacing: CGFloat { self == .wild ? 6 : 10 }
    var padding: CGFloat { self == .wild ? 10 : 12 }
    var pressScale: CGFloat { self == .wild ? 0.985 : 0.993 }
    var fillOpacity: Double { self == .wild ? 1 : 0.94 }
    var transitionDuration: Double { self == .gentle ? 0.22 : 0.24 }
}

private struct GroupTabAppearanceKey: EnvironmentKey {
    static let defaultValue = GroupTabAppearance.defaultStyle
}
extension EnvironmentValues {
    var groupTabAppearance: GroupTabAppearance {
        get { self[GroupTabAppearanceKey.self] }
        set { self[GroupTabAppearanceKey.self] = newValue }
    }
}

/// Observe this preference only at the row, without invalidating the slot grid.
struct GroupTabAppearanceScope<Content: View>: View {
    @AppStorage(GroupTabAppearance.preferenceKey) private var raw = GroupTabAppearance.defaultStyle.rawValue
    @ViewBuilder let content: (GroupTabAppearance) -> Content
    var body: some View {
        let appearance = GroupTabAppearance.resolve(raw)
        content(appearance).environment(\.groupTabAppearance, appearance)
    }
}
