import SwiftUI
import ClipSlotsKit
import UniformTypeIdentifiers

struct CanvasGenerationSourceControls: View {
    let node: CanvasNode
    @ObservedObject var canvas: CanvasStore
    @ObservedObject var crateCatalog = CrateModelCatalogStore.shared
    var compact = false
    @ObservedObject private var catalog = ByteArtistCatalogStore.shared
    @ObservedObject private var models = ModelWorkspaceStore.shared
    @State private var showingWorkflow = false
    @State private var showingModels = false
    @State private var showingParameters = false
    @State private var hoveringParameters = false
    @State private var showingCloud = false
    @State private var showingEnvironment = false
    @State private var workflowID = ""
    @State private var allOutputs = true
    @State private var modelError: String?
    @State private var refreshingModel = false
    private var lane: CanvasGenerationSourceLane { node.generationSourceLane }
    private var usesModel: Bool { node.byteArtist.mode == .model }
    private var model: ByteArtistModelSelection? { ByteArtistModelSelection(id: node.byteArtist.workflowID) }
    private var artifactKind: GenerationArtifactKind { node.kind == .video ? .video : .image }
    private var capability: GenerationCapability? {
        if usesModel { return catalog.modelCapabilities[node.byteArtist.workflowID] }
        return catalog.capability(id: node.byteArtist.workflowID, edition: node.byteArtist.edition)
    }
    private var inputPlan: CanvasWorkflowResolver.Plan? {
        canvas.byteArtistInputPlan?(node)
    }
    private var active: Bool {
        if case .running = node.state { return true }
        if case .queued = node.state { return true }
        return false
    }
    var body: some View {
        HStack(spacing: compact ? 5 : 8) {
            providerChip
            if !compact || lane != .crate {
                modelChip
                parameterChip
            }
        }
        .popover(isPresented: $showingWorkflow, arrowEdge: .bottom) { workflowPanel }
        .popover(isPresented: $showingCloud, arrowEdge: .bottom) {
            CanvasByteArtistCloudLibrary {
                showingCloud = false
                showingEnvironment = true
            }
        }
        .sheet(isPresented: $showingEnvironment) { EnvironmentSetupView() }
        .task(id: "\(lane):\(node.byteArtist.workflowID)") {
            switch lane {
            case .crate: break
            case .customAPI: await models.load()
            case .baWorkflow: catalog.loadIfNeeded()
            case .baModel:
                await catalog.restoreModel(id: node.byteArtist.workflowID)
                _ = try? await catalog.modelList(kind: artifactKind)
            }
        }
    }

