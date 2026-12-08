import SwiftUI
import UniformTypeIdentifiers
import ClipSlotsKit

struct WorkflowSkillEditor: View {
    @State var draft: WorkflowSkill
    let context: CanvasAgentContext
    var source: CanvasAgentContext.SkillDraft?
    var original: WorkflowSkill?
    var onSaved: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var selectedWorkflow = false
    @State private var saving = false
    @State private var error: String?
    @State private var bindingNode = ""
    @State private var bindingField: WorkflowSkill.Field = .body
    @State private var bindingName = ""
    @State private var bindingMatch = ""
    @State private var bindingVariable = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(original == nil ? "保存创作 Skill" : "编辑 Skill · 新版本")
                        .font(.system(size: 21, weight: .semibold))
                    AppLocalizedText("核对方法，定义变化的输入，让节点与连线可以再次使用。")
                        .font(.system(size: 12)).foregroundColor(.secondary)
                }
                Spacer()
                Button(localized: "取消") { dismiss() }.disabled(saving)
                    .accessibilityIdentifier("workflow-skill-cancel")
            }
            HStack {
                TextField(localized: "Skill 名称", text: $draft.name).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("workflow-skill-name")
                if original == nil {
                    Picker(localized: "保存到", selection: $draft.scope) {
                        AppLocalizedText("个人 Skill 库").tag(WorkflowSkill.Scope.personal)
                        AppLocalizedText("当前项目").tag(WorkflowSkill.Scope.project)
                    }.frame(width: 220)
                    .onChange(of: draft.scope) { scope in draft.projectID = scope == .project ? context.projectID : nil }
                } else {
                    AppLocalizedText("v%@ → 新版本", localizedArguments: { language in [String(describing: (original?.version ?? 0))] }).font(.caption).foregroundColor(.secondary)
                }
            }
            TextField(localized: "适用场景，例如：保持角色一致的产品短片", text: $draft.summary).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("workflow-skill-summary")
            if let source, !source.turn.selectionIDs.isEmpty {
                Picker(localized: "工作流范围", selection: $selectedWorkflow) {
                    AppLocalizedText("整个项目").tag(false)
                    AppLocalizedText("发送时选区与上游").tag(true)
                }.pickerStyle(.segmented)
                    .localizedHelp("更改范围会重新建立变量绑定。")
                    .onChange(of: selectedWorkflow) { value in
                        do {
                            let rebuilt = try WorkflowSkill(snapshot: source.snapshot, method: draft.method,
                                messageID: draft.provenance.messageID, receipts: draft.provenance.readReceipts, selectedWorkflow: value)
                            draft.graph = rebuilt.graph; draft.provenance = rebuilt.provenance
                            bindingNode = ""; bindingVariable = ""
                        } catch { self.error = error.localizedDescription }
                    }
            }
            Picker("", selection: $tab) {
                AppLocalizedText("方法说明").tag(0)
                AppLocalizedText("输入变量 · %@", localizedArguments: { language in [String(describing: (draft.graph.variables.count))] }).tag(1)
                AppLocalizedText("流程与来源 · %@ 节点", localizedArguments: { language in [String(describing: (draft.graph.nodes.count))] }).tag(2)
            }.pickerStyle(.segmented)
            Group {
                if tab == 0 { methodEditor }
                else if tab == 1 { variablesEditor }
                else { graphPreview }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let error { Text(error).font(.caption).foregroundColor(.orange) }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Text(original == nil ? "同名 Skill 分别保存，使用独立身份。" : "保留旧版本及已发送的引用快照。")
                    .font(.caption).foregroundColor(.secondary)
                Spacer()
                Button(original == nil ? "确认保存" : "确认保存新版本", action: save)
                    .buttonStyle(AppControlButtonStyle(role: .primary)).disabled(saving || !context.isActive)
                    .accessibilityIdentifier("workflow-skill-save")
            }
        }.padding(24).frame(width: 780, height: 660)
            .background(TapSkin.tone(0xfafafa, 0x161616))
    }

    private var methodEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            AppLocalizedText("建议保留：适用条件、稳定步骤、审美约束、验收标准；区分图事实、已确认决策与推测。")
                .font(.caption).foregroundColor(.secondary)
            TextEditor(text: $draft.method).font(.system(size: 13))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.2)))
                .accessibilityIdentifier("workflow-skill-method")
            if let original {
                DisclosureGroup("比较旧版 · \(original.method == draft.method ? "方法未变" : "方法已修改") · \(original.graph == draft.graph ? "流程未变" : "流程或变量已修改")") {
                    ScrollView { Text(original.method).font(.caption).textSelection(.enabled) }.frame(maxHeight: 90)
                }.font(.caption)
            }
        }
    }

    private var variablesEditor: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                AppLocalizedText("只替换绑定的字段。填写替换片段可保留其余文字；留空则替换整个字段。")
                    .font(.caption).foregroundColor(.secondary)
                ForEach(draft.graph.variables) { variable in
                    variableRow(variable)
                }
                Divider()
                AppLocalizedText("添加字段绑定").font(.headline)
                HStack {
                    Picker(localized: "变量", selection: $bindingVariable) {
                        AppLocalizedText("新变量").tag("")
                        ForEach(draft.graph.variables) { Text($0.name).tag($0.id) }
                    }
                    if bindingVariable.isEmpty { TextField(localized: "变量名称，例如产品", text: $bindingName).textFieldStyle(.roundedBorder) }
                }
                HStack {
                    Picker(localized: "节点", selection: $bindingNode) {
                        AppLocalizedText("选择节点").tag("")
                        ForEach(draft.graph.nodes) { Text("\($0.id) · \($0.title)").tag($0.id) }
                    }
                    Picker(localized: "字段", selection: $bindingField) {
                        ForEach(WorkflowSkill.Field.allCases, id: \.self) { AppLocalizedText($0.label).tag($0) }
                    }
                }
                if bindingField.type == .text {
                    TextField(localized: "仅替换这个片段（留空替换整个字段）", text: $bindingMatch).textFieldStyle(.roundedBorder)
                }
                Button(localized: "添加绑定", action: addBinding).disabled(bindingNode.isEmpty)
                    .accessibilityIdentifier("workflow-skill-add-binding")
            }.padding(2)
        }
    }
    private func variableRow(_ variable: WorkflowSkill.Variable) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                TextField(localized: "变量名称", text: Binding(get: {
                    draft.graph.variables.first { $0.id == variable.id }?.name ?? ""
                }, set: { value in editVariable(variable.id) { $0.name = value } })).textFieldStyle(.roundedBorder)
                Text(variable.kind.rawValue).font(.caption).foregroundColor(.secondary)
                Toggle(localized: "必填", isOn: Binding(get: { variable.required },
                    set: { value in editVariable(variable.id) { $0.required = value } })).toggleStyle(.checkbox)
                Button(role: .destructive) { draft.graph.variables.removeAll { $0.id == variable.id } } label: {
                    Image(systemName: "trash")
                }.buttonStyle(.plain).localizedHelp("移除变量及其绑定")
            }
            Text(variable.bindings.map {
                "\($0.nodeID) · \($0.field.label)" + ($0.match.map { " · “\($0)”" } ?? " · 整个字段")
            }.joined(separator: "\n")).font(.caption).foregroundColor(.secondary)
            if variable.kind == .text {
                TextField(localized: "默认值（可留空）", text: Binding(get: { variable.defaultValue?.displayText ?? "" },
                    set: { value in editVariable(variable.id) { $0.defaultValue = value.isEmpty ? nil : .text(value) } }))
                    .textFieldStyle(.roundedBorder)
            } else if variable.kind == .integer {
                HStack {
                    TextField(localized: "默认秒数", text: Binding(get: { variable.defaultValue?.displayText ?? "" },
                        set: { value in editVariable(variable.id) { $0.defaultValue = Int(value).map(WorkflowSkill.Value.integer) } }))
                    TextField(localized: "最小值", value: Binding(get: { variable.minimum },
                        set: { value in editVariable(variable.id) { $0.minimum = value } }), format: .number)
                    TextField(localized: "最大值", value: Binding(get: { variable.maximum },
                        set: { value in editVariable(variable.id) { $0.maximum = value } }), format: .number)
                }.textFieldStyle(.roundedBorder)
            } else if variable.kind == .boolean {
                Picker(localized: "默认值", selection: Binding(get: { variable.defaultValue?.displayText ?? "" }, set: { value in
                    editVariable(variable.id) { $0.defaultValue = value.isEmpty ? nil : .boolean(value == "true") }
                })) {
                    AppLocalizedText("不预设").tag(""); AppLocalizedText("是").tag("true"); AppLocalizedText("否").tag("false")
                }
            } else {
                AppLocalizedText("每次复用时通过文件选择器绑定素材。").font(.caption).foregroundColor(.secondary)
            }
        }.padding(12).background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }
    private var graphPreview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                WorkflowSkillGraphView(nodes: draft.graph.nodes, edges: draft.graph.edges)
                ForEach(draft.graph.nodes) { node in
                    DisclosureGroup("\(node.id) · \(node.title) · \(node.configuration.displayName)") {
                        Text(node.body.isEmpty ? "无正文" : node.body).textSelection(.enabled)
                        if !node.configuration.textGenerationPrompt.isEmpty {
                            AppLocalizedText("优化指令：%@", node.configuration.textGenerationPrompt)
                        }
                        AppLocalizedText("模型：%@ · 比例：%@", localizedArguments: { language in [String(describing: (node.configuration.model)), String(describing: (node.configuration.ratio))] })
                        if let source = draft.provenance.sources.first(where: { $0.localID == node.id }) {
                            AppLocalizedText("来源修订：%@%@", localizedArguments: { language in [
                                String(source.bodyRevision.prefix(16)),
                                AppInterfaceStrings.text(source.runID == nil ? " · 无运行记录" : " · 有运行记录", language: language)
                            ] })
                            if let turn = self.source?.turn {
                                Button(localized: "定位来源节点") { context.locate(nodeID: source.nodeID, turn: turn) }
                            }
                        }
                    }.font(.caption)
                }
                Divider()
                ForEach(draft.provenance.limitations, id: \.self) { Text($0).font(.caption).foregroundColor(.secondary) }
            }
        }
    }
    private func editVariable(_ id: String, change: (inout WorkflowSkill.Variable) -> Void) {
        guard let index = draft.graph.variables.firstIndex(where: { $0.id == id }) else { return }
        change(&draft.graph.variables[index])
    }
    private func addBinding() {
        let binding = WorkflowSkill.Binding(nodeID: bindingNode, field: bindingField,
            match: bindingField.type == .text && !bindingMatch.isEmpty ? bindingMatch : nil)
        var next = draft
        if let index = next.graph.variables.firstIndex(where: { $0.id == bindingVariable }) {
            next.graph.variables[index].bindings.append(binding)
        } else {
            next.graph.variables.append(.init(name: bindingName, kind: bindingField.type, bindings: [binding]))
        }
        do {
            try next.validate()
            draft = next; error = nil; bindingMatch = ""; bindingName = ""
        } catch { self.error = error.localizedDescription }
    }
    private func save() {
        guard context.isActive else { return }
        let value = draft, expected = original?.version
        saving = true; error = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try WorkflowSkillStore().save(value, expectedVersion: expected) }
            }.value
            saving = false
            switch result {
            case .success:
                AgentSkillLibrary.shared.refreshWorkflows(projectID: context.projectID)
                AgentSkillLibrary.shared.refreshWorkflows(projectID: nil)
                NotificationCenter.default.post(name: .workspaceWorkflowTemplateSaved, object: nil)
                onSaved?(); dismiss()
            case .failure(let error): self.error = error.localizedDescription
            }
        }
    }
}

