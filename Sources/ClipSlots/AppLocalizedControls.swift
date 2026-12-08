import SwiftUI
import ClipSlotsKit

/// A language change updates labels in place without recreating the workspace,
/// its editors, or the canvas state.
struct AppLocalizedText: View {
    let key: String
    let arguments: [CVarArg]
    private let localizedArguments: ((AppInterfaceLanguage) -> [CVarArg])?
    private let localizedContent: ((AppInterfaceLanguage) -> String)?
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue

    init(_ key: String, _ arguments: CVarArg...) {
        self.key = key
        self.arguments = arguments
        self.localizedArguments = nil
        self.localizedContent = nil
    }
    init(_ key: String, arguments: [CVarArg]) {
        self.key = key
        self.arguments = arguments
        self.localizedArguments = nil
        self.localizedContent = nil
    }
    init(_ key: String, localizedArguments: @escaping (AppInterfaceLanguage) -> [CVarArg]) {
        self.key = key
        self.arguments = []
        self.localizedArguments = localizedArguments
        self.localizedContent = nil
    }
    init(content: @escaping (AppInterfaceLanguage) -> String) {
        self.key = ""
        self.arguments = []
        self.localizedArguments = nil
        self.localizedContent = content
    }
    var body: some View {
        let language = AppInterfaceLanguage.resolve(languageRaw)
        let values = localizedArguments?(language) ?? arguments
        Text(verbatim: localizedContent?(language) ?? (values.isEmpty ? AppInterfaceStrings.text(key, language: language) :
            AppInterfaceStrings.format(key, language: language, arguments: values)))
    }
}

extension Button where Label == AppLocalizedText {
    init(localizedContent: @escaping (AppInterfaceLanguage) -> String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.init(role: role, action: action) { AppLocalizedText(content: localizedContent) }
    }
    init(localized key: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.init(role: role, action: action) { AppLocalizedText(key) }
    }
    init(localized key: String, localizedArguments: @escaping (AppInterfaceLanguage) -> [CVarArg],
         role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.init(role: role, action: action) { AppLocalizedText(key, localizedArguments: localizedArguments) }
    }
}

extension Toggle where Label == AppLocalizedText {
    init(localizedContent: @escaping (AppInterfaceLanguage) -> String, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { AppLocalizedText(content: localizedContent) }
    }
    init(localized key: String, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { AppLocalizedText(key) }
    }
    init(localized key: String, localizedArguments: @escaping (AppInterfaceLanguage) -> [CVarArg], isOn: Binding<Bool>) {
        self.init(isOn: isOn) { AppLocalizedText(key, localizedArguments: localizedArguments) }
    }
}

extension Picker where Label == AppLocalizedText {
    init(localizedContent: @escaping (AppInterfaceLanguage) -> String, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content) {
        self.init(selection: selection, content: content) { AppLocalizedText(content: localizedContent) }
    }
    init(localized key: String, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content) {
        self.init(selection: selection, content: content) { AppLocalizedText(key) }
    }
}

/// The title and prompt update without replacing the native field or its draft.
extension TextField where Label == AppLocalizedText {
    init(localizedContent: @escaping (AppInterfaceLanguage) -> String, text: Binding<String>) {
        self.init(text: text) { AppLocalizedText(content: localizedContent) }
    }
    init(localizedContent: @escaping (AppInterfaceLanguage) -> String, text: Binding<String>, axis: Axis) {
        self.init(text: text, axis: axis) { AppLocalizedText(content: localizedContent) }
    }
    init(localized key: String, text: Binding<String>) {
        self.init(text: text) { AppLocalizedText(key) }
    }
    init(localized key: String, text: Binding<String>, axis: Axis) {
        self.init(text: text, axis: axis) { AppLocalizedText(key) }
    }
    init<F: ParseableFormatStyle>(localized key: String, value: Binding<F.FormatInput>, format: F)
        where F.FormatOutput == String {
        self.init(value: value, format: format) { AppLocalizedText(key) }
    }
    init<F: ParseableFormatStyle>(localized key: String, value: Binding<F.FormatInput?>, format: F)
        where F.FormatOutput == String {
        self.init(value: value, format: format) { AppLocalizedText(key) }
    }
}

