import SwiftUI
import ClipSlotsKit

struct CanvasModelAPIControls: View {
    let node: CanvasNode
    @ObservedObject var canvas: CanvasStore
    @ObservedObject var models = ModelWorkspaceStore.shared
    @State private var aspectDraft = ""
    @FocusState private var editingAspect: Bool

    static func summary(node: CanvasNode, profile: ModelProfile?) -> (ratio: String, label: String) {
        guard let profile else { return ("", "参数") }
        let fields = profile.mapping?.parameterFields ?? [:]
        let ratio = fields["aspectRatio"] == nil ? "" : ModelCanvasInput.parameters(node)["aspectRatio"]?.stringValue ?? ""
        let size = (fields["resolution"] == nil ? nil : node.resolution)
            ?? profile.parameters["size"]?.stringValue ?? ""
        let values = [ratio, size].filter { !$0.isEmpty }
        return (ratio, values.isEmpty ? "服务默认" : values.joined(separator: " · "))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                AppLocalizedText("画面参数").foregroundStyle(CanvasSkin.chromeInkDim)
                if let profile = models.canvasProfile(for: node) {
                    InterfaceHelpButton(title: "模型参数映射",
                        text: "\(profile.contract.title)。只有配置中心声明的参数映射会发送给服务。首帧、尾帧及图像 / 视频 / 音频参考按显式映射提交。",
                        identifier: "canvas-api-mapping-help")
                }
                Spacer()
            }
            if let profile = models.canvasProfile(for: node) {
                let parameters = profile.mapping?.parameterFields ?? [:]
                let visibleKeys = node.kind == .video ? ["aspectRatio", "resolution", "duration", "generateAudio"]
                    : ["aspectRatio", "resolution"]
                if !visibleKeys.contains(where: { parameters[$0] != nil }) {
                    AppLocalizedText("此 API 的尺寸与画质由服务配置决定。").foregroundStyle(CanvasSkin.chromeInkDim)
                }
                if parameters["aspectRatio"] != nil {
                    parameter("比例") {
                        TextField(localized: "例如 16:9", text: $aspectDraft)
                            .focused($editingAspect)
                            .onSubmit { applyAspect(force: true) }
                            .onChange(of: editingAspect) { focused in if !focused { applyAspect() } }
                            .onAppear { aspectDraft = summaryRatio }
                            .onChange(of: summaryRatio) { ratio in if !editingAspect { aspectDraft = ratio } }
                            .onDisappear { if editingAspect { applyAspect() } }
                            .accessibilityIdentifier("canvas-api-aspect")
                    }
                }
                if parameters["resolution"] != nil {
                    parameter("分辨率") {
                        TextField(localized: "服务默认", text: Binding(get: { node.resolution }, set: { value in edit { $0.resolution = value } }))
                    }
                }
                if node.kind == .video {
                    if parameters["duration"] != nil {
                        parameter("时长") {
                            TextField(localized: "秒（留空默认）", text: Binding(get: { node.duration.map(String.init) ?? "" }, set: { value in edit { $0.duration = Int(value) } }))
                        }
                    }
                    if parameters["generateAudio"] != nil {
                        Picker(localized: "生成音频", selection: Binding(get: { node.generateAudio.map { $0 ? "true" : "false" } ?? "" }, set: { value in edit { $0.generateAudio = value.isEmpty ? nil : value == "true" } })) {
                            AppLocalizedText("服务默认").tag(""); AppLocalizedText("开启").tag("true"); AppLocalizedText("关闭").tag("false")
                        }
                    }
                }
                if let item = models.catalog?.entries.first(where: { $0.id == profile.catalogID }) {
                    DisclosureGroup(localizedContent: { language in AppInterfaceStrings.text("目录参数与范围", language: language) }) {
                        AppLocalizedText("只有配置中心声明的参数映射会发送给服务；参考素材按显式映射提交。")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        ScrollView { Text((try? item.presentationConfig.encodedText()) ?? "").font(.system(size: 10)).textSelection(.enabled) }.frame(maxHeight: 240)
                    }
                }
            } else { AppLocalizedText("请先选择 API 模型，或在配置中心设置默认模型。").foregroundStyle(CanvasSkin.chromeInkDim) }
        }
        .canvasGenerationParameterCard()
        .textFieldStyle(.roundedBorder)
    }

    private func parameter<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            AppLocalizedText(name).foregroundStyle(CanvasSkin.chromeInkDim)
            content()
        }
    }
    private func edit(_ change: (inout CanvasNode) -> Void) { canvas.updateNode(id: node.id, change) }

    private var summaryRatio: String {
        ModelCanvasInput.parameters(node)["aspectRatio"]?.stringValue ?? ""
    }

    private func applyAspect(force: Bool = false) {
        guard force || aspectDraft != summaryRatio else { return }
        guard let ratio = CanvasNodeSizing.explicitRatio(aspectDraft),
              let live = canvas.node(id: node.id), live.createdAt == node.createdAt,
              live.modelProfileID == node.modelProfileID, live.generationSourceLane == .customAPI,
              models.canvasProfile(for: live)?.mapping?.parameterFields["aspectRatio"] != nil else {
            aspectDraft = summaryRatio
            return
        }
        aspectDraft = ratio
        canvas.updateNodeGeneration(id: node.id, ratio: ratio)
    }
}
