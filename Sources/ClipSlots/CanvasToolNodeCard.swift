import SwiftUI
import AVFoundation
import ClipSlotsKit

/// Legacy tools retain their graph and attachment identities without a runtime.
struct CanvasLegacyToolNodeCard: View {
    let node: CanvasNode
    let attachments: [SlotContent.SlotAttachment]
    let renderScale: CGFloat
    let onHover: (Bool) -> Void

    private var assetURLs: [URL] {
        attachments.compactMap { attachment in
            [attachment.storagePath, attachment.path, attachment.originalPath]
                .compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) }
        }
    }
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: node.kind.symbolName).font(.system(size: 40, weight: .ultraLight))
            Text("旧版节点").font(.system(size: 12))
            Text("素材与项目数据已保留").font(.system(size: 11)).foregroundColor(CanvasSkin.secondaryInk)
            if !assetURLs.isEmpty {
                Button("查看原始素材") { NSWorkspace.shared.activateFileViewerSelecting(assetURLs) }
                    .buttonStyle(.plain).padding(8).background(CanvasSkin.subtleFill).cornerRadius(6)
                    .canvasControlRegion("legacy-tool-assets-\(node.id)")
            }
        }
        .foregroundColor(CanvasSkin.ink)
        .frame(width: node.width, height: node.height)
        .background(RoundedRectangle(cornerRadius: 16).fill(CanvasSkin.cardEmptyFill))
        .overlay(alignment: .topLeading) {
            Label(node.kind.displayName, systemImage: node.kind.symbolName).font(.system(size: 11))
                .foregroundColor(CanvasSkin.tagInk).offset(y: -24)
        }
        .onHover(perform: onHover)
        .accessibilityIdentifier("legacy-tool-card-\(node.id)")
        .scaleEffect(renderScale, anchor: .topLeading)
        .frame(width: node.width * renderScale, height: node.height * renderScale, alignment: .topLeading)
    }
}