/// Geometry and directional edges are shown together with full text below the preview.
struct WorkflowSkillGraphView: View {
    let nodes: [WorkflowSkill.Node]
    let edges: [WorkflowSkill.Edge]
    var height: CGFloat = 200
    var showsEdgeList = true
    var body: some View {
        Canvas { graphics, size in
            guard !nodes.isEmpty else { return }
            let minX = nodes.map { $0.configuration.x }.min() ?? 0
            let minY = nodes.map { $0.configuration.y }.min() ?? 0
            let maxX = nodes.map { $0.configuration.x + $0.configuration.width }.max() ?? 1
            let maxY = nodes.map { $0.configuration.y + $0.configuration.height }.max() ?? 1
            let inset: CGFloat = height < 120 ? 8 : 15
            let scale = max(0, min((size.width - 2 * inset) / max(1, maxX - minX),
                                   (size.height - 2 * inset) / max(1, maxY - minY)))
            let x = (size.width - (maxX - minX) * scale) / 2
            let y = (size.height - (maxY - minY) * scale) / 2
            var rects: [String: CGRect] = [:]
            for node in nodes {
                let c = node.configuration
                rects[node.id] = CGRect(x: x + (c.x - minX) * scale, y: y + (c.y - minY) * scale,
                    width: c.width * scale, height: c.height * scale)
            }
            for edge in edges {
                guard let a = rects[edge.from], let b = rects[edge.to] else { continue }
                var path = Path()
                let start = CGPoint(x: a.maxX, y: a.midY), end = CGPoint(x: b.minX, y: b.midY)
                path.move(to: start); path.addCurve(to: end,
                    control1: CGPoint(x: (start.x + end.x) / 2, y: start.y),
                    control2: CGPoint(x: (start.x + end.x) / 2, y: end.y))
                graphics.stroke(path, with: .color(.secondary.opacity(0.55)), lineWidth: 1.5)
                var arrow = Path(); arrow.move(to: CGPoint(x: end.x - 5, y: end.y - 3))
                arrow.addLine(to: end); arrow.addLine(to: CGPoint(x: end.x - 5, y: end.y + 3))
                graphics.stroke(arrow, with: .color(.secondary), lineWidth: 1.5)
            }
            for node in nodes {
                guard let rect = rects[node.id] else { continue }
                graphics.fill(Path(roundedRect: rect, cornerRadius: 6), with: .color(TapSkin.accent.opacity(0.09)))
                graphics.stroke(Path(roundedRect: rect, cornerRadius: 6), with: .color(TapSkin.accent.opacity(0.45)), lineWidth: 1)
                if rect.width >= 13, rect.height >= 10 {
                    var clipped = graphics
                    clipped.clip(to: Path(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerRadius: 5))
                    let label = height < 120 || rect.width < 48
                        ? Text(Image(systemName: node.configuration.kind.symbolName))
                        : Text(node.title)
                    clipped.draw(label.font(.system(size: min(11, max(6, rect.width / 9))))
                        .foregroundColor(TapSkin.ink), at: CGPoint(x: rect.midX, y: rect.midY))
                }
            }
        }.frame(height: height).background(.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
            .localizedAccessibilityLabel("%@ 个节点，%@ 条有向连线", localizedArguments: { language in [String(describing: (nodes.count)), String(describing: (edges.count))] })
        if showsEdgeList { VStack(alignment: .leading, spacing: 4) {
            ForEach(edges.sorted { $0.order < $1.order }) { edge in
                Text("\(edge.order + 1). \(edge.from) → \(edge.to) · \(edge.role.displayName)").font(.caption).foregroundColor(.secondary)
            }
        } }
    }
}

struct WorkflowSkillLibraryView: View {
    @ObservedObject var model: AgentChatModel
    @ObservedObject var context: CanvasAgentContext
    @ObservedObject private var library = AgentSkillLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var opened: Opened?
    @State private var error: String?
    @State private var loading = false
    private struct Opened: Identifiable {
        let id = UUID()
        let skill: WorkflowSkill
        let editing: Bool
    }
    private var entries: [WorkflowSkillStore.Entry] {
        (library.workflowEntries[context.projectID] ?? []).filter {
            query.isEmpty || ($0.name + $0.summary + $0.sourceLabel).localizedCaseInsensitiveContains(query)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                AppLocalizedText("我的创作 Skill").font(.system(size: 21, weight: .semibold))
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button(localized: "刷新") { library.refreshWorkflows(projectID: context.projectID) }
                Button(localized: "关闭") { dismiss() }.accessibilityIdentifier("workflow-skill-library-close")
            }
            TextField(localized: "搜索名称、适用场景或来源", text: $query).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("workflow-skill-search")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if entries.isEmpty {
                        AppLocalizedText("还没有匹配的 Skill。在 Agent 回复下方选择“保存为 Skill”，核对方法和流程后即可加入。")
                            .foregroundColor(.secondary).padding(.vertical, 30)
                    }
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(entry.name).font(.headline)
                                Spacer()
                                Text(entry.sourceLabel).font(.caption).foregroundColor(.secondary)
                            }
                            Group { if entry.summary.isEmpty { AppLocalizedText("未填写适用场景") } else { Text(verbatim: entry.summary) } }.font(.callout).foregroundColor(.secondary)
                            HStack {
                                AppLocalizedText("%@ 节点 · %@ 连线", localizedArguments: { language in [String(describing: (entry.nodeCount)), String(describing: (entry.edgeCount))] }).font(.caption)
                                Spacer()
                                Button(localized: "引用到对话") {
                                    model.addSkillReference(name: entry.name, path: WorkflowSkillStore().markdownURL(entry).path, workflow: entry)
                                    dismiss()
                                }.disabled(model.isRunning).accessibilityIdentifier("workflow-skill-reference")
                                Button(localized: "编辑新版本") { open(entry, editing: true) }
                                    .accessibilityIdentifier("workflow-skill-edit")
                                Button(localized: "在新项目使用") { open(entry, editing: false) }.buttonStyle(AppControlButtonStyle(role: .primary))
                                    .accessibilityIdentifier("workflow-skill-reuse")
                            }
                        }.padding(14).background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            if let error { Text(error).font(.caption).foregroundColor(.orange) }
            AppLocalizedText("创建流程后，再从画布生成。历史版本保留在个人库中。").font(.caption).foregroundColor(.secondary)
        }.padding(24).frame(width: 760, height: 580)
            .background(TapSkin.tone(0xfafafa, 0x161616))
            .onAppear { library.refreshWorkflows(projectID: context.projectID) }
            .sheet(item: $opened) { item in
                if item.editing {
                    WorkflowSkillEditor(draft: item.skill, context: context, original: item.skill)
                } else {
                    WorkflowSkillReuseView(skill: item.skill, context: context)
                }
            }
    }
    private func open(_ entry: WorkflowSkillStore.Entry, editing: Bool) {
        let project = context.projectID
        loading = true; error = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try WorkflowSkillStore().load(entry, projectID: project) }
            }.value
            loading = false
            guard context.isActive else { return }
            switch result {
            case .success(let skill): opened = Opened(skill: skill, editing: editing)
            case .failure(let error): self.error = error.localizedDescription
            }
        }
    }
}

