import SwiftUI
import ClipSlotsKit

/// Shared controls for sheets, popovers and plugin details.
struct AppControlButtonStyle: ButtonStyle {
    enum Role { case secondary, primary, row }
    var role: Role = .secondary
    var padded = true

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, role: role, padded: padded)
    }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let role: Role
        let padded: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovered = false
        private var inverted: Bool { role == .primary }
        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(inverted ? AppTheme.minimalCTAInk : AppTheme.minimalControlInk)
                .padding(.horizontal, padded ? (role == .row ? 8 : 14) : 0)
                .padding(.vertical, padded ? (role == .row ? 7 : 9) : 0)
                .frame(minHeight: role == .row ? 30 : 36)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(inverted ? AppTheme.minimalCTAFill :
                            AppTheme.softButtonBackground.opacity(role == .row && !hovered && !configuration.isPressed ? 0 : 1))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill((inverted ? AppTheme.minimalCTAInk : AppTheme.minimalControlInk)
                                    .opacity(configuration.isPressed ? 0.12 : (hovered ? 0.06 : 0)))
                        }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(role == .row || inverted ? .clear : AppTheme.subtleBorder, lineWidth: 0.5)
                }
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .opacity(enabled ? 1 : 0.38)
                .offset(y: configuration.isPressed ? 1 : 0)
                .onHover { hovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

struct AppNamingRequest: Identifiable {
    let id = UUID()
    let title: String
    let placeholder: String
    var initialValue = ""
    var confirmTitle = "确定"
    var icon = "doc.badge.plus"
    let commit: (String) -> Void
}

struct AppNamingSheet: View {
    let request: AppNamingRequest
    let onClose: () -> Void
    @State private var name: String
    @FocusState private var focused: Bool
    init(request: AppNamingRequest, onClose: @escaping () -> Void) {
        self.request = request
        self.onClose = onClose
        _name = State(initialValue: request.initialValue)
    }
    private var value: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func submit() {
        guard !value.isEmpty else { return }
        request.commit(value)
        onClose()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Image(systemName: request.icon)
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 44, height: 44)
                    .background(AppTheme.chipBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                AppLocalizedText(request.title).font(.system(size: 18, weight: .semibold))
            }
            TextField(AppInterfaceStrings.text(request.placeholder), text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .padding(12)
                .background(AppTheme.searchFieldBackground)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(focused ? AppTheme.minimalControlInk.opacity(0.5) : AppTheme.subtleBorder, lineWidth: 1))
                .focused($focused)
                .onSubmit(submit)
                .accessibilityLabel(AppInterfaceStrings.text(request.placeholder))
                .accessibilityIdentifier("app-naming-input")
            HStack(spacing: 8) {
                Spacer()
                Button(AppInterfaceStrings.text("取消"), action: onClose)
                    .buttonStyle(AppControlButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("app-naming-cancel")
                Button(AppInterfaceStrings.text(request.confirmTitle), action: submit)
                    .buttonStyle(AppControlButtonStyle(role: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(value.isEmpty)
                    .accessibilityIdentifier("app-naming-confirm")
            }
        }
        .padding(24)
        .frame(width: 400)
        .foregroundStyle(AppTheme.minimalControlInk)
        .background(AppTheme.windowBackground)
        .tint(AppTheme.minimalControlInk)
        .onAppear { focused = true }
    }
}
