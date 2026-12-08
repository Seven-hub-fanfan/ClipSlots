import SwiftUI
import ClipSlotsKit

/// Conversation preferences only. Every connection and credential is edited
/// in the model center, using the same consumer identity as the running Agent.
struct AgentConfigView: View {
    @Environment(\.dismiss) private var dismiss
    var isWorkspace = false
    var openAdvanced = false
    var purpose: ModelPurpose = .agent
    @AppStorage(AgentPreferences.systemPromptKey) private var systemPrompt = AgentConfig.defaultSystemPrompt
    @AppStorage(AgentPreferences.thinkingModeKey) private var thinkingRaw = AgentThinkingMode.serverDefault.rawValue
    @AppStorage(AgentPreferences.reasoningEffortKey) private var reasoningEffort = ""
    @AppStorage(TikaBackendPreferences.tikaSystemPromptKey) private var tikaSystemPrompt = ""
    @AppStorage(AgentGatewayPreferences.systemPromptKey) private var gatewaySystemPrompt = AgentConfig.defaultSystemPrompt
    @AppStorage(AgentGatewayPreferences.thinkingModeKey) private var gatewayThinkingRaw = AgentThinkingMode.serverDefault.rawValue
    private var scope: AgentBackendScope { isWorkspace ? .workspace : .sidebar }
    private var kind: AgentBackendKind { AgentBackendCoordinator.kind(for: scope, purpose: purpose) }
    private var prompt: Binding<String> {
        kind == .gateway ? $gatewaySystemPrompt : kind == .tika ? $tikaSystemPrompt : $systemPrompt
    }
    private var profile: ModelProfile? {
        kind == .gateway ? ModelConfigurationBridge.gatewayProfile(purpose) : ModelConfigurationBridge.profile(purpose)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                AppLocalizedText("Agent 偏好").font(.system(size: 18, weight: .semibold))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).localizedAccessibilityLabel("关闭 Agent 偏好")
            }.padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        AppLocalizedText("模型与连接").font(.system(size: 12, weight: .medium))
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(kind == .tika ? "Tika CLI" : profile?.name ?? "尚未配置")
                                    .font(.system(size: 13, weight: .medium))
                                AppLocalizedText(purpose == .canvasAgent ? "侧边 Agent · 独立认证" : "Agent · 独立认证")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(localized: "前往模型配置") { dismiss(); ModelConfigurationBridge.openCenter() }
                                .accessibilityIdentifier("agent-open-model-center")
                        }.padding(14).background(TapSkin.tone(0xf3f2f0, 0x262524), in: RoundedRectangle(cornerRadius: 8))
                    }
                    if kind != .tika {
                        VStack(alignment: .leading, spacing: 10) {
                            AppLocalizedText("思考模式").font(.system(size: 12, weight: .medium))
                            Picker(localized: "思考模式", selection: kind == .gateway ? $gatewayThinkingRaw : $thinkingRaw) {
                                ForEach(AgentThinkingMode.allCases, id: \.rawValue) { mode in
                                    AppLocalizedText(mode.displayName).tag(mode.rawValue)
                                }
                            }.labelsHidden().pickerStyle(.segmented)
                            if kind == .deepseek {
                                Picker(localized: "推理强度", selection: $reasoningEffort) {
                                    AppLocalizedText("跟随模型").tag("")
                                    Text("low").tag("low"); Text("high").tag("high"); Text("max").tag("max")
                                }.disabled(thinkingRaw == AgentThinkingMode.disabled.rawValue)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            AppLocalizedText(kind == .tika ? "补充提示词" : "系统提示词").font(.system(size: 12, weight: .medium))
                            Spacer()
                            Button(localized: "恢复默认") { prompt.wrappedValue = kind == .tika ? "" : AgentConfig.defaultSystemPrompt }
                                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        TextEditor(text: prompt).font(.system(size: 12)).frame(minHeight: 190)
                            .padding(8).background(AppTheme.searchFieldBackground)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.subtleBorder, lineWidth: 1))
                        if purpose == .canvasAgent {
                            AppLocalizedText("画布任务使用专用系统指令，以保留节点与工具边界。")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }.padding(20)
            }
            Divider()
            HStack { AppLocalizedText("偏好自动保存").font(.system(size: 11)).foregroundStyle(.secondary); Spacer(); Button(localized: "完成") { dismiss() } }
                .padding(16)
        }.frame(width: 460, height: 580).background(AppTheme.windowBackground)
            .onChange(of: gatewaySystemPrompt) { _ in AgentBackendCoordinator.broadcastChange(for: scope) }
            .onChange(of: gatewayThinkingRaw) { _ in AgentBackendCoordinator.broadcastChange(for: scope) }
            .onChange(of: tikaSystemPrompt) { _ in AgentBackendCoordinator.broadcastChange(for: scope) }
    }
}
