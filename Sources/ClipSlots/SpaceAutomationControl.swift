import SwiftUI
import ClipSlotsKit

/// Directional symbols for the two commands inside the automation panel.
private struct SpaceAutomationGlyph: Shape {
    enum Kind { case store, paste }
    var kind: Kind

    func path(in rect: CGRect) -> Path {
        var path = Path()
        func move(_ x: CGFloat, _ y: CGFloat) { path.move(to: CGPoint(x: x, y: y)) }
        func line(_ x: CGFloat, _ y: CGFloat) { path.addLine(to: CGPoint(x: x, y: y)) }
        func curve(_ x: CGFloat, _ y: CGFloat, _ cx: CGFloat, _ cy: CGFloat) {
            path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: cx, y: cy))
        }

        switch kind {
        case .store:
            move(12, 3); line(12, 13)
            move(8, 9); line(12, 13); line(16, 9)
            move(4, 13); line(4, 18.5); curve(6.5, 21, 4, 21)
            line(17.5, 21); curve(20, 18.5, 20, 21); line(20, 13)
        case .paste:
            path.addRoundedRect(in: CGRect(x: 7, y: 3, width: 6, height: 4),
                                cornerSize: CGSize(width: 1.5, height: 1.5))
            move(7, 5); line(5, 5); curve(3, 7, 3, 5); line(3, 19)
            curve(5, 21, 3, 21); line(15, 21); curve(17, 19, 17, 21); line(17, 18)
            move(13, 5); line(15, 5); curve(17, 7, 17, 5); line(17, 8)
            move(10, 13); line(22, 13)
            move(18, 9); line(22, 13); line(18, 17)
        }
        return path.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
    }
}

private enum SpaceAutomationMode: String {
    case store, paste

    var title: String { self == .store ? "自动存储" : "自动粘贴" }
    var glyph: SpaceAutomationGlyph.Kind { self == .store ? .store : .paste }
    var tint: Color {
        self == .store ? TapSkin.tone(0x177250, 0x79d7ad) : TapSkin.tone(0x315cc7, 0xa4bcff)
    }
    var hint: String {
        self == .store ? "按保存快捷键写入下一个空槽" : "按粘贴快捷键使用下一个非空槽"
    }

