import SwiftUI
import ClipSlotsKit

struct CanvasBlankPrompt: Equatable {
    let id = UUID()
    let projectID: String
    let conversationID: UUID
    let text: String
}

struct CanvasBlankStart: View {
    let availableWidth: CGFloat
    let creating: CanvasNodeKind?
    let onConnectFolder: () -> Void
    let onCreate: (CanvasNodeKind) -> Void
    let onSend: (String) -> Void
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var language = AppInterfaceLanguage.chinese.rawValue
    @State private var prompt = ""
    @FocusState private var promptFocused: Bool

    private var trimmedPrompt: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var compact: Bool { availableWidth < 490 }
    private var spacing: CGFloat { 10 }
    private var cardWidth: CGFloat {
        let columns: CGFloat = compact ? 2 : 4
        return min(132, max(0, (availableWidth - 32 - (columns - 1) * spacing) / columns))
    }

    var body: some View {
        VStack(spacing: 25) {
            HStack(spacing: 8) {
                AppLocalizedText("双击画布")
                Image(systemName: "cursorarrow").accessibilityHidden(true)
                AppLocalizedText("创建节点")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(CanvasSkin.secondaryInk)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("canvas-start-hint")

            if compact {
                VStack(spacing: spacing) {
                    HStack(spacing: spacing) { folder; image }
                    HStack(spacing: spacing) { video; audio }
                }
            } else {
                HStack(spacing: spacing) { folder; image; video; audio }
            }

            composer.frame(width: min(274, max(0, availableWidth - 32)))
        }
    }

    private var folder: some View {
        tile("连接本地文件夹", symbol: "folder.badge.plus", id: "folder", action: onConnectFolder)
    }
    private var image: some View {
        tile("生成图片", symbol: "photo.badge.plus", id: "image", kind: .image) { onCreate(.image) }
    }
    private var video: some View {
        tile("生成视频", symbol: "play.rectangle", id: "video", kind: .video) { onCreate(.video) }
    }
    private var audio: some View {
        tile("生成音频", symbol: "waveform", id: "audio", kind: .audio) { onCreate(.audio) }
    }

    private func tile(_ title: String, symbol: String, id: String, kind: CanvasNodeKind? = nil,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 13) {
                ZStack {
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .medium))
                        .opacity(creating != nil && creating == kind ? 0 : 1)
                    if let kind, creating == kind {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(height: 19)
                .accessibilityHidden(true)
                AppLocalizedText(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.72)
            }
            .padding(.horizontal, 6)
            .frame(width: cardWidth, height: compact ? 70 : 86)
            .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(BlankStartTileStyle())
        .disabled(creating != nil)
        .localizedAccessibilityLabel(title)
        .accessibilityIdentifier("canvas-start-\(id)")
        .canvasControlRegion("canvas-start-\(id)")
    }

    private var composer: some View {
        HStack(spacing: 8) {
            OrbImage(active: false, animate: false)
                .frame(width: 18, height: 18)
                .clipShape(Circle())
                .allowsHitTesting(false).accessibilityHidden(true)
            TextField(AppInterfaceStrings.text("帮我做一个 10 秒创意视频",
                                              language: AppInterfaceLanguage.resolve(language)), text: $prompt)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(CanvasSkin.ink)
                .focused($promptFocused)
                .onSubmit(submit)
                .localizedAccessibilityLabel("给项目助手发消息")
                .accessibilityIdentifier("canvas-start-prompt")
            Button(action: submit) {
                Image(systemName: "arrow.up").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CanvasSkin.onAccent)
                    .frame(width: 28, height: 28)
                    .background(CanvasSkin.ink.opacity(trimmedPrompt.isEmpty ? 0.56 : 1), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(trimmedPrompt.isEmpty || creating != nil)
            .localizedAccessibilityLabel("发送")
            .accessibilityIdentifier("canvas-start-send")
        }
        .padding(.leading, 11).padding(.trailing, 5).frame(height: 39)
        .background(CanvasSkin.chromeFill, in: Capsule())
        .overlay { Capsule().strokeBorder(promptFocused ? CanvasSkin.secondaryInk : CanvasSkin.border, lineWidth: 1)
                .allowsHitTesting(false) }
        .canvasControlRegion("canvas-start-composer")
    }

    private func submit() {
        let text = trimmedPrompt
        guard !text.isEmpty, creating == nil else { return }
        promptFocused = false
        prompt = ""
        onSend(text)
    }
}

private struct BlankStartTileStyle: ButtonStyle {
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let highlighted = hovering && enabled
        return configuration.label
            .foregroundStyle(CanvasSkin.ink)
            .background(configuration.isPressed ? CanvasSkin.tone(0xe4e4e4, 0x393939)
                        : highlighted ? CanvasSkin.tone(0xf7f7f7, 0x303030)
                        : CanvasSkin.tone(0xfcfcfc, 0x222222), in: shape)
            .overlay { shape.strokeBorder(highlighted ? CanvasSkin.slotCardHoverBorder : CanvasSkin.border, lineWidth: 1)
                    .allowsHitTesting(false) }
            .onHover { hovering = $0 }
    }
}