struct WorkflowSkillReuseView: View {
    let skill: WorkflowSkill
    var context: CanvasAgentContext? = nil
    var onInsert: ((WorkflowSkill.Instance) async throws -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: WorkflowSkill.Value] = [:]
    @State private var textValues: [String: String] = [:]
    @State private var projectName = ""
    @State private var instance: WorkflowSkill.Instance?
    @State private var error: String?
    @State private var creating = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                AppLocalizedText("使用 %@", localizedArguments: { language in [String(describing: (skill.name))] }).font(.system(size: 21, weight: .semibold))
                Spacer(); Button(localized: "取消") { dismiss() }.disabled(creating)
            }
            if onInsert == nil {
                TextField(localized: "新项目名称", text: $projectName).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("workflow-skill-project-name")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let instance {
                        WorkflowSkillGraphView(nodes: instance.nodes, edges: instance.edges)
                        ForEach(instance.nodes) { node in
                            DisclosureGroup("\(node.id) · \(node.title)") {
                                Text(node.body).font(.caption).textSelection(.enabled)
                                AppLocalizedText("指令：%@\n模型：%@ · %@", localizedArguments: { language in [String(describing: (node.configuration.textGenerationPrompt)), String(describing: (node.configuration.model)), String(describing: (node.configuration.ratio))] })
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                        ForEach(Array(instance.issues.enumerated()), id: \.offset) { _, issue in
                            Label(issue, systemImage: "exclamationmark.circle").font(.caption).foregroundColor(.orange)
                        }
                    } else {
                        ForEach(skill.graph.variables) { variable in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(variable.name + (variable.required ? " · 必填" : " · 可选")).font(.headline)
                                variableInput(variable)
                                Text(variable.bindings.map { "\($0.nodeID) · \($0.field.label)" }.joined(separator: "、"))
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                        if skill.graph.variables.isEmpty { AppLocalizedText("此 Skill 使用固定内容，可在创建后的画布继续编辑。").foregroundColor(.secondary) }
                    }
                }
            }
            if let error { Text(error).foregroundColor(.orange).font(.caption) }
            if onInsert == nil {
                AppLocalizedText("确认后创建可编辑节点与连线。待绑定素材和模型提示会保留；本次操作不提交生成任务。")
                    .font(.caption).foregroundColor(.secondary)
            }
            HStack {
                if instance != nil { Button(localized: "返回填写") { instance = nil } }
                Spacer()
                if creating { ProgressView().controlSize(.small) }
                if let instance {
                    Button(localized: onInsert == nil ? "确认创建项目" : "添加到当前画布") {
                        creating = true
                        Task {
                            do {
                                if let onInsert { try await onInsert(instance) }
                                else if let context { try await context.createWorkflowProject(name: projectName, instance: instance) }
                                else { throw AgentCanvasError.staleTarget }
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                            creating = false
                        }
                    }.buttonStyle(AppControlButtonStyle(role: .primary))
                        .disabled(creating || (onInsert == nil && context?.isActive != true))
                        .accessibilityIdentifier("workflow-skill-create-project")
                } else {
                    Button(localized: "预览工作流", action: prepare).buttonStyle(AppControlButtonStyle(role: .primary))
                        .accessibilityIdentifier("workflow-skill-preview-graph")
                }
            }
        }.padding(24).frame(width: 760, height: 650).background(TapSkin.tone(0xfafafa, 0x161616))
            .onAppear {
                projectName = skill.name
                for variable in skill.graph.variables { textValues[variable.id] = variable.defaultValue?.displayText ?? "" }
            }
    }
    @ViewBuilder private func variableInput(_ variable: WorkflowSkill.Variable) -> some View {
        if variable.kind == .images || variable.kind == .video {
            HStack {
                Button(localized: "选择%@…", localizedArguments: { language in [String(describing: (variable.kind == .images ? AppInterfaceStrings.text("图片", language: language) : AppInterfaceStrings.text("视频", language: language)))] }) {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = variable.kind == .images ? [.image] : [.movie]
                    panel.allowsMultipleSelection = variable.kind == .images
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK { values[variable.id] = .resources(panel.urls.map(\.path)) }
                }
                if case .resources(let paths) = values[variable.id] {
                    Text(paths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: "、")).font(.caption).lineLimit(2)
                    Button(localized: "清除") { values[variable.id] = nil }
                }
            }
        } else if variable.kind == .boolean {
            Picker("", selection: Binding(get: { textValues[variable.id] ?? "" }, set: { textValues[variable.id] = $0 })) {
                AppLocalizedText("请选择").tag(""); AppLocalizedText("是").tag("true"); AppLocalizedText("否").tag("false")
            }.pickerStyle(.segmented)
        } else {
            TextField(variable.kind == .integer ? "整数" : "输入内容",
                text: Binding(get: { textValues[variable.id] ?? "" }, set: { textValues[variable.id] = $0 }))
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("workflow-skill-value-" + variable.id)
        }
    }
    private func prepare() {
        do {
            var inputs = values
            for variable in skill.graph.variables where variable.kind != .images && variable.kind != .video {
                inputs[variable.id] = try variable.parse(textValues[variable.id] ?? "")
                if variable.required && inputs[variable.id] == nil && variable.defaultValue == nil {
                    throw AgentOperationError("请填写\(variable.name)。")
                }
            }
            instance = try skill.instantiate(values: inputs,
                models: CrateModelCatalogStore.shared.imageModels + CrateModelCatalogStore.shared.videoModels)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