    func icon(active: Bool, side: CGFloat) -> some View {
        SpaceAutomationGlyph(kind: glyph)
            .stroke(active ? tint : Neu.ink.opacity(0.62),
                    style: StrokeStyle(lineWidth: side / 12, lineCap: .round, lineJoin: .round))
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

/// Observes switches locally; only the open panel subscribes to cursor preview updates.
struct SpaceAutomationControl: View {
    let store: SlotStoreObservable
    @ObservedObject var autoMode: AutoModeState
    let saveShortcut: String
    let pasteShortcut: String
    @State private var presented = false

    var body: some View {
        Button { presented.toggle() } label: {
            CompactActionLabel(title: "自动", icon: "bolt")
        }
        .buttonStyle(CompactActionStyle())
        .localizedAccessibilityLabel("自动")
        .accessibilityValue(Text(verbatim: status))
        .help(status)
        .accessibilityIdentifier("editor-automation")
        .fixedSize()
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            SpaceAutomationPanel(store: store, ui: store.transientUI, autoMode: autoMode,
                                 saveShortcut: saveShortcut, pasteShortcut: pasteShortcut)
        }
        .onChange(of: autoMode.autoStoreEnabled) { _ in refreshPreviews() }
        .onChange(of: autoMode.autoPasteEnabled) { _ in refreshPreviews() }
        .onChange(of: autoMode.autoAdvanceEnabled) { _ in refreshPreviews() }
    }

    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    private var status: String {
        let language = AppInterfaceLanguage.resolve(languageRaw)
        let t = { AppInterfaceStrings.text($0, language: language) }
        return "\(t("自动存储")) · \(t(autoMode.autoStoreEnabled ? "开启" : "关闭状态")) / "
            + "\(t("自动粘贴")) · \(t(autoMode.autoPasteEnabled ? "开启" : "关闭状态"))"
    }

    private func refreshPreviews() {
        DispatchQueue.main.async { store.recomputeAutoPreviews() }
    }
}

struct SpaceAutomationPanel: View {
    let store: SlotStoreObservable
    @ObservedObject var ui: TransientUIStore
    @ObservedObject var autoMode: AutoModeState
    let saveShortcut: String
    let pasteShortcut: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AppLocalizedText("自动化").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 5)
            modeRow(.store, isOn: $autoMode.autoStoreEnabled, shortcut: saveShortcut,
                    target: ui.autoStorePreview, onBack: store.autoStoreCursorGoBack,
                    onReset: store.autoStoreCursorReset)
            Divider().padding(.horizontal, 5)
            modeRow(.paste, isOn: $autoMode.autoPasteEnabled, shortcut: pasteShortcut,
                    target: ui.autoPastePreview, onBack: store.autoPasteCursorGoBack,
                    onReset: store.autoPasteCursorReset)
            Divider().padding(.horizontal, 5)
            Toggle(isOn: $autoMode.autoAdvanceEnabled) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.forward.circle").font(.system(size: 14, weight: .medium))
                        .frame(width: 16)
                    AppLocalizedText("自动切换").font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 8)
                    AppLocalizedText(autoMode.autoAdvanceEnabled ? "跨组、跨页" : "仅本组")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch).controlSize(.small)
            .localizedAccessibilityLabel("自动切换")
            .localizedHelp("开启后：自动存储/粘贴可跨组、跨页推进；关闭则只在当前组内循环")
            .accessibilityIdentifier("editor-auto-advance")
            .padding(.horizontal, 8).frame(minHeight: 35)
        }
        .padding(7).frame(width: 310)
        .foregroundStyle(Neu.ink)
        .background(TapSkin.chromeFill)
    }

    private func modeRow(_ mode: SpaceAutomationMode, isOn: Binding<Bool>, shortcut: String,
                         target: SlotAddress?, onBack: @escaping () -> Void,
                         onReset: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: isOn) {
                HStack(spacing: 8) {
                    mode.icon(active: isOn.wrappedValue, side: 16)
                    AppLocalizedText(mode.title).font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 8)
                    Text(verbatim: shortcut).font(.system(size: 10, weight: .medium)).lineLimit(1)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .toggleStyle(.switch).controlSize(.small)
            .localizedAccessibilityLabel(mode.title)
            .localizedHelp(mode.hint)
            .accessibilityIdentifier("editor-auto-\(mode.rawValue)")
            .padding(.horizontal, 8).frame(minHeight: 35)

            if isOn.wrappedValue {
                HStack(spacing: 4) {
                    nextSlot(target)
                    Spacer(minLength: 4)
                    cursorButton("回退", icon: "arrow.uturn.backward", id: "editor-\(mode.rawValue)-back", action: onBack)
                    cursorButton("重置", icon: "backward.end", id: "editor-\(mode.rawValue)-reset", action: onReset)
                }
                .padding(.horizontal, 8).padding(.bottom, 4)
            }
        }
    }

    private func cursorButton(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(localized: title, systemImage: icon)
                .font(.system(size: 11, weight: .medium))
        }
        .controlSize(.small)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private func nextSlot(_ address: SlotAddress?) -> some View {
        HStack(spacing: 4) {
            if let address {
                AppLocalizedText("下一槽位 %ld", address.slot)
                if address.groupId != store.currentSpecialSlotId,
                   let group = store.specialSlots.first(where: { $0.id == address.groupId }) {
                    Text(verbatim: "· \(group.name)").truncationMode(.tail)
                }
            } else {
                AppLocalizedText("暂无可用槽位")
            }
        }
        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
    }
}
