import SwiftUI
import AVKit
import ClipSlotsKit

struct CanvasToolEditor: View {
    @ObservedObject var session: CanvasToolSession
    @ObservedObject var canvas: CanvasStore
    @State private var draft = CanvasToolConfiguration()
    @State private var selectedClip: String?
    @State private var playing = false
    @State private var time: Double = 0
    @State private var duration: Double = 0
    @State private var observer: Any?
    @State private var previewTask: Task<Void, Never>?
    @State private var saveTask: Task<Void, Never>?
    @State private var lastSynced = CanvasToolConfiguration()
    @State private var movingClip: String?
    @State private var draftConflict = false
    private var kind: CanvasNodeKind { session.node?.kind ?? .audio }
    private var dirty: Bool { draft != session.configuration }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: kind.symbolName).font(.system(size: 15))
                    .frame(width: 32, height: 32).background(RoundedRectangle(cornerRadius: 10).fill(CanvasSkin.subtleFill))
                AppLocalizedText(kind.displayName).font(.system(size: 13, weight: .semibold))
                InterfaceHelpButton(title: "\(kind.displayName)使用说明", text: helpText,
                                    identifier: "tool-editor-help")
                Spacer()
                Button { canvas.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!canvas.canUndo || session.busy).localizedHelp("撤销").localizedAccessibilityLabel("撤销")
                Button { canvas.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!canvas.canRedo || session.busy).localizedHelp("重做").localizedAccessibilityLabel("重做")
                Button { session.chooseImport() } label: { Label(localized: "导入", systemImage: "plus") }
                exportMenu
                if session.busy { ProgressView().controlSize(.small); Button(localized: "取消") { session.cancel() } }
            }.padding(.horizontal, 16).padding(.vertical, 12).background(CanvasSkin.chromeFill)
            Divider()
            if session.node?.kind.isEditableTool != true {
                VStack(spacing: 12) {
                    Image(systemName: "rectangle.on.rectangle").font(.largeTitle)
                    AppLocalizedText("请回到此节点所在项目继续编辑")
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    VStack(spacing: 10) {
                        preview.frame(minHeight: 140).frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(CanvasSkin.cardEmptyFill).clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(CanvasSkin.border, lineWidth: 0.5))
                            .layoutPriority(1)
                        playback
                        if kind == .audio && session.node?.isUploadedAudio != true {
                            CanvasCloudControls(session: session, draft: $draft,
                                generateSpeech: {
                                    if session.save(draft, detail: "配音参数") { session.generateLocalSpeech() }
                                })
                        }
                        if kind == .timeline { timeline.frame(height: 145) }
                    }.padding(14).frame(minWidth: 430)
                    VStack(spacing: 0) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                switch kind {
                                case .audio: audioControls
                                case .timeline: clipControls
                                default: EmptyView()
                                }
                            }.padding(12)
                        }
                        Divider()
                        HStack {
                            AppLocalizedText(draftConflict ? "节点已更新，草稿已保留" : dirty ? "修改待保存" : "已同步到节点")
                                .font(.system(size: 10)).foregroundColor(CanvasSkin.secondaryInk)
                            if draftConflict {
                                Button(localized: "重新载入") { draft = session.configuration; lastSynced = draft; draftConflict = false }
                            }
                            Spacer(minLength: 4)
                            Button(localized: "应用修改") {
                                if session.save(draft, detail: "编辑\(kind.displayName)") { lastSynced = draft; draftConflict = false }
                            }
                            .buttonStyle(CanvasToolButtonStyle(prominent: true)).disabled(!dirty || session.busy)
                            .accessibilityIdentifier("tool-apply")
                        }.padding(12)
                    }.frame(minWidth: 250, idealWidth: 280, maxWidth: 320).background(CanvasSkin.void)
                }.disabled(session.busy)
            }
            if !session.message.isEmpty {
                Divider()
                HStack {
                    Text(session.message).font(.system(size: 11))
                        .foregroundColor(CanvasSkin.secondaryInk).lineLimit(2)
                    Spacer()
                }.padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
        .foregroundColor(CanvasSkin.ink).background(CanvasSkin.void)
        .font(.system(size: 11))
        .buttonStyle(CanvasToolButtonStyle()).textFieldStyle(CanvasToolFieldStyle())
        .toggleStyle(.switch).controlSize(.small)
        .onAppear {
            draft = session.configuration
            lastSynced = draft
            duration = session.mediaDuration
            observer = session.player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
                queue: .main) { value in
                    Task { @MainActor in
                    time = value.seconds.isFinite ? value.seconds : 0
                    let seconds = session.player.currentItem?.duration.seconds ?? 0
                    duration = seconds.isFinite && seconds > 0 ? seconds : session.mediaDuration
                    session.previewTime = time
                    if duration > 0 && time >= duration - 0.02 {
                        if draft.audio.loop && kind == .audio { session.player.seek(to: .zero); session.player.play() }
                        else { playing = false }
                    }
                    }
                }
            refresh()
        }
        .onChange(of: session.node?.tools) { _ in
            let incoming = session.configuration
            // Do not overwrite an in-flight field edit on attachment/receipt updates.
            if draft == lastSynced || draft == incoming { draft = incoming; draftConflict = false }
            else { draftConflict = true; saveTask?.cancel() }
            lastSynced = incoming
            refresh()
        }
        .onChange(of: draft) { value in
            saveTask?.cancel()
            guard value != session.configuration, !session.busy, !draftConflict else { return }
            saveTask = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard !Task.isCancelled, !draftConflict else { return }
                var value = value
                if kind == .timeline { value.timeline.reflowVideo() }
                if session.save(value, detail: "编辑\(kind.displayName)") { lastSynced = value; draft = value }
            }
        }
        .onChange(of: canvas.activeProjectId) { _ in session.cancel() }
        .onChange(of: session.attachments) { _ in refresh() }
        .onReceive(session.store.$canvasSlotRevision) { _ in
            if let node = session.node {
                let live = session.store.canvasSlotAttachments(groupId: node.groupId, slot: node.slot)
                if session.attachments != live { session.attachments = live }
            }
        }
        .onDisappear {
            saveTask?.cancel()
            if dirty && !session.busy && !draftConflict { _ = session.save(draft, detail: "编辑\(kind.displayName)") }
            previewTask?.cancel(); session.cancel()
            if let observer { session.player.removeTimeObserver(observer) }; observer = nil
        }
    }
    private func refresh() {
        previewTask?.cancel()
        previewTask = Task { @MainActor in
            do {
                try await session.refreshPreview()
                try Task.checkCancellation()
                duration = session.mediaDuration
            }
            catch is CancellationError {}
            catch { session.message = error.localizedDescription }
        }
    }
    private var helpText: String {
        switch kind {
        case .audio: return "导入音乐 / 音效；文字转语音使用 macOS 本机声音"
        case .timeline: return "选择片段后裁剪、分割或调整顺序；合并回画布可继续引用"
        default: return ""
        }
    }
    @ViewBuilder private var preview: some View {
        if kind == .audio {
            VStack(spacing: 20) {
                if session.waveform.isEmpty {
                    CanvasToolEmptyPreview(title: "创作你的声音", subtitle: "导入音频，或在下方描述音乐与音效", symbol: "waveform")
                } else {
                    AppLocalizedText(content: { language in session.attachments.first(where: { $0.id.uuidString == draft.resourceAttachmentID })?.name ?? AppInterfaceStrings.text("音频", language: language) })
                        .font(.system(size: 13, weight: .medium)).lineLimit(1)
                    CanvasWaveform(values: session.waveform, progress: duration > 0 ? time / duration : 0)
                        .frame(height: 80).padding(.horizontal, 24)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if kind == .timeline {
            if session.player.currentItem != nil { VideoPlayer(player: session.player) }
            else { emptyPreview("添加视频与音频片段", symbol: "film.stack") }
        }
    }
    private func emptyPreview(_ text: String, symbol: String) -> some View {
        VStack(spacing: 0) {
            CanvasToolEmptyPreview(title: text, subtitle: "片段会显示在下方时间线中", symbol: symbol)
            Button(localized: "导入素材") { session.chooseImport() }
                .padding(.bottom, 24)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    @ViewBuilder private var playback: some View {
        if kind == .audio || kind == .timeline {
            HStack(spacing: 12) {
                Button {
                    playing.toggle()
                    if playing {
                        if duration > 0 && time >= duration - 0.02 { seek(0) }
                        session.player.play()
                    } else { session.player.pause() }
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                }.disabled(session.player.currentItem == nil)
                if kind == .timeline {
                    Button { stepFrame(-1) } label: { Image(systemName: "backward.frame") }.localizedHelp("上一帧")
                    Button { stepFrame(1) } label: { Image(systemName: "forward.frame") }.localizedHelp("下一帧")
                }
                Slider(value: Binding(get: { time }, set: {
                    time = $0; session.previewTime = $0
                    session.player.seek(to: CMTime(seconds: $0, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                }), in: 0...max(0.001,duration))
                Text(String(format: "%.1f / %.1f s", time, duration)).font(.system(size: 11)).frame(width: 110)
                    .accessibilityLabel(String(format: "%.1f / %.1f s", time, duration))
                    .accessibilityIdentifier("tool-playback-position")
            }
        }
    }
    private var exportMenu: some View {
        Menu {
            if kind == .audio {
                if draft.audio.scene == .speech {
                    Button(localized: "导出本机配音 WAV") { applyAndExport("wav") }
                    Button(localized: "配音生成到节点") { applyAndExport("wav", attach: true) }
                }
                if let id = draft.resourceAttachmentID, let url = session.urls[id] {
                    let name = session.attachments.first { $0.id.uuidString == id }?.name ?? "音频.wav"
                    Button(localized: "导出原始音频") {
                        if session.save(draft, detail: "编辑音频") {
                            session.chooseExport((name as NSString).pathExtension, original: true)
                        }
                    }
                    Button(localized: "显示原始音频") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            } else if kind == .timeline {
                let type = draft.timeline.clips.contains { !$0.isAudio } ? "mp4" : "m4a"
                Button(localized: "合并导出 %@", localizedArguments: { language in [String(describing: (type.uppercased()))] }) { applyAndExport(type) }
                Button(localized: "合并回画布") { applyAndExport(type, attach: true) }
            }
        } label: { CanvasToolMenuLabel(title: "导出", symbol: "square.and.arrow.up") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(session.busy).accessibilityIdentifier("tool-export")
    }
    private func applyAndExport(_ type: String, attach: Bool = false) {
        if session.save(draft, detail: "编辑\(kind.displayName)") { session.chooseExport(type, attach: attach) }
    }
    private var audioControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            if draft.audio.scene == .speech && session.node?.isUploadedAudio != true && session.node?.modelProfileID == nil {
                CanvasToolSection(title: "本机配音", symbol: "text.bubble") {
                    CanvasToolChoice(title: "声音", selection: $draft.audio.voiceID,
                        choices: [("", "系统中文声音")] + AVSpeechSynthesisVoice.speechVoices()
                            .sorted { $0.language + $0.name < $1.language + $1.name }.map { ($0.identifier, "\($0.name) · \($0.language)") })
                    number("语速", value: $draft.audio.rate, range: 0.1...0.6)
                    number("音高", value: $draft.audio.pitch, range: 0.5...2)
                    number("音量", value: $draft.audio.volume, range: 0...1)
                }
            }
            CanvasToolSection(title: "音频素材", symbol: "waveform") {
                CanvasToolChoice(title: "音频素材", selection: $draft.resourceAttachmentID,
                    choices: [(String?.none, "未选择素材")] + session.attachments.map { (Optional($0.id.uuidString), $0.name) })
                Button(localized: session.node?.isUploadedAudio == true ? "替换音频" : "导入音频") { session.chooseImport() }
                Toggle(localized: "循环播放", isOn: $draft.audio.loop)
            }
        }
    }
    private var timeline: some View {
        GeometryReader { geometry in
            let total = max(1,draft.timeline.duration), scale = max(1,geometry.size.width - 60) / total
            VStack(alignment: .leading, spacing: 8) {
                HStack { AppLocalizedText("视频").frame(width: 45); track(audio: false, scale: scale) }
                HStack { AppLocalizedText("音频").frame(width: 45); track(audio: true, scale: scale) }
            }.font(.caption).padding(.top, 12)
        }.background(CanvasSkin.chromeFill).clipShape(RoundedRectangle(cornerRadius: 10))
    }
    private func track(audio: Bool, scale: Double) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(CanvasSkin.subtleFill).frame(height: 54)
            ForEach(draft.timeline.clips.filter { $0.isAudio == audio }) { clip in
                Button { selectedClip = clip.id } label: {
                    Text(clip.name).font(.system(size: 10)).lineLimit(2).padding(6)
                        .frame(width: max(24,clip.duration * scale), height: 52, alignment: .leading)
                        .background(CanvasSkin.nodeAccent(audio ? .audio : .video).opacity(selectedClip == clip.id ? 0.5 : 0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(selectedClip == clip.id ? CanvasSkin.ink : .clear))
                }.buttonStyle(.plain)
                    .onDrag { movingClip = clip.id; return NSItemProvider(object: clip.id as NSString) }
                    .onDrop(of: [.text], isTargeted: nil) { _ in
                        guard let movingClip, let from = draft.timeline.clips.firstIndex(where: { $0.id == movingClip }),
                              let to = draft.timeline.clips.firstIndex(where: { $0.id == clip.id }),
                              from != to, draft.timeline.clips[from].isAudio == clip.isAudio else { return false }
                        let moved = draft.timeline.clips.remove(at: from)
                        draft.timeline.clips.insert(moved, at: to); draft.timeline.reflowVideo()
                        self.movingClip = nil
                        return true
                    }.offset(x: clip.timelineStart * scale)
            }
            Rectangle().fill(CanvasSkin.ink).frame(width: 1,height: 56).offset(x: time * scale)
        }.frame(height: 56).clipped()
    }
    @ViewBuilder private var clipControls: some View {
        CanvasToolSection(title: "片段", symbol: "film.stack") {
        if draft.timeline.clips.isEmpty {
            AppLocalizedText("导入素材后，在时间线选择片段进行裁剪。")
                .foregroundColor(CanvasSkin.secondaryInk).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(draft.timeline.clips) { clip in
            Button { selectedClip = clip.id } label: {
                HStack { Image(systemName: clip.isAudio ? "waveform" : "film"); Text(clip.name).lineLimit(1); Spacer() }
                    .padding(8).background(selectedClip == clip.id ? CanvasSkin.subtleFill : .clear).cornerRadius(6)
            }.buttonStyle(.plain)
        }
        if let id = selectedClip, let index = draft.timeline.clips.firstIndex(where: { $0.id == id }) {
            number("源起点 / 秒", value: $draft.timeline.clips[index].sourceStart, range: 0...86400)
            number("源终点 / 秒", value: $draft.timeline.clips[index].sourceEnd, range: 0...86400)
            if draft.timeline.clips[index].isAudio {
                number("时间线起点", value: $draft.timeline.clips[index].timelineStart, range: 0...86400)
            }
            number("音量", value: $draft.timeline.clips[index].volume, range: 0...2)
            HStack {
                Button(localized: "前移") { moveClip(index, delta: -1) }.disabled(index == 0)
                Button(localized: "后移") { moveClip(index, delta: 1) }.disabled(index == draft.timeline.clips.count - 1)
            }
            Button(localized: "在播放头分割") {
                if !draft.timeline.splitAtFrame(id: id, at: time) {
                    session.message = "分割点需距片段两端至少 1 秒；素材需有原始帧率"
                }
            }
            Button(localized: "移除片段") { draft.timeline.clips.remove(at: index); draft.timeline.reflowVideo(); selectedClip = nil }
            if let url = session.urls[draft.timeline.clips[index].attachmentID] {
                Button(localized: "显示原始片段") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
        Button(localized: "添加视频 / 音频") { session.chooseImport() }
        }
        outputControls(width: $draft.timeline.width, height: $draft.timeline.height, fps: $draft.timeline.fps)
    }
    private func moveClip(_ index: Int, delta: Int) {
        let next = index + delta
        guard draft.timeline.clips.indices.contains(next) else { return }
        draft.timeline.clips.swapAt(index,next); draft.timeline.reflowVideo()
    }
    private func seek(_ seconds: Double) {
        time = min(max(0, seconds), duration); session.previewTime = time
        session.player.seek(to: CMTime(seconds: time, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    private func stepFrame(_ direction: Double) {
        playing = false; session.player.pause()
        let fps = draft.timeline.clips.first(where: { !$0.isAudio && time >= $0.timelineStart && time < $0.end })?.sourceFrameRate
        guard let fps, fps.isFinite, fps > 0 else { session.message = "素材缺少原始帧率"; return }
        seek(time + direction / fps)
    }
    private func number(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack { AppLocalizedText(title).font(.system(size: 11)); Spacer(); TextField(localized: title, value: value, format: .number.precision(.fractionLength(0...3))).frame(width: 78) }
    }
    private func outputControls(width: Binding<Int>, height: Binding<Int>, fps: Binding<Int>) -> some View {
        CanvasToolSection(title: "输出", symbol: "square.and.arrow.up") {
            HStack { TextField(localized: "宽", value: width, format: .number); Text("×"); TextField(localized: "高", value: height, format: .number) }
            CanvasToolChoice(title: "帧率", selection: fps, choices: [24,25,30,60].map { ($0, "\($0) fps") })
        }
    }
}
