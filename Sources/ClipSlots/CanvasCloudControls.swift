import SwiftUI
import ClipSlotsKit

struct CanvasCloudControls: View {
    @ObservedObject var session: CanvasToolSession
    @ObservedObject private var models = ModelWorkspaceStore.shared
    @Binding var draft: CanvasToolConfiguration
    var generateSpeech: (() -> Void)? = nil
    @State private var showSettings = false
    private var localSpeech: Bool { draft.audio.scene == .speech }
    private var configuredAPI: Bool { session.node?.modelProfileID != nil }
    private var providers: [CanvasCloudConfiguration.Provider] {
        draft.audio.scene == .sound ? [.elevenLabs] : CanvasCloudConfiguration.Provider.available
    }
    private var defaults: CanvasCloudConfiguration {
        var value = CanvasCloudConfiguration()
        if draft.audio.scene == .sound { value.mode = .sound; value.duration = 5 }
        return value
    }
    private var cloud: Binding<CanvasCloudConfiguration> {
        Binding(get: { draft.cloudGeneration ?? defaults }, set: { value in
            guard !session.busy else { return }
            let previous = draft.cloudGeneration ?? defaults
            var value = value
            if value.provider != previous.provider {
                value.model = ""; value.task = nil
                value.mode = draft.audio.scene == .sound ? .sound : .music
            } else if value.mode != previous.mode {
                value.model = ""; value.task = nil
            }
            draft.cloudGeneration = value
        })
    }
    private var scene: Binding<CanvasAudioConfiguration.Scene> {
        Binding(get: { draft.audio.scene }, set: { scene in
            guard !session.busy else { return }
            var next = draft
            next.audio.scene = scene
            if scene != .speech {
                var value = next.cloudGeneration ?? defaults
                if scene == .sound || !value.provider.isAvailable { value.provider = .elevenLabs }
                let mode: CanvasCloudConfiguration.Mode = scene == .sound ? .sound : .music
                if value.mode != mode {
                    value.mode = mode; value.model = ""; value.task = nil
                    value.duration = scene == .sound ? 5 : 60
                }
                next.cloudGeneration = value
            }
            draft = next
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("模型目录", selection: Binding(get: { session.node?.modelProfileID ?? "" }, set: { id in
                session.canvas.updateNode(id: session.nodeID) { $0.modelProfileID = id.isEmpty ? nil : id }
            })) {
                Text("原服务 / 本机配音").tag("")
                Text("默认音频 API").tag("__default__")
                ForEach(models.profiles.filter { !$0.isCLI && $0.kind == .audio }) {
                    Text(ModelCatalogPresentation.text($0.name)).tag($0.id)
                }
            }
            CanvasToolPrompt(text: localSpeech ? $draft.audio.text : cloud.prompt,
                placeholder: localSpeech ? "输入需要配音的文字…" :
                    draft.audio.scene == .sound ? "描述音效、环境和声音变化…" : "描述音乐的情绪、风格和乐器…")
            toolbar
            taskStatus
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(CanvasSkin.chromeFill))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(CanvasSkin.border, lineWidth: 0.5))
        .buttonStyle(CanvasToolButtonStyle()).toggleStyle(.switch).controlSize(.small)
    }
    private var toolbar: some View {
        HStack(spacing: 6) {
            CanvasToolChoice(title: "音频场景", selection: scene,
                choices: CanvasAudioConfiguration.Scene.allCases.map { ($0, $0.title) })
            if configuredAPI {
                Text(ModelCatalogPresentation.text(session.node.flatMap { models.canvasProfile(for: $0)?.name } ?? "未设置 API"))
                    .font(.system(size: 11)).lineLimit(1)
                Button { showSettings.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                    .popover(isPresented: $showSettings, arrowEdge: .bottom) { apiSettings }
            } else if !localSpeech {
                CanvasToolChoice(title: "服务", selection: cloud.provider, choices: providers.map { ($0, $0.title) })
                Button { showSettings.toggle() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                        Text("\(Int(cloud.wrappedValue.duration)) s")
                    }
                }
                .help("模型与服务密钥")
                .popover(isPresented: $showSettings, arrowEdge: .bottom) { settings }
                .accessibilityIdentifier("tool-cloud-settings")
            } else {
                Text("本机配音").font(.system(size: 11)).foregroundColor(CanvasSkin.secondaryInk)
            }
            Spacer(minLength: 0)
            Button {
                if configuredAPI {
                    if session.save(draft, detail: "音频 API 参数") {
                        session.generateConfiguredAudio(prompt: localSpeech ? draft.audio.text : cloud.wrappedValue.prompt)
                    }
                } else if localSpeech { generateSpeech?() }
                else {
                    draft.cloudGeneration = cloud.wrappedValue
                    if session.save(draft, detail: "保存云生成参数") {
                        session.generateCloud(resume: cloud.wrappedValue.task != nil)
                    }
                }
            } label: {
                Image(systemName: "arrow.up").font(.system(size: 14, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .foregroundColor(CanvasSkin.onAccent).background(Circle().fill(CanvasSkin.accent))
            }
            .buttonStyle(.plain).disabled(generationDisabled)
            .help(localSpeech ? "生成配音到节点" : cloud.wrappedValue.task == nil ? "开始云生成" : "取回已缓存结果")
            .accessibilityLabel(localSpeech ? "生成配音" : cloud.wrappedValue.task == nil ? "开始云生成" : "取回已缓存结果")
            .accessibilityIdentifier("tool-generate")
        }
    }
    private var generationDisabled: Bool {
        if session.node?.kind != .audio || session.busy || session.canvas.connectionPolicy.readOnly { return true }
        if configuredAPI, let node = session.node {
            let profile = models.canvasProfile(for: node)
            if draft.audio.scene == .voiceDesign && (profile?.contract == .audioSpeech || profile?.mapping?.parameterFields["scene"] == nil) { return true }
            return profile == nil
                || session.effectivePrompt(localSpeech ? draft.audio.text : cloud.wrappedValue.prompt).isEmpty
        }
        if draft.audio.scene == .voiceDesign { return true }
        if localSpeech { return session.effectivePrompt(draft.audio.text).isEmpty }
        if !cloud.wrappedValue.isAvailable { return true }
        if cloud.wrappedValue.task != nil { return !session.hasCloudResult }
        return session.preparedCloud(cloud.wrappedValue).validationError != nil
    }
    @ViewBuilder private var taskStatus: some View {
        if configuredAPI {
            Text("使用模型中心的独立音频密钥").font(.system(size: 10)).foregroundColor(CanvasSkin.faintInk)
        } else if !localSpeech {
            if let task = cloud.wrappedValue.task {
                HStack {
                    Text("任务：\(task.id ?? "提交结果未知") · \(task.state.rawValue)").textSelection(.enabled).lineLimit(1)
                    Spacer(minLength: 0)
                    Button("新建任务") {
                        cloud.wrappedValue.replacesReceiptID = session.cloudRecovery?.id ?? task.receiptID
                        cloud.wrappedValue.task = nil
                    }
                }.font(.system(size: 10)).foregroundColor(CanvasSkin.secondaryInk)
                if task.state == .unknown {
                    Text("先在服务控制台确认提交结果，再新建任务，避免重复扣费。")
                        .font(.system(size: 10)).foregroundColor(CanvasSkin.secondaryInk)
                }
            } else if let recovery = session.cloudRecovery, [.submitting, .unknown, .pending].contains(recovery.task.state) {
                HStack {
                    Text("原任务：\(recovery.task.id ?? "提交结果待核对")").textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button("核对后新建") { cloud.wrappedValue.replacesReceiptID = recovery.id }
                }.font(.system(size: 10)).foregroundColor(CanvasSkin.secondaryInk)
            } else {
                Text("服务密钥由模型配置中心管理").font(.system(size: 10)).foregroundColor(CanvasSkin.faintInk)
            }
            if session.hasCloudResult {
                Button("取回已生成结果") { session.recoverCachedCloud() }
                    .disabled(session.busy).accessibilityIdentifier("tool-cloud-recover-result")
            }
        }
    }
    private var apiSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("音频 API 参数").font(.system(size: 14, weight: .semibold))
            TextField("上游声音 ID", text: $draft.audio.voiceID)
            TextField("语速", value: $draft.audio.rate, format: .number)
            TextField("时长 / 秒", value: cloud.duration, format: .number)
            Toggle("纯音乐", isOn: cloud.instrumental)
            CanvasToolPrompt(text: cloud.lyrics, placeholder: "歌词（可选）")
            Text("参数按配置中心显式映射发送；本机声音 ID 与云端声音 ID 需分别配置。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }.padding(16).frame(width: 310).textFieldStyle(.roundedBorder)
    }
    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("生成参数").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button { showSettings = false } label: { Image(systemName: "xmark") }.help("关闭参数")
                }
                CanvasToolChoice(title: "模型", selection: cloud.model,
                    choices: [("", "默认 · \(cloud.wrappedValue.supportedModels.first ?? "")")]
                        + cloud.wrappedValue.supportedModels.map { ($0, $0) })
                HStack {
                    Text("时长 / 秒"); Spacer()
                    TextField("时长", value: cloud.duration, format: .number).frame(width: 90)
                }
                Toggle("纯音乐", isOn: cloud.instrumental).disabled(cloud.wrappedValue.mode == .sound)
                if cloud.wrappedValue.provider == .miniMax {
                    if !cloud.wrappedValue.instrumental { CanvasToolPrompt(text: cloud.lyrics, placeholder: "输入歌词…") }
                    Text("MiniMax 音乐自 2026-08-20 起仅对已有付费账号开放。")
                        .font(.system(size: 10)).foregroundColor(CanvasSkin.secondaryInk)
                }
                Divider()
                Button("管理 API 与密钥") {
                    showSettings = false
                    ModelConfigurationBridge.openCenter()
                }.accessibilityIdentifier("tool-service-key")
                Text("在模型配置中心为 \(cloud.wrappedValue.provider.title) 配置独立密钥。")
                    .font(.system(size: 10)).foregroundColor(CanvasSkin.secondaryInk)
            }.padding(16)
        }
        .frame(width: 310).frame(maxHeight: 410)
        .background(CanvasSkin.chromeFill).foregroundColor(CanvasSkin.ink)
        .font(.system(size: 11)).textFieldStyle(CanvasToolFieldStyle())
        .buttonStyle(CanvasToolButtonStyle()).toggleStyle(.switch).controlSize(.small)
    }
}