extension Label where Title == AppLocalizedText, Icon == Image {
    init(localizedContent: @escaping (AppInterfaceLanguage) -> String, systemImage: String) {
        self.init { AppLocalizedText(content: localizedContent) } icon: { Image(systemName: systemImage) }
    }
    init(localized key: String, systemImage: String) {
        self.init { AppLocalizedText(key) } icon: { Image(systemName: systemImage) }
    }
    init(localized key: String, arguments: [CVarArg], systemImage: String) {
        self.init { AppLocalizedText(key, arguments: arguments) } icon: { Image(systemName: systemImage) }
    }
    init(localized key: String, localizedArguments: @escaping (AppInterfaceLanguage) -> [CVarArg], systemImage: String) {
        self.init { AppLocalizedText(key, localizedArguments: localizedArguments) } icon: { Image(systemName: systemImage) }
    }
}

extension Menu where Label == AppLocalizedText {
    init(localizedContent: @escaping (AppInterfaceLanguage) -> String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { AppLocalizedText(content: localizedContent) }
    }
}

extension DisclosureGroup where Label == AppLocalizedText {
    init(localizedContent: @escaping (AppInterfaceLanguage) -> String, @ViewBuilder content: @escaping () -> Content) {
        self.init(content: content) { AppLocalizedText(content: localizedContent) }
    }
}

private struct AppLocalizedComputedHelp: ViewModifier {
    let text: (AppInterfaceLanguage) -> String
    let accessibility: Bool
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    func body(content: Content) -> some View {
        let value = text(AppInterfaceLanguage.resolve(languageRaw))
        if accessibility { content.accessibilityLabel(value) }
        else { content.help(value) }
    }
}

private struct AppLocalizedDynamicHelp: ViewModifier {
    let key: String
    let arguments: (AppInterfaceLanguage) -> [CVarArg]
    let accessibility: Bool
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    func body(content: Content) -> some View {
        let language = AppInterfaceLanguage.resolve(languageRaw)
        let text = AppInterfaceStrings.format(key, language: language, arguments: arguments(language))
        if accessibility { content.accessibilityLabel(text) }
        else { content.help(text) }
    }
}

private struct AppLocalizedHelp: ViewModifier {
    let key: String
    let arguments: [CVarArg]
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    func body(content: Content) -> some View {
        let language = AppInterfaceLanguage.resolve(languageRaw)
        return content.help(arguments.isEmpty ? AppInterfaceStrings.text(key, language: language) :
            AppInterfaceStrings.format(key, language: language, arguments: arguments))
    }
}

private struct AppLocalizedAccessibilityLabel: ViewModifier {
    let key: String
    let arguments: [CVarArg]
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    func body(content: Content) -> some View {
        let language = AppInterfaceLanguage.resolve(languageRaw)
        return content.accessibilityLabel(arguments.isEmpty ? AppInterfaceStrings.text(key, language: language) :
            AppInterfaceStrings.format(key, language: language, arguments: arguments))
    }
}

private struct AppLocalizedAccessibilityValue: ViewModifier {
    let key: String
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    func body(content: Content) -> some View {
        content.accessibilityValue(AppInterfaceStrings.text(key, language: AppInterfaceLanguage.resolve(languageRaw)))
    }
}

extension View {
    func localizedHelp(content: @escaping (AppInterfaceLanguage) -> String) -> some View {
        modifier(AppLocalizedComputedHelp(text: content, accessibility: false))
    }
    func localizedAccessibilityLabel(content: @escaping (AppInterfaceLanguage) -> String) -> some View {
        modifier(AppLocalizedComputedHelp(text: content, accessibility: true))
    }
    func localizedHelp(_ key: String, localizedArguments: @escaping (AppInterfaceLanguage) -> [CVarArg]) -> some View {
        modifier(AppLocalizedDynamicHelp(key: key, arguments: localizedArguments, accessibility: false))
    }
    func localizedAccessibilityLabel(_ key: String, localizedArguments: @escaping (AppInterfaceLanguage) -> [CVarArg]) -> some View {
        modifier(AppLocalizedDynamicHelp(key: key, arguments: localizedArguments, accessibility: true))
    }
    func localizedHelp(_ key: String, _ arguments: CVarArg...) -> some View {
        modifier(AppLocalizedHelp(key: key, arguments: arguments))
    }
    func localizedAccessibilityLabel(_ key: String, _ arguments: CVarArg...) -> some View {
        modifier(AppLocalizedAccessibilityLabel(key: key, arguments: arguments))
    }
    func localizedAccessibilityValue(_ key: String) -> some View {
        modifier(AppLocalizedAccessibilityValue(key: key))
    }
}
