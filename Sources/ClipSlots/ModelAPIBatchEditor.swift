import SwiftUI
import AppKit
import ClipSlotsKit

private struct ModelAPIDraftRow: Identifiable {
    let id = UUID()
    var profile = ModelProfile()
    var scope: ModelCredentialScope = .agent
    var key = ""
}

struct ModelAPIBatchEditor: View {
    @ObservedObject var models: ModelWorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var rows = [ModelAPIDraftRow()]
    @State private var busy = false
    @State private var error: String?
    @State private var showFormat = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("批量配置 API").font(.system(size: 20, weight: .medium))
                    Text("所有行校验通过后一次保存，每个用途使用独立密钥。").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("格式说明") { showFormat.toggle() }
                Button("粘贴 JSON / TSV", action: paste).accessibilityIdentifier("model-batch-paste")
            }
            if showFormat {
                VStack(alignment: .leading, spacing: 6) {
                    Text("TSV 按制表符分列：scope、name、model、endpoint、key、kind、contract。后两列可省略。JSON 使用相同字段的字符串数组对象。")
                    Text("用途：agent / canvasAgent / canvasText / canvasImage / canvasAudio / canvasVideo / evaluation。视频和复杂异步接口请先在 API 配置中创建，再在下方选择已有模型批量更新密钥。")
                    Text("剪贴板仅在点击粘贴时读取，原文不展示、不写文件。粘贴成功后清空本机当前剪贴板。")
                }.font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(12).background(ModelCenterStyle.inset, in: RoundedRectangle(cornerRadius: 6))
            }
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach($rows) { $row in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Picker("模型", selection: Binding(get: {
                                    models.document.profiles.contains { $0.id == row.profile.id } ? row.profile.id : ""
                                }, set: { id in
                                    if let found = models.document.profiles.first(where: { $0.id == id }) {
                                        row.profile = found
                                        if !models.credentialScopes(for: found).contains(row.scope) {
                                            row.scope = models.credentialScopes(for: found).first ?? .evaluation
                                        }
                                    } else { row.profile = ModelProfile(); row.scope = .agent }
                                })) {
                                    Text("新增 API 模型").tag("")
                                    ForEach(models.document.profiles.filter { !$0.isCLI }) { Text($0.name).tag($0.id) }
                                }.frame(maxWidth: 300)
                                Picker("用途", selection: $row.scope) {
                                    ForEach(models.credentialScopes(for: row.profile)) { Text($0.title).tag($0) }
                                }.frame(maxWidth: 240)
                                Spacer()
                                Button(role: .destructive) {
                                    let id = row.id
                                    if let i = rows.firstIndex(where: { $0.id == id }) { rows[i].key = "" }
                                    rows.removeAll { $0.id == id }
                                } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.plain).accessibilityLabel("移除此行").disabled(rows.count == 1)
                            }
                            HStack(spacing: 10) {
                                TextField("自定义名称", text: $row.profile.name)
                                TextField("上游模型标识", text: $row.profile.model)
                            }
                            HStack(spacing: 10) {
                                TextField("完整 HTTPS 请求地址", text: $row.profile.endpoint)
                                    .disabled(row.profile.managedRuntime == .cloud || row.profile.serviceID != nil)
                                SecureField("密钥，留空保留已绑定项", text: $row.key).frame(width: 250)
                                    .accessibilityIdentifier("model-batch-secret")
                            }
                            if models.document.profiles.contains(where: { $0.id == row.profile.id }) {
                                Text(models.credentialStatus(row.profile, scope: row.scope)).font(.system(size: 10)).foregroundStyle(.secondary)
                            } else {
                                HStack {
                                    Picker("类型", selection: $row.profile.kind) {
                                        ForEach(ModelKind.allCases) { Text($0.title).tag($0) }
                                    }
                                    Picker("接口契约", selection: $row.profile.contract) {
                                        ForEach(ModelAPIContract.allCases) { Text($0.title).tag($0) }
                                    }
                                }
                            }
                        }.textFieldStyle(.roundedBorder).padding(14)
                            .background(ModelCenterStyle.surface, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(ModelCenterStyle.border))
                    }
                }
            }
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(.orange) }
            HStack {
                Button("添加一行") { rows.append(ModelAPIDraftRow()) }.disabled(rows.count >= 50 || busy)
                Text("\(rows.count) / 50").font(ModelCenterStyle.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { clear(); dismiss() }.disabled(busy)
                Button(busy ? "正在保存…" : "保存全部") { save() }
                    .disabled(busy || !models.canWrite).accessibilityIdentifier("model-batch-save")
            }
        }.padding(22).frame(width: 820, height: 680).background(ModelCenterStyle.sidebar)
            .interactiveDismissDisabled(busy).onDisappear(perform: clear)
    }
    private func clear() { for index in rows.indices { rows[index].key = "" } }
    private func paste() {
        guard !busy else { return }
        let pasteboard = NSPasteboard.general
        let change = pasteboard.changeCount
        guard let text = pasteboard.string(forType: .string) else { error = "剪贴板没有可读取的文本。"; return }
        do {
            let entries = try ModelAPIBatchParser.parse(text)
            var known = models.document.profiles
            var parsed: [ModelAPIDraftRow] = []
            for entry in entries {
                var profile = entry.profile
                if let existing = known.first(where: {
                    $0.name == profile.name && $0.model == profile.model && $0.endpoint == profile.endpoint &&
                        $0.kind == profile.kind && $0.contract == profile.contract && $0.managedRuntime == nil
                }) { profile = existing }
                else { known.append(profile) }
                parsed.append(.init(profile: profile, scope: entry.scope, key: entry.key))
            }
            clear(); rows = parsed; error = nil
            if pasteboard.changeCount == change { pasteboard.clearContents() }
        } catch { self.error = error.localizedDescription }
    }
    private func save() {
        guard !busy else { return }
        let entries = rows.map { ModelAPIBatchEntry(profile: $0.profile, scope: $0.scope, key: $0.key) }
        do {
            _ = try ModelAPIConfigurationPlan(entries: entries, document: models.document)
        } catch { self.error = error.localizedDescription; return }
        busy = true; error = nil
        Task {
            defer { busy = false }
            if await models.saveAPIConfigurations(entries) { clear(); dismiss() }
            else { error = models.message ?? "保存未完成，原配置已保留。" }
        }
    }
}
