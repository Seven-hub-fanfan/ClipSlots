import SwiftUI
import ClipSlotsKit
import AppKit
import AVKit

struct ModelProfileEditor: View {
    @State var profile: ModelProfile
    @ObservedObject var models: ModelWorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var keys: [ModelCredentialScope: String] = [:]
    @State private var currency = "CNY"
    @State private var inputPrice = ""
    @State private var outputPrice = ""
    @State private var requestPrice = ""
    @State private var advanced = false
    @State private var parameters = "{}"
    @State private var mapping = "{}"
    @State private var headers = "{}"
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(profile.isCLI ? "CLI 模型配置" : profile.managedRuntime == .gateway ? "Agent 网关配置" : "API 模型配置")
                .font(.system(size: 20, weight: .medium))
            ScrollView {
                Form {
                    TextField("自定义名称", text: $profile.name).accessibilityIdentifier("model-profile-name")
                    if !profile.isCLI && profile.managedRuntime == nil && profile.catalogID == nil {
                        ModelProfileLookupRow(profile: $profile, models: models, headers: headers, keys: keys, saving: busy)
                    } else {
                        TextField("模型标识", text: $profile.model)
                    }
                    if let id = profile.catalogID {
                        LabeledContent("目录关联", value: ModelCatalogPresentation.identifier(id))
                    }
                    if profile.managedRuntime == nil {
                        Picker("输出类型", selection: $profile.kind) { ForEach(ModelKind.allCases) { Text($0.title).tag($0) } }
                    }
                    if !profile.isCLI {
                        if profile.managedRuntime == .cloud {
                            LabeledContent("服务地址", value: profile.endpoint)
                        } else {
                        if profile.managedRuntime != .gateway {
                        Picker("共享服务连接", selection: Binding(get: { profile.serviceID ?? "" }, set: { profile.serviceID = $0.isEmpty ? nil : $0 })) {
                            Text("独立完整地址").tag("")
                            ForEach(models.document.services ?? []) { Text($0.name).tag($0.id) }
                        }
                        }
                        TextField(profile.serviceID == nil ? "完整请求地址" : "请求路径 / 完整地址", text: $profile.endpoint)
                            .accessibilityIdentifier("model-profile-endpoint")
                        if profile.managedRuntime == nil {
                        Picker("接口契约", selection: $profile.contract) { ForEach(ModelAPIContract.allCases) { Text($0.title).tag($0) } }
                        if let entry = models.catalog?.entries.first(where: { $0.id == profile.catalogID }),
                           let variants = entry.config["variants"]?.arrayValue, !variants.isEmpty {
                            Picker("目录变体", selection: Binding(get: { profile.catalogVariantKey ?? "" }, set: { profile.catalogVariantKey = $0.isEmpty ? nil : $0 })) {
                                Text("按节点输入选择").tag("")
                                ForEach(variants.indices, id: \.self) { i in Text(variants[i]["modelType"]?.stringValue ?? "").tag(variants[i]["key"]?.stringValue ?? "") }
                            }
                        }
                        }
                        }
                        if profile.serviceID == nil { Toggle("需要密钥", isOn: $profile.requiresKey) }
                        if (try? ModelHubResolver.resolve(profile, services: models.document.services ?? []))?.requiresKey ?? profile.requiresKey {
                            Section("各用途独立密钥") {
                                ForEach(models.credentialScopes(for: profile)) { scope in
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack {
                                            Text(scope.title).font(.system(size: 12))
                                            Spacer()
                                            let status = models.credentialStatus(profile, scope: scope)
                                            Text(status).font(.system(size: 10)).foregroundStyle(.secondary)
                                            if (scope == .agent || scope == .canvasAgent) &&
                                                (status == "旧密钥待验证" || status == "已绑定") {
                                                Button(localized: "授权密钥") {
                                                    busy = true; error = nil
                                                    Task {
                                                        defer { busy = false }
                                                        if !(await models.authorizeCredential(profileID: profile.id, scope: scope)) {
                                                            error = models.message
                                                        }
                                                    }
                                                }
                                                .buttonStyle(.borderless)
                                                .disabled(busy || !models.canWrite || !(keys[scope] ?? "").isEmpty)
                                                .accessibilityIdentifier("model-authorize-\(scope.rawValue)")
                                            }
                                        }
                                        SecureField("输入新密钥，留空保留", text: Binding(
                                            get: { keys[scope] ?? "" }, set: { keys[scope] = $0 }))
                                            .accessibilityIdentifier("model-key-\(scope.rawValue)")
                                    }.padding(.vertical, 4)
                                }
                            }
                        }
                        if profile.managedRuntime == nil {
                        DisclosureGroup("高级接口参数", isExpanded: $advanced) {
                        TextField("认证请求头", text: $profile.authHeader)
                        TextField("认证前缀", text: $profile.authPrefix)
                        Toggle("支持 LLM 图像参考输入", isOn: $profile.supportsImages)
                        if profile.contract == .syncMedia {
                            TextField("同步媒体 URL 路径", text: Binding(get: { profile.outputPath ?? "" }, set: { profile.outputPath = $0 }))
                        }
                        if profile.contract == .audioSpeech {
                            TextField("音频扩展名", text: Binding(get: { profile.outputExtension ?? "mp3" }, set: { profile.outputExtension = $0 }))
                        }
                        if !profile.contract.isText {
                            Text("节点输入映射 JSON").font(.system(size: 12, weight: .medium))
                            Text("参数语义：aspectRatio、resolution、duration、generateAudio、voice、speed、lyrics、instrumental。参考键：image、video、audio、firstFrame、lastFrame。")
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                            TextEditor(text: $mapping).font(.system(size: 11)).frame(height: 140)
                        }
                        Text("附加请求头 JSON（版本等公开字段）").font(.system(size: 11))
                        TextEditor(text: $headers).font(.system(size: 11)).frame(height: 65)
                        if profile.contract == .asyncMedia {
                            TextField("参考输入字段（可选）", text: Binding(get: { profile.referenceInputField ?? "" },
                                set: { profile.referenceInputField = $0.isEmpty ? nil : $0 }))
                            Text("填写接口接收 data URL 数组的字段名；请按服务文档配置。").font(.system(size: 11)).foregroundStyle(.secondary)
                            TextField("查询 URL（含 {id}）", text: $profile.asynchronous.queryURL)
                            TextField("提交任务 ID 路径", text: $profile.asynchronous.taskIDPath)
                            TextField("查询状态路径", text: $profile.asynchronous.statusPath)
                            TextField("媒体 URL 路径", text: $profile.asynchronous.outputPath)
                            TextField("成功状态（逗号分隔）", text: Binding(get: { profile.asynchronous.successValues.joined(separator: ",") }, set: { profile.asynchronous.successValues = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }))
                            TextField("失败状态（逗号分隔）", text: Binding(get: { profile.asynchronous.failureValues.joined(separator: ",") }, set: { profile.asynchronous.failureValues = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }))
                            Text("字段路径按点号分隔，例如 data.outputs.0.url。异步提交使用 model、prompt 和下方参数。")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        }
                        }
                    } else { TextField("提示词字段", text: $profile.cliPromptKey) }
                    if !profile.isCLI {
                        Section("自定义单价 / 仅用于本机预估") {
                            Picker("币种", selection: $currency) {
                                Text("CNY").tag("CNY"); Text("USD").tag("USD"); Text("EUR").tag("EUR")
                            }
                            TextField("每百万输入 Token", text: $inputPrice)
                            TextField("每百万输出 Token", text: $outputPrice)
                            TextField("每次请求", text: $requestPrice)
                            Text("留空表示不计价；填写 0 表示免费。修改仅影响后续请求，不追改历史明细。")
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }
                    Stepper("并发上限：\(profile.concurrency)", value: $profile.concurrency, in: 1...14)
                    TextField("请求超时（秒）", value: $profile.timeout, format: .number)
                    Toggle("启用", isOn: $profile.enabled)
                    if profile.managedRuntime == nil {
                        DisclosureGroup("默认参数 JSON") {
                            TextEditor(text: $parameters).font(.system(size: 11, design: .monospaced)).frame(height: 120)
                        }
                    }
                }.textFieldStyle(.roundedBorder)
            }
            if let error { Text(error).font(.system(size: 12)).foregroundStyle(.orange) }
            HStack {
                Text("保存配置不会发起模型请求。").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { keys.removeAll(); dismiss() }.disabled(busy)
                Button("保存") {
                    busy = true
                    Task {
                        defer { busy = false }
                        guard let raw = try? JSONValue.decode(jsonText: parameters).objectValue else {
                            error = "默认参数需要 JSON 对象。"; return
                        }
                        profile.parameters = raw
                        do {
                            if !profile.contract.isText {
                                profile.mapping = try JSONDecoder().decode(ModelInputMapping.self, from: Data(mapping.utf8))
                            }
                            profile.headers = try JSONDecoder().decode([String: String].self, from: Data(headers.utf8))
                        } catch { self.error = "输入映射或请求头 JSON 格式无效。"; return }
                        let rates = [inputPrice, outputPrice, requestPrice].map { $0.trimmingCharacters(in: .whitespaces) }
                        guard rates.allSatisfy({ $0.isEmpty || Double($0).map { $0.isFinite && $0 >= 0 } == true }) else {
                            error = "单价需填写非负数字，或留空。"; return
                        }
                        var pricing = ModelPricing(); pricing.currency = currency
                        pricing.inputPerMillion = Double(rates[0]); pricing.outputPerMillion = Double(rates[1])
                        pricing.perRequest = Double(rates[2])
                        profile.pricing = rates.allSatisfy(\.isEmpty) ? nil : pricing
                        let changes = models.credentialScopes(for: profile).compactMap { scope -> ModelAPIBatchEntry? in
                            guard let key = keys[scope], !key.isEmpty else { return nil }
                            return .init(profile: profile, scope: scope, key: key)
                        }
                        let saved = changes.isEmpty ? await models.saveProfile(profile, key: "")
                            : await models.saveAPIConfigurations(changes)
                        if saved { keys.removeAll(); dismiss() }
                        else { error = models.message }
                    }
                }.disabled(busy || !models.canWrite).accessibilityIdentifier("model-profile-save")
            }
        }.padding(24).frame(width: 640, height: 740).background(ModelCenterStyle.surface)
            .interactiveDismissDisabled(busy)
            .onDisappear { keys.removeAll() }
            .onAppear {
                currency = profile.pricing?.currency ?? "CNY"
                inputPrice = profile.pricing?.inputPerMillion.map { String($0) } ?? ""
                outputPrice = profile.pricing?.outputPerMillion.map { String($0) } ?? ""
                requestPrice = profile.pricing?.perRequest.map { String($0) } ?? ""
                parameters = (try? JSONValue.object(profile.parameters).encodedText()) ?? "{}"
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                var initial = profile.mapping ?? ModelInputMapping()
                if profile.mapping == nil && profile.contract == .audioSpeech { initial.promptField = "input"; initial.parameterFields = ["voice": "voice", "speed": "speed"] }
                mapping = (try? encoder.encode(initial)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                headers = (try? encoder.encode(profile.headers ?? [:])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            }
    }
}