    private var providerChip: some View {
        Menu {
            sourceItem("Crate · 模型生成", .crate)
            sourceItem("BA · 工作流生成", .baWorkflow)
            sourceItem("BA · 模型直连", .baModel)
            sourceItem("自定义 API", .customAPI)
            Divider()
            Button(localized: "BA · 打开云端画布") { showingCloud = true }
            if node.generationTask?.context.provider == .byteartist {
                Button(localized: "查看 BA 任务与产物") { showingWorkflow = true }
            }
        } label: {
            Text(lane == .crate ? "Crate" : lane == .customAPI ? "API" : "BA")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(CanvasSkin.chromeInk)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .frame(width: 35, alignment: .leading)
        .accessibilityIdentifier("canvas-generation-source")
        .localizedHelp("生成来源；切换仅影响下次生成，已提交任务保留原来源")
        .canvasControlRegion("composer-provider")
    }

    private func sourceItem(_ title: String, _ source: CanvasGenerationSourceLane) -> some View {
        Button {
            showingModels = false
            showingParameters = false
            showingWorkflow = false
            canvas.selectGenerationSource(id: node.id, source: source)
        } label: {
            if lane == source { Label(localized: title, systemImage: "checkmark") }
            else { AppLocalizedText(title) }
        }
    }

    private func openCurrentLibrary() {
        showingParameters = false
        showingModels = true
    }

    private var modelTitle: String {
        switch lane {
        case .crate: return crateCatalog.model(id: node.model)?.displayName ?? node.model
        case .customAPI:
            return models.canvasProfile(for: node).map { ModelCatalogPresentation.text($0.name) } ?? "选择 API 模型"
        case .baModel:
            return capability?.title ?? catalog.cachedModelList(kind: artifactKind)
                .first { $0.id == node.byteArtist.workflowID }?.title ?? "选择模型"
        case .baWorkflow:
            return capability?.title ?? catalog.entries.first { $0.id == node.byteArtist.workflowID }?.title
                ?? (node.byteArtist.workflowID.isEmpty ? "选择工作流" : node.byteArtist.workflowID)
        }
    }
    private var modelChip: some View {
        Button {
            showingParameters = false
            showingModels.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: node.kind == .video ? "film" : "waveform").font(.system(size: 12))
                AppLocalizedText(modelTitle).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundColor(CanvasSkin.chromeInk)
            .frame(width: compact ? 84 : 104, height: 28, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .localizedHelp("模型")
        .accessibilityIdentifier(lane == .baModel || lane == .baWorkflow ? "canvas-ba-workflow" : "canvas-model-picker")
        .canvasControlRegion("composer-model")
        .popover(isPresented: $showingModels, arrowEdge: .bottom) { modelPanel }
    }

    @ViewBuilder private var modelPanel: some View {
        switch lane {
        case .crate:
            CreativeModelPicker(options: CanvasGenerationParamEdits.models(for: node.kind, catalog: crateCatalog)
                .map(CreativeModelOption.init), selected: node.model, loading: crateCatalog.isLoading) { id in
                    CanvasGenerationParamEdits.applyModel(id, node: node, canvas: canvas, catalog: crateCatalog)
                    showingModels = false
                }
        case .baWorkflow: library
        case .baModel:
            CanvasByteArtistModelLibrary(kind: artifactKind, selected: node.byteArtist.workflowID) {
                select($0)
                showingModels = false
            }
        case .customAPI:
            let purpose = ModelWorkspaceStore.purpose(for: node)
            let profiles = models.profiles.filter { models.supports($0, purpose: purpose) }
            let defaultTitle = models.defaultProfile(purpose).map { ModelCatalogPresentation.text($0.name) }
            CreativeModelPicker(options: [
                CreativeModelOption(id: "__default__", title: "用途默认模型", subtitle: defaultTitle ?? "",
                    details: defaultTitle.map { [$0] } ?? ["在模型配置中心选择此用途的默认模型。"])
            ] + profiles.map {
                CreativeModelOption(id: $0.id, title: ModelCatalogPresentation.text($0.name),
                    subtitle: $0.contract.title, details: [$0.model])
            }, selected: node.modelProfileID ?? "__default__", loading: !models.loaded) { id in
                if canvas.node(id: node.id)?.generationSourceLane == .customAPI {
                    canvas.updateNode(id: node.id) { $0.modelProfileID = id; $0.lastModelProfileID = id }
                }
                showingModels = false
            }.task { await models.load() }
        }
    }

    private var crateModel: CrateModelCatalog.ModelInfo? { crateCatalog.model(id: node.model) }
    private var splitCrateImage: Bool { node.kind == .image && CanvasImageConfiguration.supportsSplit(crateModel) }
    private var imageSelection: CanvasImageConfiguration.Selection {
        CanvasImageConfiguration.selection(ratio: node.ratio, resolution: node.resolution)
    }
    private var parameterSummary: (ratio: String, label: String) {
        switch lane {
        case .crate:
            if splitCrateImage { return (imageSelection.ratio, "\(imageSelection.ratio) · \(imageSelection.quality)") }
            return (node.ratio, node.ratio.isEmpty ? "比例" : node.ratio)
        case .baModel:
            if let capability {
                return CanvasByteArtistParameterPanel.summary(spec: .init(capability), fields: node.byteArtist.draft.fields)
            }
            return ("", "参数")
        case .baWorkflow:
            return ("", "参数")
        case .customAPI:
            return CanvasModelAPIControls.summary(node: node, profile: models.canvasProfile(for: node))
        }
    }
    private var parameterChip: some View {
        let summary = parameterSummary
        return Button {
            showingModels = false
            showingParameters.toggle()
        } label: {
            HStack(spacing: 4) {
                CanvasAspectGlyph(ratio: summary.ratio)
                AppLocalizedText(summary.label).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .foregroundColor(CanvasSkin.chromeInk)
            .padding(.horizontal, 4).frame(height: 28)
            .background(hoveringParameters || showingParameters ? CanvasSkin.subtleFill : .clear,
                        in: RoundedRectangle(cornerRadius: 10))
            .frame(width: compact ? 66 : 104, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveringParameters = $0 }
        .localizedHelp(content: { _ in "画面参数 · \(summary.label)" })
        .localizedAccessibilityLabel("画面比例选择器")
        .accessibilityIdentifier(lane == .baWorkflow ? "canvas-ba-configuration" : "canvas-generation-parameters")
        .canvasControlRegion("composer-aspect")
        .canvasParameterPopover(isPresented: $showingParameters) { parameterPanel }
    }
    @ViewBuilder private var parameterPanel: some View {
        switch lane {
        case .crate:
            if splitCrateImage {
                CanvasImageSizePicker(selection: imageSelection, model: crateModel) { ratio, quality in
                    CanvasGenerationParamEdits.applyImageSize(ratio: ratio, quality: quality, node: node, canvas: canvas)
                }
            } else {
                CanvasAspectPicker(options: crateModel?.ratioOptions ?? [], selected: node.ratio) { value in
                    canvas.updateNodeGeneration(id: node.id, ratio: value)
                }
            }
        case .baModel:
            if let capability, ByteArtistQuickParameters(capability).hasControls {
                CanvasByteArtistParameterPanel(spec: .init(capability), fields: node.byteArtist.draft.fields,
                    edit: { ratio, changes in edit(presentationRatio: ratio) { changes(&$0.fields) } },
                    advanced: { showingParameters = false; showingWorkflow = true })
                    .id(capability.id)
            } else { workflowPanel }
        case .baWorkflow:
            workflowPanel
        case .customAPI:
            CanvasModelAPIControls(node: node, canvas: canvas)
        }
    }

    private var library: some View {
        let kind = artifactKind
        let entries = catalog.entries
        let disabled = Set(catalog.capabilities.filter { $0.kind != kind }.map(\.id))
        return CreativeModelPicker(options: entries.map { item in
            let capability = catalog.capability(id: item.id)
            let reference = capability?.metadata["reference"]?.stringValue ?? ""
            let slots = ByteArtistContract.slots(reference)
            let status = capability == nil ? "选择后加载输入要求" : capability?.kind == kind ? "已就绪" : "与当前节点类型不匹配"
            let detail = [status, item.description.isEmpty ? "暂无用途描述；选中后读取官方能力说明。" : item.description]
                + slots.map { "\($0.key)：\($0.description.isEmpty ? $0.format : $0.description)" }
                + slots.filter { !$0.limits.isEmpty }.map { "\($0.key)限制：\($0.limits)" }
            return CreativeModelOption(id: item.id, title: item.title,
                subtitle: (catalog.favorites.contains(item.id) ? "收藏 · " : "") + status, details: detail)
        }, selected: node.byteArtist.workflowID, loading: catalog.isLoading,
        emptyMessage: "没有匹配的 BA 能力",
        issue: catalog.error ?? (entries.isEmpty ? catalog.issues.first : nil),
        disabledIDs: disabled, preparingID: catalog.preparingID,
        onMore: catalog.hasMore ? { catalog.loadMore() } : nil, onCancel: { catalog.cancel() }) { id in
            catalog.select(id: id, kind: kind) { item in
                select(item)
                showingModels = false
            }
        }
        .task { catalog.loadIfNeeded() }
        .onDisappear { if catalog.preparingID != nil { catalog.cancel() } }
    }
    private var workflowPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                AppLocalizedText(usesModel ? "BA 模型" : "BA 工作流").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button(localized: "环境检测") { showingEnvironment = true }
                if !usesModel { Button(localized: "刷新") { catalog.reload() }.disabled(catalog.busy) }
            }
            AppLocalizedText("选择能力，配置输入。提示词与素材可以绑定当前节点和上游连线。")
                .font(.system(size: 11)).foregroundColor(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if catalog.busy { ProgressView().controlSize(.small) }
                    if let error = usesModel ? modelError : catalog.error {
                        Text(error).font(.system(size: 11)).foregroundColor(.orange).textSelection(.enabled)
                    }
                    HStack {
                        AppLocalizedText(content: { language in capability?.title ?? AppInterfaceStrings.text("尚未选择能力", language: language) }).font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Button(localized: "更换能力") { showingWorkflow = false; openCurrentLibrary() }
                        if !node.byteArtist.workflowID.isEmpty {
                            Button(localized: "清空") {
                                var config = node.byteArtist; config.clearSelection()
                                canvas.updateNodeProvider(id: node.id, configuration: config)
                            }.accessibilityIdentifier("canvas-ba-clear")
                        }
                    }.accessibilityIdentifier("canvas-ba-workflow-picker")
                    if !usesModel { HStack {
                        TextField(localized: "输入工作流 ID", text: $workflowID).textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("canvas-ba-workflow-id")
                        Button(localized: "添加") { add(workflowID) }.disabled(catalog.busy || workflowID.isEmpty)
                            .accessibilityIdentifier("canvas-ba-workflow-add")
                        if !catalog.available.isEmpty {
                            Menu(localizedContent: { language in AppInterfaceStrings.text("本机能力", language: language) }) {
                                ForEach(catalog.available, id: \.id) { item in
                                    Button(item.title) { add(item.id) }
                                }
                            }
                        }
                    } }
                    if let capability {
                        Divider()
                        HStack {
                            AppLocalizedText("输入参数").font(.system(size: 12, weight: .semibold))
                            Spacer()
                            if node.byteArtist.edition == .legacy, catalog.catalogEdition == .native {
                                Button(localized: "迁移到新版") { add(capability.id, edition: .native) }
                                    .disabled(catalog.busy || active)
                            }
                            Button(localized: "更新能力说明") {
                                if usesModel { refreshModel(capability.id) }
                                else { add(capability.id, edition: node.byteArtist.edition) }
                            }.disabled(active || catalog.busy || refreshingModel)
                        }
                        HStack {
                            Button(localizedContent: { language in catalog.favorites.contains(capability.id) ? AppInterfaceStrings.text("取消收藏", language: language) : AppInterfaceStrings.text("收藏能力", language: language) }) {
                                catalog.toggleFavorite(capability.id)
                            }
                            Spacer()
                            if !usesModel {
                                Button(localized: "从已加载列表移除") { catalog.remove(capability.id, edition: node.byteArtist.edition) }
                            }
                        }.font(.system(size: 11))
                        let plan = inputPlan
                        if let plan, let issue = ByteArtistCanvasConfiguration.referenceIssue(capability: capability,
                            hasImages: !plan.providerImages.isEmpty) {
                            AppLocalizedText(issue).font(.system(size: 11)).foregroundColor(.orange)
                        }
                        ForEach((capability.inputSchema["properties"]?.objectValue ?? [:]).keys.sorted(), id: \.self) { key in
                            field(key, rule: capability.inputSchema["properties"]?[key] ?? .null, capability: capability, plan: plan)
                        }
                        if !usesModel, capability.kind != artifactKind {
                            AppLocalizedText("该工作流输出类型与节点不匹配，请选择%@工作流。", localizedArguments: { language in [String(describing: (node.kind == .video ? AppInterfaceStrings.text("视频", language: language) : AppInterfaceStrings.text("图片", language: language)))] })
                                .font(.system(size: 11)).foregroundColor(.orange)
                        }
                        DisclosureGroup(localizedContent: { language in AppInterfaceStrings.text("能力说明与输入限制", language: language) }) {
                            VStack(alignment: .leading, spacing: 8) {
                                AppLocalizedText(content: { language in capability.metadata["description"]?.stringValue ?? AppInterfaceStrings.text("暂无用途描述。", language: language) })
                                ForEach(ByteArtistContract.slots(capability.metadata["reference"]?.stringValue ?? ""), id: \.key) { slot in
                                    Text("\(slot.key) · \(slot.format)\n\(slot.description)\(slot.limits.isEmpty ? "" : "\n限制：" + slot.limits)")
                                }
                            }.font(.system(size: 11)).textSelection(.enabled)
                        }.font(.system(size: 11))
                        AppLocalizedText(content: { language in node.byteArtist.draft.outputBindings.isEmpty
                             ? AppInterfaceStrings.text("官方媒体结果会自动保存；其他结构可在任务区确认产物。", language: language)
                             : AppInterfaceStrings.text("已设置产物字段，生成完成后自动保存到节点。", language: language) })
                            .font(.system(size: 11)).foregroundColor(.secondary)
                        if !node.byteArtist.draft.outputBindings.isEmpty {
                            Button(localized: "恢复自动识别") { edit { $0.outputBindings = [] } }
                        }
                    }
                    if let task = node.generationTask, task.context.provider == .byteartist {
                        Divider()
                        AppLocalizedText("已提交任务 · BA / %@", localizedArguments: { language in [String(describing: (task.capabilityID))] }).font(.system(size: 11, weight: .semibold))
                        AppLocalizedText(content: { language in node.generationDiagnostic?.stageLabel ?? AppInterfaceStrings.text("等待查询原任务", language: language) })
                            .font(.system(size: 11)).foregroundColor(.secondary)
                        Text(task.taskID).font(.system(size: 10)).textSelection(.enabled)
                        if let raw = node.generationRawOutput {
                            let candidates = ByteArtistOutputSelection.candidates(raw)
                            if !candidates.isEmpty {
                                AppLocalizedText("选择媒体后确认取回，继续使用这个 BA 任务。")
                                    .font(.system(size: 11))
                                Toggle(localized: "同时保存数组中的其他产物", isOn: $allOutputs).font(.system(size: 11))
                                ForEach(candidates) { candidate in
                                    Button {
                                        bind(candidate, task: task)
                                        showingWorkflow = false
                                    } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            AppLocalizedText("确认并取回 · %@", localizedArguments: { language in [String(describing: (candidate.label))] }).font(.system(size: 11, weight: .medium))
                                            Text(candidate.url.host ?? "").font(.system(size: 10)).foregroundColor(.secondary)
                                        }.frame(maxWidth: .infinity, alignment: .leading)
                                    }.disabled(active).accessibilityIdentifier("canvas-ba-output-\(candidate.id)")
                                }
                            } else {
                                AppLocalizedText(content: { language in node.generationDiagnostic?.rawStatus == "finished"
                                     ? AppInterfaceStrings.text("此次完成响应没有可直接下载的媒体；可继续查询或复制诊断信息。", language: language)
                                     : AppInterfaceStrings.text("尚未取得完成后的产物，请继续查询原 BA 任务。", language: language) })
                                    .font(.system(size: 11)).foregroundColor(.orange)
                            }
                            DisclosureGroup(localizedContent: { language in AppInterfaceStrings.text("原始结果", language: language) }) {
                                Text((try? raw.encodedText()) ?? "").font(.system(size: 10))
                                    .textSelection(.enabled)
                            }.font(.system(size: 11))
                        }
                        Button(localized: "继续查询 BA 任务") { recover(task) }.disabled(active)
                            .accessibilityIdentifier("canvas-ba-recover")
                    }
                }.padding(.vertical, 2)
            }.frame(maxHeight: 500)
        }
        .padding(16).frame(width: 430)
        .background(CanvasTheme.canvasChromeSurface)
        .task { if !usesModel { catalog.loadIfNeeded() } }
    }

    @ViewBuilder
    private func field(_ key: String, rule: JSONValue, capability: GenerationCapability,
                       plan: CanvasWorkflowResolver.Plan?) -> some View {
        let type = rule["type"]?.stringValue ?? "JSON"
        let modelRole = capability.metadata["modelMedia"]?[key]?.stringValue
        let uploads = ByteArtistGenerationAdapter.uploadKeys(capability.metadata["reference"]?.stringValue ?? "",
            keys: Set(capability.inputSchema["properties"]?.objectValue?.keys.map { $0 } ?? []))
        let isUpload = uploads.contains(key) || modelRole != nil
        let source = node.byteArtist.draft.sources[key] ?? ""
        let unbound = plan.flatMap { node.byteArtist.unboundImageInput(for: key, capability: capability, images: $0.providerImages) }
        let automaticPath: String? = {
            if case .canvasReference(let path) = unbound { return path }
            if type == "string", let modelRole, node.byteArtist.draft.fields[key]?.isEmpty != false, let plan {
                return ByteArtistCanvasConfiguration.modelCanvasValue(role: modelRole, mode: model?.mode,
                    images: plan.providerImages, firstFrame: plan.edgeInputs.firstFramePath, lastFrame: plan.edgeInputs.lastFramePath)?.stringValue
            }
            return nil
        }()
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(rule["title"]?.stringValue ?? key).font(.system(size: 11, weight: .medium))
                Spacer()
                if type == "string" && (!usesModel || key == "prompt" || isUpload) {
                    Picker(localized: "输入来源", selection: Binding(get: { source }, set: { value in edit { $0.sources[key] = value.isEmpty ? nil : value } })) {
                        AppLocalizedText(automaticPath == nil ? "手动填写" : "自动使用参考图").tag("")
                        if !isUpload { AppLocalizedText("节点与上游提示词").tag("prompt") }
                        if isUpload {
                            if plan?.edgeInputs.firstFramePath != nil { AppLocalizedText("上游首帧").tag("firstFrame") }
                            if plan?.edgeInputs.lastFramePath != nil { AppLocalizedText("上游尾帧").tag("lastFrame") }
                            ForEach(Array((plan?.providerImages ?? []).enumerated()), id: \.offset) { index, path in
                                Text("\(index + 1) · \(URL(fileURLWithPath: path).lastPathComponent)").tag("image:\(index)")
                            }
                            if !source.isEmpty && resolvedSource(source, plan: plan) == nil { AppLocalizedText("绑定素材不可用").tag(source) }
                        }
                    }.labelsHidden().frame(maxWidth: 180)
                }
            }
            if source.isEmpty, type == "array", let modelRole {
                modelMediaField(key, role: modelRole, plan: plan)
            } else if source.isEmpty {
                let value = Binding(get: { node.byteArtist.draft.fields[key] ?? "" }, set: { value in
                    let ratio = presentationRatio(for: key, value: value, rule: rule, capability: capability)
                    edit(presentationRatio: ratio) { $0.fields[key] = value }
                })
                if let options = rule["enum"]?.arrayValue {
                    Picker(key, selection: value) {
                        AppLocalizedText("请选择").tag("")
                        ForEach(options.indices, id: \.self) { index in
                            let text = options[index].stringValue ?? (try? options[index].encodedText()) ?? ""
                            Text(text).tag(text)
                        }
                    }.labelsHidden()
                } else if type == "boolean" {
                    Picker(key, selection: value) {
                        AppLocalizedText("请选择").tag("")
                        AppLocalizedText("开启").tag("true")
                        AppLocalizedText("关闭").tag("false")
                    }.labelsHidden()
                } else {
                    HStack {
                        TextField(localizedContent: { language in type == "string" ? AppInterfaceStrings.text("输入内容", language: language) : AppInterfaceStrings.format("输入 %@", language: language, arguments: [String(describing: (type))]) }, text: value, axis: .vertical)
                            .lineLimit(1...5).textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("canvas-ba-input-\(key)")
                        if isUpload {
                            Button(localized: "选择文件") {
                                let panel = NSOpenPanel()
                                panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
                                panel.begin { response in
                                    if response == .OK, let url = panel.url { edit { $0.fields[key] = url.path } }
                                }
                            }
                        }
                    }
                }
            }
            if !source.isEmpty {
                if let resolved = resolvedSource(source, plan: plan) {
                    Text(source == "prompt" ? String(resolved.prefix(200)) : URL(fileURLWithPath: resolved).lastPathComponent)
                        .font(.system(size: 10)).foregroundColor(.secondary).lineLimit(3)
                        .textSelection(.enabled)
                } else {
                    AppLocalizedText("绑定的输入当前不可用，请补齐素材或改为手动填写。")
                        .font(.system(size: 10)).foregroundColor(.orange)
                }
            } else if let automaticPath {
                Text(URL(fileURLWithPath: automaticPath).lastPathComponent)
                    .font(.system(size: 10)).foregroundColor(.secondary).lineLimit(1)
            } else if let guidance = unbound?.guidance {
                AppLocalizedText(guidance).font(.system(size: 10)).foregroundColor(.orange)
            } else if modelRole == nil, let message = fieldError(key, rule: rule) {
                Text(message).font(.system(size: 10)).foregroundColor(.orange)
            }
            if let description = rule["description"]?.stringValue, !description.isEmpty {
                Text(description).font(.system(size: 10)).foregroundColor(.secondary)
            }
            if rule["minimum"] != nil || rule["maximum"] != nil {
                AppLocalizedText("范围：%@ — %@", localizedArguments: { language in [String(describing: (rule["minimum"].map { (try? $0.encodedText()) ?? "" } ?? AppInterfaceStrings.text("不限", language: language))), String(describing: (rule["maximum"].map { (try? $0.encodedText()) ?? "" } ?? AppInterfaceStrings.text("不限", language: language)))] })
                    .font(.system(size: 10)).foregroundColor(.secondary)
            }
        }
    }
    private func modelMediaField(_ key: String, role: String, plan: CanvasWorkflowResolver.Plan?) -> some View {
        let explicit = node.byteArtist.draft.fields[key].flatMap { try? JSONValue.decode(jsonText: $0) }?.arrayValue
        let inferred = ByteArtistCanvasConfiguration.modelCanvasValue(role: role, mode: model?.mode,
            images: plan?.providerImages ?? [], firstFrame: plan?.edgeInputs.firstFramePath,
            lastFrame: plan?.edgeInputs.lastFramePath)?.arrayValue ?? []
        let values = explicit ?? inferred
        let kinds: [UTType] = {
            switch role {
            case "images": return [.image]
            case "videos": return [.movie]
            case "audios": return [.audio]
            default: return model?.mode == "ev" || model?.mode == "edit" ? [.movie] : [.image, .movie, .audio]
            }
        }()
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                let path = value.stringValue ?? value["id"]?.stringValue ?? ""
                HStack {
                    Text("\(index + 1) · \(URL(fileURLWithPath: path).lastPathComponent)").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button {
                        var rest = values; rest.remove(at: index); saveModelMedia(rest, key: key)
                    } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.plain).localizedHelp("移除素材")
                }
            }
            HStack {
                Button(localized: "添加素材") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = true
                    panel.allowedContentTypes = kinds
                    if panel.runModal() == .OK {
                        let added: [JSONValue] = panel.urls.compactMap { url in
                            if role != "multimodal" { return .string(url.path) }
                            guard let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType else { return nil }
                            let format = type.conforms(to: .image) ? "img" : type.conforms(to: .movie) ? "video" : type.conforms(to: .audio) ? "audio" : ""
                            guard !format.isEmpty else { return nil }
                            return ["type": .string(format), "id": .string(url.path), "id_type": "store_id"]
                        }
                        saveModelMedia(values + added, key: key)
                    }
                }
                if explicit != nil {
                    Button(localized: "使用画布连线") { edit { $0.fields[key] = nil } }
                } else if !inferred.isEmpty {
                    AppLocalizedText("来自画布连线").foregroundStyle(.secondary)
                }
            }
        }.font(.system(size: 11))
    }
    private func saveModelMedia(_ values: [JSONValue], key: String) {
        edit { $0.fields[key] = try? JSONValue.array(values).encodedText() }
    }
    private func refreshModel(_ id: String) {
        refreshingModel = true
        modelError = nil
        Task { @MainActor in
            defer { refreshingModel = false }
            do {
                let capability = try await catalog.selectModel(id: id, force: true)
                if canvas.node(id: node.id)?.byteArtist.workflowID == id { select(capability) }
            } catch { modelError = error.localizedDescription }
        }
    }
    private func resolvedSource(_ source: String, plan: CanvasWorkflowResolver.Plan?) -> String? {
        guard let plan else { return nil }
        if source == "prompt" { return plan.prompt.isEmpty ? nil : plan.prompt }
        if source == "firstFrame" { return plan.edgeInputs.firstFramePath }
        if source == "lastFrame" { return plan.edgeInputs.lastFramePath }
        if source.hasPrefix("image:"), let index = Int(source.dropFirst(6)), plan.providerImages.indices.contains(index) {
            return plan.providerImages[index]
        }
        return nil
    }
    private func fieldError(_ key: String, rule: JSONValue) -> String? {
        guard let raw = node.byteArtist.draft.fields[key] else {
            let required = capability?.inputSchema["required"]?.arrayValue?.contains(.string(key)) == true
            return rule["default"] == nil && (node.byteArtist.edition == .legacy || required) ? "请填写此项" : nil
        }
        do { try ByteArtistContract.validateField(raw, schema: rule); return nil }
        catch { return error.localizedDescription }
    }
    private func presentationRatio(for key: String, value: String, rule: JSONValue,
                                   capability: GenerationCapability) -> String? {
        if ["aspect_ratio", "aspectRatio", "ratio"].contains(key),
           let ratio = CanvasNodeSizing.explicitRatio(value),
           (try? ByteArtistContract.validateField(value, schema: rule)) != nil {
            return ratio
        }
        if usesModel, key == "size", let size = ByteArtistQuickParameters(capability).dimensions(value) {
            return "\(size.width):\(size.height)"
        }
        return nil
    }
    private func edit(presentationRatio: String? = nil, _ change: (inout ByteArtistCanvasConfiguration.Draft) -> Void) {
        guard let live = canvas.node(id: node.id), live.createdAt == node.createdAt,
              live.generationSourceLane == lane, live.byteArtist.workflowID == node.byteArtist.workflowID else { return }
        var config = live.byteArtist
        var draft = config.draft; change(&draft); config.draft = draft
        canvas.updateNodeProvider(id: node.id, configuration: config, presentationRatio: presentationRatio)
    }
    private func select(_ capability: GenerationCapability) {
        let target: CanvasGenerationSourceLane = ByteArtistModelSelection(id: capability.id) == nil ? .baWorkflow : .baModel
        guard let live = canvas.node(id: node.id), live.createdAt == node.createdAt,
              live.generationSourceLane == target else { return }
        var config = live.byteArtist; config.select(capability)
        if config.draft.outputBindings.isEmpty { config.draft.outputBindings = catalog.mappings(for: capability) }
        canvas.updateNodeProvider(id: node.id, provider: .byteartist, configuration: config)
    }
    private func add(_ id: String, edition: ByteArtistCLIEdition? = nil) {
        let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
        catalog.add(id: clean, edition: edition) { capability in
            guard capability.kind == (node.kind == .video ? .video : .image) else {
                catalog.error = "该工作流的产物与当前节点类型不匹配。"
                return
            }
            select(capability)
        }
    }
    private func bind(_ candidate: ByteArtistOutputSelection.Candidate, task: GenerationTaskHandle) {
        let binding = ByteArtistOutputSelection.binding(candidate, kind: task.kind, allItems: allOutputs)
        guard let handle = try? GenerationTaskHandle(context: task.context, taskID: task.taskID,
            capabilityID: task.capabilityID, capabilityRevision: task.capabilityRevision, kind: task.kind,
            outputBindings: [binding], cliVersion: task.cliVersion, seed: task.seed,
            byteArtistEdition: task.byteArtistEdition, byteArtistCredential: task.byteArtistCredential),
              let live = canvas.node(id: node.id), live.generationTask == task else { return }
        var config = live.byteArtist
        config.saveBindings([binding], task: task)
        canvas.updateNodeProvider(id: node.id, configuration: config)
        canvas.updateNode(id: node.id) { $0.generationTask = handle }
        catalog.saveMappings([binding], task: task)
        canvas.flushSave()
        recover(handle)
    }
    private func recover(_ task: GenerationTaskHandle) {
        guard let live = canvas.node(id: node.id), live.createdAt == node.createdAt,
              live.generationTask?.taskID == task.taskID else { return }
        showingWorkflow = false
        showingParameters = false
        canvas.recoverGenerationAction?(live)
    }
}
