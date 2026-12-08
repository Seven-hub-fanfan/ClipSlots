import SwiftUI
import AVFoundation
import ClipSlotsKit
#if canImport(Translation)
import Translation
#endif

/// Audio nodes share the same stored configuration and task receipts as the
/// full editor. Controls appear only for the capabilities of the selected model.
struct CanvasToolComposer: View {
    @ObservedObject var session: CanvasToolSession
    @ObservedObject var canvas: CanvasStore
    @ObservedObject private var models = ModelWorkspaceStore.shared
    let references: [CanvasNode]
    weak var window: NSWindow?
    let onUpload: () -> Void
    let onPickReference: () -> Void
    let onShowInputs: () -> Void
    let height: CGFloat
    var pickingReference = false
    @Binding var expanded: Bool
    @State private var showSettings = false
    @State private var showTranslation = false
    @State private var translationSource = ""
    @State private var presentedParameter: String?

    private let languages = [("zh-CN", "中文"), ("en-US", "英语（美）"), ("fr-FR", "法语"),
                             ("es-ES", "西班牙语"), ("sv-SE", "瑞典语")]
    private let expressions: [(String, String, Double, Double)] = [
        ("natural", "自然", 1, 0.5), ("deep", "深沉", 0.74, 0.45), ("bright", "明亮", 1.23, 0.54),
        ("soft", "柔和", 1.04, 0.43), ("warm", "温暖", 0.92, 0.47)
    ]
    private var config: CanvasToolConfiguration { session.configuration }
    private var audio: CanvasAudioConfiguration { config.audio }
    private var scene: CanvasAudioConfiguration.Scene { audio.scene }
    private var profile: ModelProfile? { session.node.flatMap { models.canvasProfile(for: $0) } }
    private var usesAPI: Bool { session.node?.modelProfileID != nil }
    private var localSpeech: Bool { scene == .speech && !usesAPI }
    private var locked: Bool { session.busy || canvas.connectionPolicy.readOnly }
    private var cloud: CanvasCloudConfiguration {
        if let value = config.cloudGeneration, scene == .sound ? value.mode == .sound : value.mode == .music { return value }
        var value = CanvasCloudConfiguration()
        if scene == .sound { value.mode = .sound; value.duration = 5 }
        return value
    }
    private var speechParameters: Bool { scene == .speech }
    private var referenceCapable: Bool { !(profile?.mapping?.referenceFields.isEmpty ?? true) }
    private var prompt: Binding<String> {
        Binding(get: { scene == .speech || scene == .voiceDesign ? audio.text : cloud.prompt }, set: { value in
            if scene == .speech || scene == .voiceDesign { editAudio { $0.text = value } }
            else { editCloud { $0.prompt = value } }
        })
    }
    private var placeholder: String {
        switch scene {
        case .speech: referenceCapable ? "描述你想要的音频效果，可用画布参考引用音频" : "输入要配音的文字…"
        case .music: "描述音乐的情绪、风格和乐器…"
        case .sound: "描述音效、环境和声音变化…"
        case .voiceDesign: "描述新音色的音质、语调和说话方式…"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            modeRail
            VStack(alignment: .leading, spacing: 7) {
                if speechParameters { speechCards }
                else if scene == .music || scene == .sound { mediaCards }
                HStack(spacing: 4) {
                    actionChip("plus", "上传", action: onUpload)
                        .disabled(!referenceCapable || locked)
                        .localizedHelp("可上传所选模型支持的参考文件")
                    actionChip("cursorarrow.rays", "画布参考", action: onPickReference)
                        .disabled(locked)
                        .accessibilityAddTraits(pickingReference ? .isSelected : [])
                        .accessibilityIdentifier("canvas-audio-pick-reference")
                    presetMenu
                    Spacer(minLength: 0)
                    Button { expanded.toggle() } label: {
                        Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 13)).frame(width: 28, height: 28)
                    }.buttonStyle(WorkspaceAssetChromeButtonStyle(radius: 8))
                        .localizedAccessibilityLabel(expanded ? "收起输入框" : "展开输入框")
                }
                if !references.isEmpty || !session.attachments.filter({ attach in
                    session.node?.inputAttachmentIds.contains(attach.id.uuidString) == true
                }).isEmpty { referenceStrip }
                CanvasToolPrompt(text: prompt, placeholder: placeholder,
                                 height: expanded ? max(73, height - 177) : 73, fontSize: 13, hidesScrollIndicator: true)
                    .accessibilityIdentifier("canvas-audio-prompt")
                Spacer(minLength: 0)
                footer
                if !session.message.isEmpty {
                    Text(verbatim: session.message).font(.system(size: 10)).lineLimit(1).foregroundStyle(CanvasSkin.secondaryInk)
                }
            }
            .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(panelFill, in: RoundedRectangle(cornerRadius: 20))
        }
        .foregroundStyle(CanvasSkin.ink)
        .font(.system(size: 13))
        .onAppear { if session.window == nil { session.window = window } }
        .task { await models.load() }
        .onChange(of: canvas.activeProjectId) { _ in session.cancel() }
        .onReceive(session.store.$canvasSlotRevision) { _ in
            if let node = session.node {
                session.attachments = session.store.canvasSlotAttachments(groupId: node.groupId, slot: node.slot)
            }
        }
    }

    private var panelFill: Color { CanvasSkin.tone(0xf2f2f2, 0x252525) }
    private var cardFill: Color { CanvasSkin.tone(0xe4e4e4, 0x393939) }
    private var activeFill: Color { CanvasSkin.tone(0xdddddd, 0x424242) }

    private var modeRail: some View {
        VStack(spacing: 2) {
            mode(.speech, "配音旁白", "person.wave.2")
            mode(.music, "音乐配乐", "music.note.list")
            mode(.sound, "音效", "waveform.badge.magnifyingglass")
            mode(.voiceDesign, "音色生成", "waveform.badge.plus")
        }.padding(8).frame(width: 118, height: 186)
            .background(panelFill, in: RoundedRectangle(cornerRadius: 24))
            .shadow(color: .black.opacity(0.11), radius: 7, y: 3)
    }

    private func mode(_ value: CanvasAudioConfiguration.Scene, _ title: String, _ icon: String) -> some View {
        Button {
            guard value != scene, !locked else { return }
            if let task = config.cloudGeneration?.task, [.submitting, .pending, .unknown].contains(task.state) {
                session.message = "请先处理当前音频任务"; return
            }
            editAudio { $0.scene = value }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 14)).frame(width: 18)
                AppLocalizedText(title).lineLimit(1)
                Spacer(minLength: 0)
            }.padding(.leading, 12).frame(height: 41).contentShape(Capsule())
                .background(scene == value ? activeFill : Color.clear, in: Capsule())
        }.buttonStyle(WorkspaceAssetChromeButtonStyle(radius: 999))
            .foregroundStyle(scene == value ? CanvasSkin.ink : CanvasSkin.secondaryInk)
            .accessibilityAddTraits(scene == value ? .isSelected : [])
            .accessibilityIdentifier("canvas-audio-mode-\(value.rawValue)").disabled(locked)
    }

    private var speechCards: some View {
        HStack(spacing: 4) {
            let voiceChoices: [Choice] = [Choice("自动") { editAudio { $0.voiceID = "" } }]
                + (localSpeech ? (presentedParameter == "voice" ? systemVoices : []).map { voice in
                    Choice(voice.name) { editAudio { $0.voiceID = voice.identifier } }
                } : [Choice("设置音色 ID") { showSettings = true }])
            parameterCard("waveform", "音色", voiceTitle, id: "voice", available: localSpeech || canMap("voice"),
                          choices: voiceChoices)
            parameterCard("sparkles", "表现力", expressions.first { $0.0 == audio.expression }?.1 ?? "自然", id: "expression",
                          available: localSpeech || canMap("expression"), choices: expressions.map { choice in
                Choice(choice.1) {
                    editAudio {
                        $0.expression = choice.0
                        if localSpeech { $0.pitch = choice.2; $0.rate = choice.3 }
                    }
                }
            })
            parameterCard("globe", "语言", languageTitle, id: "language", available: localSpeech || canMap("language"),
                          choices: languages.map { item in Choice(item.1) { setLanguage(item.0) } })
        }
    }

    @ViewBuilder private var languageMenu: some View {
        ForEach(languages, id: \.0) { item in
            Button(localized: item.1) { setLanguage(item.0) }
                .disabled(!localSpeech && !canMap("language"))
        }
    }

    private func setLanguage(_ language: String) {
        editAudio {
            $0.language = language
            if localSpeech { $0.voiceID = "" }
        }
    }

    private var languageTitle: String { languages.first { $0.0 == audio.language }?.1 ?? "中文" }
    private var voiceTitle: String {
        if audio.voiceID.isEmpty { return "自动" }
        return localSpeech ? AVSpeechSynthesisVoice(identifier: audio.voiceID)?.name ?? "自动" : audio.voiceID
    }
    private var systemVoices: [AVSpeechSynthesisVoice] {
        let language = (audio.language ?? "zh-CN").prefix(2)
        return AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var mediaCards: some View {
        HStack(spacing: 4) {
            parameterCard("timer", "时长", "\(Int(cloud.duration)) s", id: "duration",
                          available: usesAPI ? canMap("duration") : cloud.provider == .elevenLabs,
                          choices: (scene == .sound ? [3, 5, 10, 15, 22] : [15, 30, 60, 90, 120]).map { seconds in
                Choice("\(seconds) s") { editCloud { $0.duration = Double(seconds) } }
            })
            if scene == .music {
                parameterCard("music.note", "音乐", cloud.instrumental ? "纯音乐" : "自动", id: "instrumental",
                              available: usesAPI ? canMap("instrumental") : cloud.provider == .miniMax,
                              choices: [Choice("纯音乐") { editCloud { $0.instrumental = true } },
                                        Choice("自动") { editCloud { $0.instrumental = false } }])
            }
        }
    }

    private struct Choice {
        let title: String
        let apply: () -> Void
        init(_ title: String, apply: @escaping () -> Void) { self.title = title; self.apply = apply }
    }

    private func parameterCard(_ icon: String, _ title: String, _ value: String, id: String,
                               available: Bool, choices: [Choice]) -> some View {
        let presented = Binding(get: { presentedParameter == id },
                                set: { if $0 { presentedParameter = id } else if presentedParameter == id { presentedParameter = nil } })
        return Button { presented.wrappedValue.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 14))
                    .foregroundStyle(.white).frame(width: 32, height: 32)
                    .background {
                        Circle().fill(AngularGradient(colors: [.white, Color(white: 0.58), .white,
                                                               Color(white: 0.56), .white], center: .center))
                    }
                    .overlay(Circle().strokeBorder(.white.opacity(0.4)))
                VStack(alignment: .leading, spacing: 2) {
                    AppLocalizedText(title).font(.system(size: 10)).foregroundStyle(CanvasSkin.secondaryInk)
                    AppLocalizedText(value).font(.system(size: 13)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 10).frame(height: 47).frame(maxWidth: .infinity)
                .background(cardFill, in: RoundedRectangle(cornerRadius: 16))
                .contentShape(RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(WorkspaceAssetChromeButtonStyle(radius: 16, selected: presented.wrappedValue))
            .disabled(!available || locked).localizedAccessibilityLabel(title)
            .accessibilityValue(AppInterfaceStrings.text(value))
            .accessibilityIdentifier("canvas-audio-parameter-\(id)")
            .localizedHelp(available ? title : "此模型暂不支持该参数")
            .canvasParameterPopover(isPresented: presented, preferredEdge: .maxY) {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(choices.indices, id: \.self) { index in
                            Button {
                                presented.wrappedValue = false
                                choices[index].apply()
                            } label: {
                                AppLocalizedText(choices[index].title).lineLimit(1)
                                    .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                                    .padding(.horizontal, 8)
                            }.buttonStyle(WorkspaceAssetChromeButtonStyle(radius: 7))
                                .accessibilityIdentifier("canvas-audio-\(id)-choice-\(index)")
                        }
                    }.padding(6)
                }.frame(width: 196, height: CGFloat(min(8, choices.count) * 33 + 8))
                    .foregroundStyle(CanvasSkin.ink).background(panelFill)
            }
    }

    private var presetMenu: some View {
        Menu {
            ForEach(presets, id: \.0) { title, text in
                Button(localized: title) {
                    let previous = prompt.wrappedValue
                    prompt.wrappedValue = previous.isEmpty ? text : previous + "\n" + text
                }
            }
        } label: { chip("doc.text", "预设提示词") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(locked)
    }

    private var presets: [(String, String)] {
        switch scene {
        case .speech: [("自然旁白", "用自然、平稳的语气朗读，句间留出短暂停顿。"),
                       ("短片开场", "故事从这里开始。接下来，让我们一起走进这座城市。")]
        case .music: [("电影氛围", "温暖的原声钢琴与稀疏弦乐，缓慢渐强，结尾自然收束。"),
                      ("轻快节奏", "轻快的切分鼓点、干净的贝斯和跳跃的木琴。")]
        case .sound: [("城市雨声", "远处低沉的车声，雨滴落在窗上，声音由远及近。"),
                      ("木门开启", "厚重木门缓缓打开，门轴轻响，余音短促。")]
        case .voiceDesign: [("沉稳叙事", "干净、温暖的成年叙事嗓音，中低音域，咬字清楚，语速从容。"),
                            ("清亮播报", "清亮、有亲和力的成年播报嗓音，停顿自然，语调轻快。")]
        }
    }

    private var referenceStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(references) { node in
                    let text = session.effectivePrompt(from: node.id)
                    Menu {
                        if let text, !text.isEmpty {
                            Button(localized: "复制上游文本") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(text, forType: .string)
                            }
                        }
                        Button(localized: "断开连接", role: .destructive) {
                            if let edge = canvas.incomingEdges(of: session.nodeID).first(where: { $0.fromNodeId == node.id }) {
                                _ = canvas.disconnect(edgeId: edge.id)
                            }
                        }
                    } label: { chip(text == nil ? node.kind.symbolName : "text.alignleft", node.kind.displayName) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                if session.attachments.contains(where: { session.node?.inputAttachmentIds.contains($0.id.uuidString) == true }) {
                    actionChip("paperclip", "参考文件", action: onShowInputs)
                }
            }
        }.frame(height: 25)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            modelMenu
            if speechParameters {
                Menu {
                    languageMenu
                    if localSpeech || canMap("sampleRate") {
                        Divider()
                        ForEach([24_000, 48_000], id: \.self) { rate in
                            Button("\(rate / 1000) kHz") { editAudio { $0.sampleRate = rate } }
                        }
                    }
                } label: {
                    let rate = localSpeech ? audio.sampleRate ?? 24_000 : audio.sampleRate
                    let format: [String] = [AppInterfaceStrings.text(languageTitle)] +
                        (localSpeech || canMap("sampleRate") ? rate.map { ["\($0 / 1000)k"] } ?? [] : []) +
                        (localSpeech ? ["wav"] : [])
                    Text(verbatim: format.joined(separator: " · ")).font(.system(size: 13))
                }.menuStyle(.borderlessButton).fixedSize()
                    .accessibilityIdentifier("canvas-audio-output-format")
                    .disabled(locked || (!localSpeech && !canMap("language") && !canMap("sampleRate")))
            }
            Spacer(minLength: 0)
            if session.hasCloudResult && !usesAPI && (scene == .music || scene == .sound) {
                actionChip("arrow.down", "取回结果") { session.recoverCachedCloud() }.disabled(locked)
            }
            translationControl
            Button { showSettings.toggle() } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 14)).frame(width: 30, height: 30)
            }.buttonStyle(WorkspaceAssetChromeButtonStyle(radius: 8, selected: showSettings))
                .localizedAccessibilityLabel("高级设置").accessibilityIdentifier("tool-cloud-settings")
                .canvasParameterPopover(isPresented: $showSettings, preferredEdge: .minY) { settings }
            Button {
                if session.busy { session.cancel() } else { generate() }
            } label: {
                Image(systemName: session.busy ? "stop.fill" : "arrow.up").font(.system(size: 16, weight: .medium))
                    .frame(width: 32, height: 32)
                    .foregroundStyle(CanvasSkin.tone(0xffffff, 0x171717))
                    .background(CanvasSkin.tone(0x292929, 0xf1f1f1), in: RoundedRectangle(cornerRadius: 11))
            }.buttonStyle(.plain).disabled(!session.busy && !canGenerate)
                .opacity(!session.busy && !canGenerate ? 0.48 : 1)
                .localizedAccessibilityLabel(session.busy ? "取消生成" : "生成音频")
                .accessibilityIdentifier("tool-generate")
        }
    }

    @ViewBuilder private var translationControl: some View {
        #if canImport(Translation)
        if #available(macOS 14.4, *) {
            Button {
                translationSource = prompt.wrappedValue
                showTranslation = true
            } label: {
                Image(systemName: "translate").font(.system(size: 14)).frame(width: 30, height: 30)
            }.buttonStyle(WorkspaceAssetChromeButtonStyle(radius: 8))
                .localizedAccessibilityLabel("翻译提示词")
                .accessibilityIdentifier("canvas-audio-translate")
                .disabled(locked || prompt.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .translationPresentation(isPresented: $showTranslation, text: translationSource, arrowEdge: .bottom) { text in
                    if prompt.wrappedValue == translationSource && session.node != nil { prompt.wrappedValue = text }
                }
                .onChange(of: scene) { _ in showTranslation = false }
        }
        #endif
    }

    private var modelMenu: some View {
        let title = profile.map { ModelCatalogPresentation.text($0.name) }
            ?? (usesAPI ? "选择模型" : localSpeech ? "本机配音" : scene == .voiceDesign ? "选择模型" : cloud.provider.title)
        return Menu {
            if scene == .speech { Button(localized: "本机配音") { setModel(nil) } }
            if scene == .music || scene == .sound {
                ForEach(scene == .sound ? [.elevenLabs] : CanvasCloudConfiguration.Provider.available, id: \.self) { provider in
                    Button(provider.title) {
                        editCloud {
                            if $0.provider != provider { $0.model = ""; $0.task = nil }
                            $0.provider = provider
                        }
                        setModel(nil)
                    }
                }
            }
            if !eligibleModels.isEmpty { Divider() }
            ForEach(eligibleModels) { item in Button(ModelCatalogPresentation.text(item.name)) { setModel(item.id) } }
            Divider()
            Button(localized: "管理模型") { ModelConfigurationBridge.openCenter() }
        } label: { Label(title, systemImage: "waveform").font(.system(size: 13)).lineLimit(1) }
            .menuStyle(.borderlessButton).fixedSize().disabled(locked)
            .localizedAccessibilityLabel("音频模型").accessibilityIdentifier("canvas-audio-model")
    }

    private var eligibleModels: [ModelProfile] {
        guard let node = session.node else { return [] }
        return models.profiles.filter {
            models.supports($0, purpose: ModelWorkspaceStore.purpose(for: node))
                && (scene != .voiceDesign || voiceDesignProfile($0))
        }
    }
    private func voiceDesignProfile(_ profile: ModelProfile) -> Bool {
        profile.contract != .audioSpeech && profile.mapping?.parameterFields["scene"] != nil
    }
    private func canMap(_ parameter: String) -> Bool { profile?.mapping?.parameterFields[parameter] != nil }

    private var canGenerate: Bool {
        guard !locked, !pickingReference, session.node?.kind == .audio else { return false }
        if usesAPI {
            guard let profile, scene != .voiceDesign || voiceDesignProfile(profile) else { return false }
            return !session.effectivePrompt(prompt.wrappedValue).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if localSpeech { return !session.effectivePrompt(audio.text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard scene == .music || scene == .sound else { return false }
        return cloud.task != nil ? session.hasCloudResult : session.preparedCloud(cloud).validationError == nil
    }

    private func generate() {
        if usesAPI { session.generateConfiguredAudio(prompt: prompt.wrappedValue) }
        else if localSpeech { session.generateLocalSpeech() }
        else if scene == .music || scene == .sound {
            var next = config; next.cloudGeneration = cloud
            if session.save(next, detail: "保存云生成参数") { session.generateCloud(resume: cloud.task != nil) }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            AppLocalizedText("高级设置").font(.system(size: 13, weight: .semibold))
            if speechParameters && (localSpeech || canMap("speed")) {
                Slider(value: Binding(get: { audio.rate }, set: { value in editAudio { $0.rate = value } }), in: 0.1...0.6) {
                    AppLocalizedText("语速")
                }
            }
            if localSpeech {
                Slider(value: Binding(get: { audio.pitch }, set: { value in editAudio { $0.pitch = value } }), in: 0.5...2) {
                    AppLocalizedText("音高")
                }
                Slider(value: Binding(get: { audio.volume }, set: { value in editAudio { $0.volume = value } }), in: 0...1) {
                    AppLocalizedText("音量")
                }
            } else if speechParameters && canMap("voice") {
                TextField(localized: "音色 ID", text: Binding(get: { audio.voiceID }, set: { value in editAudio { $0.voiceID = value } }))
            }
            if !usesAPI && (scene == .music || scene == .sound) {
                Picker(selection: Binding(get: { cloud.model }, set: { model in editCloud { $0.model = model } })) {
                    AppLocalizedText("自动").tag("")
                    ForEach(cloud.supportedModels, id: \.self) { model in Text(verbatim: model).tag(model) }
                } label: { AppLocalizedText("模型") }
                if cloud.task != nil {
                    Button(localized: "新建任务") {
                        editCloud { $0.replacesReceiptID = session.cloudRecovery?.id ?? $0.task?.receiptID; $0.task = nil }
                    }.disabled(locked)
                }
            }
            if scene == .music && (canMap("lyrics") || (!usesAPI && cloud.provider == .miniMax && !cloud.instrumental)) {
                CanvasToolPrompt(text: Binding(get: { cloud.lyrics }, set: { lyrics in editCloud { $0.lyrics = lyrics } }),
                                 placeholder: "歌词（可选）", height: 50)
            }
            Button(localized: "管理模型") { showSettings = false; ModelConfigurationBridge.openCenter() }
                .accessibilityIdentifier("tool-service-key")
        }.padding(14).frame(width: 280).background(panelFill)
            .foregroundStyle(CanvasSkin.ink).textFieldStyle(.roundedBorder)
    }

    private func editAudio(_ apply: (inout CanvasAudioConfiguration) -> Void) {
        guard !locked else { return }
        var next = config; apply(&next.audio); _ = session.save(next, detail: "编辑音频参数")
    }
    private func editCloud(_ apply: (inout CanvasCloudConfiguration) -> Void) {
        guard !locked else { return }
        var value = cloud; apply(&value)
        var next = config; next.cloudGeneration = value; _ = session.save(next, detail: "编辑音频参数")
    }
    private func setModel(_ id: String?) {
        canvas.updateNode(id: session.nodeID) { if $0.modelProfileID != id { $0.modelProfileID = id; $0.modelEvaluationCellID = nil } }
        canvas.flushSave()
    }
    private func chip(_ icon: String, _ title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 12))
            AppLocalizedText(title).lineLimit(1)
        }.font(.system(size: 12)).padding(.horizontal, 7).frame(height: 24)
            .background(CanvasSkin.tone(0xe8e8e8, 0x303030), in: RoundedRectangle(cornerRadius: 8))
    }
    private func actionChip(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { chip(icon, title) }.buttonStyle(WorkspaceAssetChromeButtonStyle(radius: 8))
    }
}