/// Card previews are passive; only explicit playback/seek/open controls own a press.
struct CanvasToolNodeCard: View {
    let node: CanvasNode
    let attachments: [SlotContent.SlotAttachment]
    let selected: Bool
    let renderScale: CGFloat
    let onOpen: () -> Void
    let onPickVideos: () -> Void
    let onHover: (Bool) -> Void
    @StateObject private var audio = CanvasToolAudioPlayback()
    @State private var loadError = ""
    private var config: CanvasToolConfiguration { node.tools ?? .init() }
    private var resource: SlotContent.SlotAttachment? {
        attachments.first { $0.id.uuidString == config.resourceAttachmentID }
    }
    private var resourceKey: String {
        [node.id, config.resourceAttachmentID ?? "", resource?.storagePath ?? "", resource?.path ?? ""].joined(separator: "/")
    }
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16).fill(CanvasSkin.cardEmptyFill)
            if node.kind == .timeline {
                timeline
            } else if node.kind == .audio, !audio.waveform.isEmpty {
                VStack(spacing: 16) {
                    Text(resource?.name ?? "音频").font(.system(size: 12)).lineLimit(1)
                    GeometryReader { geometry in
                        CanvasWaveform(values: audio.waveform, progress: audio.progress)
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged {
                                audio.seek(fraction: $0.location.x / max(1, geometry.size.width))
                            })
                    }.frame(height: 72).canvasControlRegion("tool-audio-seek-\(node.id)")
                    HStack(spacing: 12) {
                        Button { audio.toggle() } label: {
                            Image(systemName: audio.playing ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 28))
                        }.buttonStyle(.plain).canvasControlRegion("tool-audio-play-\(node.id)")
                        Text(String(format: "%.1f / %.1f s", audio.time, audio.duration))
                            .font(.system(size: 11).monospacedDigit()).foregroundColor(CanvasSkin.secondaryInk)
                    }
                }.padding(28)
            } else {
                Image(systemName: node.kind == .audio ? audioSymbol : "cube")
                    .font(.system(size: 48, weight: .ultraLight)).foregroundColor(CanvasSkin.cardEmptyGlyph)
            }
            if !loadError.isEmpty {
                VStack { Spacer(); Text(loadError).font(.system(size: 11)).lineLimit(2).padding(12) }
            }
            if selected {
                VStack { HStack { Spacer(); Button(action: onOpen) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").padding(8)
                }.buttonStyle(.plain).background(CanvasSkin.chromeFill).cornerRadius(7)
                    .canvasControlRegion("tool-editor-\(node.id)")
                }; Spacer() }.padding(12)
            }
        }
        .foregroundColor(CanvasSkin.ink)
        .frame(width: node.width, height: node.height)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(alignment: .topLeading) {
            Label(node.kind.displayName, systemImage: node.kind.symbolName).font(.system(size: 11))
                .foregroundColor(CanvasSkin.tagInk).offset(y: -24)
        }
        .onHover(perform: onHover)
        .onTapGesture(count: 2, perform: onOpen)
        .scaleEffect(renderScale, anchor: .topLeading)
        .frame(width: node.width * renderScale, height: node.height * renderScale, alignment: .topLeading)
        .onDisappear { audio.stop() }
        .task(id: resourceKey) { await load() }
    }
    private var audioSymbol: String {
        switch config.audio.scene {
        case .speech: return "text.bubble"
        case .music: return "music.note"
        case .sound: return "waveform"
        case .voiceDesign: return "waveform.badge.plus"
        }
    }
    @ViewBuilder private var timeline: some View {
        let videoClips = config.timeline.clips.filter { !$0.isAudio }
        HStack(spacing: 8) {
            Button(action: onOpen) { Image(systemName: "play.fill").frame(width: 44, height: 36) }
                .buttonStyle(.plain).canvasControlRegion("tool-open-\(node.id)")
            if videoClips.isEmpty {
                addVideosButton(expanded: true)
            } else {
                GeometryReader { geometry in
                    let spacing: CGFloat = 4
                    let addWidth: CGFloat = 64
                    let trackWidth = max(0, geometry.size.width - addWidth - 8)
                    let thumbnailsWidth = videoClips.reduce(CGFloat(videoClips.count - 1) * spacing) {
                        $0 + thumbnailWidth(duration: $1.duration)
                    }
                    HStack(spacing: 8) {
                        if thumbnailsWidth > trackWidth {
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: spacing) {
                                    ForEach(videoClips, content: timelineThumbnail)
                                }
                            }
                            .frame(width: trackWidth, height: 64)
                            .accessibilityIdentifier("tool-timeline-scroll-\(node.id)")
                        } else {
                            HStack(spacing: spacing) {
                                ForEach(videoClips, content: timelineThumbnail)
                            }
                        }
                        addVideosButton(expanded: false)
                    }
                }.frame(height: 64)
            }
            Text(String(format: "%.1f s", config.timeline.duration))
                .font(.system(size: 11).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .frame(width: 44)
        }.padding(16)
    }

    private func addVideosButton(expanded: Bool) -> some View {
        Button(action: onPickVideos) {
            Image(systemName: "plus")
                .font(.system(size: expanded ? 24 : 17, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 64)
                .background(RoundedRectangle(cornerRadius: 10).fill(CanvasSkin.subtleFill))
                .contentShape(Rectangle())
        }
        .frame(maxWidth: expanded ? .infinity : 64)
        .buttonStyle(.plain)
        .localizedAccessibilityLabel("添加视频")
        .accessibilityIdentifier("tool-add-\(node.id)")
        .canvasControlRegion("tool-add-\(node.id)")
    }

    private func timelineThumbnail(_ clip: CanvasTimelineClip) -> some View {
        CanvasToolTimelineThumbnail(clip: clip, attachment: attachments.first { $0.id.uuidString == clip.attachmentID })
            .frame(width: thumbnailWidth(duration: clip.duration), height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private func thumbnailWidth(duration: Double) -> CGFloat {
        min(168, max(24, duration * 24))
    }
    @MainActor private func load() async {
        loadError = ""; audio.stop()
        guard node.kind == .audio, let resource,
              let path = [resource.storagePath, resource.path, resource.originalPath].compactMap({ $0 })
                .first(where: { FileManager.default.fileExists(atPath: $0) }) else { return }
        do {
            let lease = try CanvasMediaFileLease(source: URL(fileURLWithPath: path), name: resource.name)
            try await audio.load(lease)
        } catch is CancellationError {} catch { loadError = error.localizedDescription }
    }
}

@MainActor final class CanvasToolAudioPlayback: ObservableObject {
    @Published private(set) var waveform: [Float] = []
    @Published private(set) var playing = false
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    let player = AVPlayer()
    private var lease: CanvasMediaFileLease?
    private var observer: Any?
    private var ended: NSObjectProtocol?
    var progress: Double { duration > 0 ? time / duration : 0 }
    nonisolated static func readAudio(_ url: URL, bars: Int = 160) throws -> (waveform: [Float], duration: Double) {
        // Read container metadata with the same decoder as the waveform. A
        // cached response can have a filename derived from an inaccurate MIME.
        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        guard duration.isFinite, duration > 0, duration <= 86400 else {
            throw CanvasToolError.invalid("素材时长无效或超过 24 小时")
        }
        return (try CanvasToolMedia.waveform(url, bars: bars), duration)
    }
    func load(_ resource: CanvasMediaFileLease) async throws {
        stop()
        let result = try await CanvasToolMedia.worker { try Self.readAudio(resource.url, bars: 80) }
        try Task.checkCancellation()
        lease = resource; waveform = result.waveform; duration = result.duration
        let item = AVPlayerItem(url: resource.url); player.replaceCurrentItem(with: item)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600), queue: .main) { [weak self] value in
            Task { @MainActor in self?.time = value.seconds.isFinite ? value.seconds : 0 }
        }
        ended = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.playing = false }
        }
    }
    func toggle() {
        guard player.currentItem != nil else { return }
        if playing { player.pause(); playing = false }
        else {
            if time >= duration - 0.02 { seek(fraction: 0) }
            player.play(); playing = true
        }
    }
    func seek(fraction: Double) {
        guard fraction.isFinite, duration > 0 else { return }
        time = min(1, max(0, fraction)) * duration
        player.seek(to: CMTime(seconds: time, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func stop() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }; observer = nil
        if let ended { NotificationCenter.default.removeObserver(ended) }; ended = nil
        player.replaceCurrentItem(with: nil); lease = nil; waveform = []; playing = false; time = 0; duration = 0
    }
    deinit {
        if let observer { player.removeTimeObserver(observer) }
        if let ended { NotificationCenter.default.removeObserver(ended) }
    }
}

