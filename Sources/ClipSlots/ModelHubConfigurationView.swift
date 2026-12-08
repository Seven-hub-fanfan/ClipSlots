import SwiftUI
import ClipSlotsKit

struct ModelHubConfigurationView: View {
    @ObservedObject var models: ModelWorkspaceStore
    let section: ForgeConfigSection
    var editProfile: (ModelProfile) -> Void
    @State private var search = ""
    @State private var kind = ""
    @State private var detail: TapNowModelCatalog.Entry?
    @State private var serviceDraft: ModelServiceConnection?
    @State private var showBatch = false
    @State private var showEnvironment = false
    @State private var removal: ModelProfile?
    private var entries: [TapNowModelCatalog.Entry] {
        (models.catalog?.entries ?? []).filter {
            (kind.isEmpty || $0.kind.rawValue == kind) &&
                (search.isEmpty || ($0.presentationName + $0.presentationModel + $0.presentationProvider).localizedCaseInsensitiveContains(search))
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Spacer(minLength: 0)
                Button("批量配置") { showBatch = true }.buttonStyle(ForgeActionStyle())
                    .accessibilityIdentifier("model-hub-batch")
                Button { editProfile(ModelProfile()) } label: { Label("新增 API", systemImage: "plus") }
                    .buttonStyle(ForgeActionStyle(prominent: true))
                    .accessibilityIdentifier("forge-add-api")
            }
            VStack(alignment: .leading, spacing: 16) {
                switch section {
                case .defaults: quickSwitch
                case .profiles: connected
                case .credentials: routes
                case .catalog: catalog
                case .services: services
                }
            }
        }
        .sheet(isPresented: $showBatch) { ModelAPIBatchEditor(models: models) }
        .sheet(isPresented: $showEnvironment) { EnvironmentSetupView() }
        .sheet(item: $serviceDraft) { ModelServiceEditor(service: $0, models: models) }
        .sheet(item: $detail) { item in
            VStack(alignment: .leading, spacing: 16) {
                Text(item.presentationName).font(.system(size: 20, weight: .medium))
                Text("\(item.kind.title) · \(item.presentationModel) · \(item.presentationProvider)")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Text(item.presentationDescription).font(.system(size: 12))
                ScrollView {
                    Text((try? item.presentationConfig.encodedText()) ?? "")
                        .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.padding(12).background(ModelCenterStyle.inset, in: RoundedRectangle(cornerRadius: 6))
                HStack {
                    Spacer(); Button("关闭") { detail = nil }
                    Button("接入此模型") { detail = nil; editProfile(item.draft()) }
                }
            }.padding(24).frame(width: 620, height: 620).background(ModelCenterStyle.surface)
        }
        .alert("移除模型配置？", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })) {
            Button("取消", role: .cancel) { removal = nil }
            Button("移除", role: .destructive) { if let profile = removal { Task { await models.removeProfile(profile.id) } }; removal = nil }
        } message: { Text("默认用途或未完成任务引用的配置无法移除。") }
    }
    private var toolbar: some View {
        HStack {
            Button("新增网关") {
                var p = ModelProfile(); p.name = "Agent Gateway"; p.managedRuntime = .gateway
                p.endpoint = ""; p.model = AgentGatewayPreferences.defaultModel; editProfile(p)
            }.buttonStyle(ForgeActionStyle())
            Spacer()
        }
    }
    private var connected: some View {
        VStack(alignment: .leading, spacing: 16) {
            toolbar
            ForEach(["API 模型", "Agent 网关", "原生媒体服务"], id: \.self) { title in
                let profiles = models.document.profiles.filter {
                    !$0.isCLI && (title == "API 模型" ? $0.managedRuntime == nil
                        : title == "Agent 网关" ? $0.managedRuntime == .gateway : $0.managedRuntime == .cloud)
                }
                if !profiles.isEmpty {
                    ModelCenterPanel(title) {
                        LazyVStack(spacing: 0) {
                            HStack {
                                Text("名称 / 模型").frame(maxWidth: .infinity, alignment: .leading)
                                Text("类型").frame(width: 54)
                                Text("独立密钥").frame(width: 106)
                                Text("操作").frame(width: 82)
                            }.font(ModelCenterStyle.caption).foregroundStyle(.secondary).padding(.bottom, 10)
                            Divider()
                            ForEach(profiles) { profile in profileRow(profile); Divider().opacity(0.6) }
                        }
                    }
                }
            }
        }
    }
    private var quickSwitch: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 288), spacing: 14)], spacing: 14) {
            quickCard(.canvasText, title: "画布文本", icon: "text.alignleft")
            quickCard(.canvasImage, title: "画布图像", icon: "photo")
            quickCard(.canvasVideo, title: "画布视频", icon: "video")
            quickCard(.canvasSpeech, title: "画布语音", icon: "waveform")
            quickCard(.canvasMusic, title: "画布音乐", icon: "music.note")
            quickCard(.canvasSound, title: "画布音效", icon: "speaker.wave.2")
            quickCard(.canvasAgent, title: ModelPurpose.canvasAgent.title, icon: "sparkle")
        }
    }
    private func quickCard(_ purpose: ModelPurpose, title: String, icon: String) -> some View {
        let stored = models.document.defaults[purpose.rawValue] ?? ""
        let profiles = models.profiles.filter { models.supports($0, purpose: purpose) }
        let resolved = models.defaultProfile(purpose)
        return ModelCenterPanel("") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 9) {
                    Image(systemName: icon).font(.system(size: 14, weight: .medium))
                        .frame(width: 32, height: 32).background(ModelCenterStyle.inset, in: RoundedRectangle(cornerRadius: 7))
                    AppLocalizedText(title).font(.system(size: 15, weight: .semibold))
                    Spacer(minLength: 0)
                    if let resolved {
                        let status = models.credentialStatus(resolved, scope: .init(purpose: purpose))
                        Text(stored.isEmpty ? "继承默认" : status)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(status == "已绑定" ? ModelCenterStyle.success : ModelCenterStyle.muted)
                    }
                }
                HStack(spacing: 8) {
                    Picker(title, selection: Binding(get: { stored }, set: { id in
                        Task { await models.setDefault(purpose, id: id) }
                    })) {
                        Text(resolved != nil && stored.isEmpty ? resolved?.name ?? "未设置" : "未设置").tag("")
                        if !stored.isEmpty, !profiles.contains(where: { $0.id == stored }) { Text("原配置不可用").tag(stored) }
                        ForEach(profiles) { Text($0.name).tag($0.id) }
                    }.labelsHidden().disabled(!models.canWrite || (profiles.isEmpty && stored.isEmpty))
                        .accessibilityIdentifier("forge-switch-\(purpose.rawValue)")
                    if let profile = resolved {
                        Button("编辑") { editProfile(profile) }.buttonStyle(ForgeActionStyle())
                    } else if profiles.isEmpty {
                        Button("添加") {
                            var draft = ModelProfile(); draft.kind = purpose.kind
                            switch purpose.kind {
                            case .llm: break
                            case .image: draft.contract = .imageGenerations
                            case .audio: draft.contract = purpose == .canvasSpeech ? .audioSpeech : .syncMedia
                            case .video: draft.contract = .asyncMedia
                            }
                            editProfile(draft)
                        }.buttonStyle(ForgeActionStyle())
                    }
                }.frame(height: 32)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func profileRow(_ profile: ModelProfile) -> some View {
        let scopes = models.credentialScopes(for: profile)
        let bound = scopes.filter { models.credentialStatus(profile, scope: $0) == "已绑定" }.count
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(profile.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(profile.model).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(profile.id == "cloud-tripo" ? "3D" : profile.id == "cloud-worldLabs" ? "世界" : profile.kind.title)
                .font(.system(size: 11)).frame(width: 54)
            Text(!profile.enabled ? "已停用" : "\(bound) / \(scopes.count) 已绑定")
                .font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 106)
            HStack(spacing: 10) {
                Button("编辑") { editProfile(profile) }.buttonStyle(.plain)
                Menu {
                    if profile.managedRuntime != .cloud {
                        Button("复制配置") {
                            var p = profile; p.id = UUID().uuidString; p.name += " 副本"
                            p.credentialAccount = nil; p.credentialService = nil; p.credentialMigrationSource = nil
                            p.legacyKeyAccount = nil; editProfile(p)
                        }
                        Button("移除", role: .destructive) { removal = profile }
                    } else {
                        Button("配置密钥与单价") { editProfile(profile) }
                    }
                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).frame(width: 22)
            }.font(.system(size: 11)).frame(width: 82)
        }.padding(.vertical, 13).accessibilityIdentifier("model-profile-\(profile.id)")
    }
    private var routes: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("用途与独立密钥").font(.system(size: 20, weight: .medium))
                Spacer(); Button("批量配置") { showBatch = true }
            }
            ModelCenterPanel("默认 API 模型") {
                VStack(spacing: 0) {
                    ForEach(ModelPurpose.allCases.filter { $0 != .questions }) { purpose in
                        HStack(spacing: 12) {
                            Text(purpose.title).font(.system(size: 12)).frame(width: 130, alignment: .leading)
                            Picker(purpose.title, selection: Binding(get: { models.document.defaults[purpose.rawValue] ?? "" },
                                set: { id in Task { await models.setDefault(purpose, id: id) } })) {
                                Text("未设置").tag("")
                                ForEach(models.profiles.filter { models.supports($0, purpose: purpose) }) { Text($0.name).tag($0.id) }
                            }.labelsHidden().frame(maxWidth: .infinity)
                            if let p = models.document.profiles.first(where: { $0.id == models.document.defaults[purpose.rawValue] }) {
                                Text(models.credentialStatus(p, scope: .init(purpose: purpose))).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 92)
                                Button("设置密钥") { editProfile(p) }.font(.system(size: 11))
                            } else {
                                Text("先选择模型").font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 164)
                            }
                        }.padding(.vertical, 12).accessibilityIdentifier("model-route-\(purpose.rawValue)")
                        Divider().opacity(0.6)
                    }
                }.disabled(!models.canWrite)
            }
            ModelCenterBackendSettings(models: models, editProfile: editProfile)
        }
    }
    private var catalog: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("模型目录").font(.system(size: 20, weight: .medium))
                Text("\(entries.count) 个").font(ModelCenterStyle.caption).foregroundStyle(.secondary)
                Spacer()
                TextField("搜索模型名称或标识", text: $search).textFieldStyle(.roundedBorder).frame(width: 240)
                    .accessibilityIdentifier("model-hub-search")
                Picker("类型", selection: $kind) {
                    Text("全部类型").tag("")
                    ForEach(ModelKind.allCases) { Text($0.title).tag($0.rawValue) }
                }.labelsHidden().frame(width: 100)
            }
            LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(entries) { item in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.presentationName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                Text(item.presentationModel).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Text(item.kind.title).font(.system(size: 11)).frame(width: 42)
                            Text(item.presentationProvider).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 96)
                            Text(models.document.profiles.contains { $0.catalogID == item.id } ? "已接入" : item.statusTitle)
                                .font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 72)
                            Button("详情") { detail = item }.buttonStyle(.plain).font(.system(size: 11))
                            Button("接入") { editProfile(item.draft()) }.font(.system(size: 11))
                        }.padding(.horizontal, 12).padding(.vertical, 10).accessibilityIdentifier("catalog-\(item.model)")
                        Divider().opacity(0.6)
                    }
                } header: {
                    HStack {
                        Text("模型 / 标识").frame(maxWidth: .infinity, alignment: .leading)
                        Text("类型").frame(width: 42); Text("服务").frame(width: 96)
                        Text("状态").frame(width: 72); Text("操作").frame(width: 94)
                    }.font(ModelCenterStyle.caption).foregroundStyle(.secondary).padding(12).background(ModelCenterStyle.sidebar)
                }
            }.background(ModelCenterStyle.surface)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(ModelCenterStyle.border))
        }
    }
    private var services: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("服务与 CLI").font(.system(size: 20, weight: .medium))
                Spacer()
                Button("新增服务连接") { serviceDraft = ModelServiceConnection() }
                    .accessibilityIdentifier("model-hub-new-service")
            }
            ForEach(models.document.services ?? []) { service in
                ModelCenterPanel(service.name) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(service.baseURL).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                                Text("\(models.document.profiles.filter { $0.serviceID == service.id }.count) 个模型 · 并发 \(service.concurrency) · \(service.enabled ? "启用" : "停用")")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("只读发现") { Task { await models.discoverService(service) } }
                                .disabled(models.discoveringServiceID != nil || service.discoveryURL.isEmpty)
                            Button("编辑") { serviceDraft = service }
                            Button("移除") { Task { await models.removeService(service.id) } }
                        }
                        if let discovered = models.discoveredModels[service.id] {
                            DisclosureGroup("发现 \(discovered.count) 个上游模型") {
                                ForEach(discovered) { model in
                                    HStack {
                                        Text(model.title).font(.system(size: 11))
                                        Spacer()
                                        Button("接入") {
                                            var p = ModelProfile(); p.name = model.title; p.model = model.id
                                            p.serviceID = service.id; p.endpoint = "chat/completions"; editProfile(p)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            ModelCenterPanel("本机 CLI") {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach([LocalTool.crate, .ba, .tika], id: \.rawValue) { tool in
                        HStack {
                            Label(tool.title, systemImage: "terminal").font(.system(size: 12)).frame(width: 130, alignment: .leading)
                            Text(LocalToolchain().resolve(tool) == nil ? "未安装" : "已安装").font(.system(size: 11)).foregroundStyle(.secondary)
                            Spacer()
                            if tool != .tika {
                                Button("发现能力") { Task { await models.discoverCLI(tool == .crate ? .crate : .byteartist) } }.disabled(models.discoveringCLI)
                            }
                            Button("环境配置") { showEnvironment = true }
                        }
                    }
                    ForEach(models.cliCapabilities, id: \.id) { capability in
                        HStack {
                            Text(capability.title).font(.system(size: 12)); Spacer()
                            Button("加入模型") { Task { await models.importCapability(capability) } }
                        }
                    }
                    ForEach(models.document.profiles.filter(\.isCLI)) { profile in
                        HStack {
                            Text(profile.name).font(.system(size: 12)); Spacer()
                            Button("编辑") { editProfile(profile) }
                            Button("移除") { removal = profile }
                        }
                    }
                        Text("CLI 使用各产品的本机登录态；ClipFlow 不导入或显示其登录令牌。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct ModelServiceEditor: View {
    @State var service: ModelServiceConnection
    @ObservedObject var models: ModelWorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("服务连接").font(.system(size: 20, weight: .medium))
            Form {
                TextField("名称", text: $service.name)
                TextField("基础地址", text: $service.baseURL)
                Toggle("需要认证", isOn: $service.requiresKey)
                if service.requiresKey {
                    SecureField("发现专用密钥（留空保留）", text: $key)
                    TextField("认证请求头", text: $service.authHeader)
                    TextField("认证前缀", text: $service.authPrefix)
                }
                TextField("只读发现地址 / 路径", text: $service.discoveryURL)
                TextField("模型数组路径", text: $service.discoveryPath)
                Stepper("共享并发：\(service.concurrency)", value: $service.concurrency, in: 1...14)
                TextField("超时 / 秒", value: $service.timeout, format: .number)
                Toggle("启用", isOn: $service.enabled)
            }.textFieldStyle(.roundedBorder)
            if let error { Text(error).font(.system(size: 11)).foregroundStyle(.orange) }
            Text("发现密钥保存于钥匙串，仅用于 GET 模型发现；各用途的生成密钥另行独立配置。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { key = ""; dismiss() }.disabled(busy)
                Button("保存") {
                    busy = true
                    Task {
                        defer { busy = false }
                        if await models.saveService(service, key: key) { key = ""; dismiss() } else { error = models.message }
                    }
                }.disabled(busy || !models.canWrite)
            }
        }.padding(24).frame(width: 580, height: 530).background(ModelCenterStyle.surface)
            .interactiveDismissDisabled(busy).onDisappear { key = "" }
    }
}

private struct ModelCenterBackendSettings: View {
    @ObservedObject var models: ModelWorkspaceStore
    let editProfile: (ModelProfile) -> Void
    @AppStorage(TikaBackendPreferences.tikaCLIPathKey) private var tikaPath = "tikacli"
    @AppStorage(TikaBackendPreferences.tikaAgentIdKey) private var tikaID = ""
    @State private var revision = 0
    var body: some View {
        ModelCenterPanel("Agent 运行方式") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach([ModelPurpose.agent, .canvasAgent]) { purpose in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(purpose.title).font(.system(size: 12)).frame(width: 130, alignment: .leading)
                            Picker("运行方式", selection: Binding(get: {
                                _ = revision
                                return AgentBackendCoordinator.kind(for: .sidebar, purpose: purpose)
                            }, set: {
                                AgentBackendCoordinator.setKind($0, purpose: purpose); revision += 1
                            })) {
                                Text("直接 API").tag(AgentBackendKind.deepseek)
                                Text("Tika CLI").tag(AgentBackendKind.tika)
                                Text("自建网关").tag(AgentBackendKind.gateway)
                            }.labelsHidden().frame(maxWidth: 260)
                            Spacer()
                        }
                        if AgentBackendCoordinator.kind(for: .sidebar, purpose: purpose) == .gateway {
                            HStack {
                                Picker("网关模型", selection: Binding(get: {
                                    models.document.defaults[ModelSpecialProfiles.gatewayDefault(purpose)] ?? ""
                                }, set: { id in Task { await models.setGatewayDefault(purpose, id: id) } })) {
                                    Text("未设置").tag("")
                                    ForEach(models.document.profiles.filter { $0.managedRuntime == .gateway && $0.enabled }) {
                                        Text($0.name).tag($0.id)
                                    }
                                }
                                if let profile = models.document.profiles.first(where: {
                                    $0.id == models.document.defaults[ModelSpecialProfiles.gatewayDefault(purpose)]
                                }) {
                                    Text(models.credentialStatus(profile, scope: .init(purpose: purpose))).font(.system(size: 10)).foregroundStyle(.secondary)
                                    Button("配置") { editProfile(profile) }
                                }
                            }
                        }
                    }
                }
                Divider()
                Text("Tika 本机连接").font(.system(size: 12, weight: .medium))
                TextField("CLI 路径", text: $tikaPath)
                TextField("Agent ID（留空使用 CLI 默认值）", text: $tikaID)
                Text("使用本机 Tika 登录态；API 与网关密钥均在模型配置中管理。").font(.system(size: 11)).foregroundStyle(.secondary)
            }.textFieldStyle(.roundedBorder)
        }
        .onChange(of: tikaPath) { _ in AgentBackendCoordinator.broadcastChange() }
        .onChange(of: tikaID) { _ in AgentBackendCoordinator.broadcastChange() }
    }
}