struct CanvasToolTimelineThumbnail: View {
    let clip: CanvasTimelineClip
    let attachment: SlotContent.SlotAttachment?
    @State private var image: NSImage?
    private var resourceKey: String {
        [clip.attachmentID, String(clip.sourceStart), attachment?.name ?? "",
         attachment?.storagePath ?? "", attachment?.path ?? "", attachment?.originalPath ?? ""].joined(separator: "/")
    }
    var body: some View {
        ZStack {
            CanvasSkin.subtleFill
            if let image { Image(nsImage: image).resizable().scaledToFill() }
            else { Image(systemName: "film").foregroundColor(CanvasSkin.secondaryInk) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(clip.name)
        .accessibilityValue(image == nil ? "加载缩略图" : "缩略图已加载")
        .accessibilityIdentifier("tool-timeline-thumbnail-\(clip.id)")
        .task(id: resourceKey) {
            image = nil
            #if DEBUG
            CanvasToolThumbnailDiagnostics.loaded.removeValue(forKey: clip.id)
            #endif
            guard let attachment,
                  let path = [attachment.storagePath, attachment.path, attachment.originalPath].compactMap({ $0 })
                    .first(where: { FileManager.default.fileExists(atPath: $0) }) else { return }
            do {
                let result = try await CanvasToolMedia.worker {
                    let lease = try CanvasMediaFileLease(source: URL(fileURLWithPath: path), name: attachment.name)
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: lease.url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 320, height: 180)
                    return try generator.copyCGImage(at: CMTime(seconds: clip.sourceStart, preferredTimescale: 60000), actualTime: nil)
                }
                try Task.checkCancellation()
                image = NSImage(cgImage: result, size: .zero)
                #if DEBUG
                CanvasToolThumbnailDiagnostics.loaded[clip.id] = CGSize(width: result.width, height: result.height)
                #endif
            } catch {}
        }
        .onDisappear {
            #if DEBUG
            CanvasToolThumbnailDiagnostics.loaded.removeValue(forKey: clip.id)
            #endif
        }
    }
}

#if DEBUG
@MainActor enum CanvasToolThumbnailDiagnostics {
    static var loaded: [String: CGSize] = [:]
}
#endif
