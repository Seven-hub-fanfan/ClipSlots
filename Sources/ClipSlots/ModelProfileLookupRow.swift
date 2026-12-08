import SwiftUI
import ClipSlotsKit

/// Keeps the editor draft separate from the results of an explicit service lookup.
struct ModelProfileLookupRow: View {
    @Binding var profile: ModelProfile
    @ObservedObject var models: ModelWorkspaceStore
    let headers: String
    let keys: [ModelCredentialScope: String]
    let saving: Bool

    @State private var presented = false
    @State private var lookup: ModelListLookup?
    @State private var scope: ModelCredentialScope?
    @State private var search = ""
    @State private var results: [DiscoveredModel]?
    @State private var failure: String?
    @State private var request: Task<Void, Never>?

    private let rowHeight: CGFloat = 38
    private let rowSpacing: CGFloat = 3
    private var label: String { AppInterfaceStrings.text("获取模型列表") }
    private var scopes: [ModelCredentialScope] { models.credentialScopes(for: profile) }
    private var filtered: [DiscoveredModel] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return results?.filter {
            query.isEmpty || $0.id.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query)
        } ?? []
    }

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                TextField("", text: $profile.model)
                    .labelsHidden()
                    .accessibilityLabel(AppInterfaceStrings.text("模型标识"))
                    .accessibilityIdentifier("model-profile-id")
                Button {
                    if presented { presented = false; return }
                    presented = true
                    fetch(chooseScope: true)
                } label: {
                    Text(verbatim: label).fixedSize()
                }
                .disabled(saving)
                .accessibilityIdentifier("model-profile-fetch-list")
                .popover(isPresented: $presented, arrowEdge: .bottom) { popover }
            }
        } label: {
            Text(verbatim: AppInterfaceStrings.text("模型标识"))
        }
        .onChange(of: presented) { if !$0 { reset() } }
        .onChange(of: profile) { _ in invalidate() }
        .onChange(of: models.document.services) { _ in invalidate() }
        .onChange(of: models.document.credentialBindings) { _ in invalidate() }
        .onChange(of: headers) { _ in invalidate() }
        .onChange(of: keys) { _ in invalidate() }
        .onDisappear { request?.cancel() }
    }

    private var popover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: AppInterfaceStrings.text("服务模型")).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { fetch(chooseScope: false) } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 18, height: 18)
                }
                .disabled(request != nil)
                .help(label)
                .accessibilityLabel(label)
                .accessibilityIdentifier("model-profile-refresh-list")
            }
            if lookup?.requiresKey == true {
                Picker(selection: Binding(get: { scope }, set: {
                    guard scope != $0 else { return }
                    scope = $0
                    clearResults()
                })) {
                    if lookup?.sharedCredential != nil {
                        Text(verbatim: AppInterfaceStrings.text("共享服务密钥")).tag(nil as ModelCredentialScope?)
                    }
                    ForEach(scopes) {
                        Text(verbatim: AppInterfaceStrings.text($0.title)).tag(Optional($0))
                    }
                } label: {
                    Text(verbatim: AppInterfaceStrings.text("查询密钥"))
                }
            }
            if request != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: AppInterfaceStrings.text("正在获取模型列表…"))
                }
                .accessibilityIdentifier("model-profile-list-loading")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            } else if let failure {
                Text(verbatim: AppInterfaceStrings.text(failure))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("model-profile-list-error")
            } else if let results, !results.isEmpty {
                TextField(AppInterfaceStrings.text("搜索模型"), text: $search)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("model-profile-list-search")
                if filtered.isEmpty {
                    Text(verbatim: AppInterfaceStrings.text("没有匹配的模型")).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(spacing: rowSpacing) {
                            ForEach(filtered) { item in
                                Button {
                                    presented = false
                                    profile.model = item.id
                                } label: {
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(verbatim: item.title).lineLimit(1).truncationMode(.middle)
                                            if item.title != item.id {
                                                Text(verbatim: item.id).font(.system(size: 10))
                                                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                        if item.id == profile.model { Image(systemName: "checkmark") }
                                    }
                                    .frame(height: rowHeight).padding(.horizontal, 7).contentShape(Rectangle())
                                }
                                .buttonStyle(AppControlButtonStyle(role: .row, padded: false))
                                .accessibilityIdentifier("model-profile-list-item-\(item.id)")
                            }
                        }
                    }.frame(height: min(5 * rowHeight + 4 * rowSpacing,
                        CGFloat(filtered.count) * rowHeight + CGFloat(filtered.count - 1) * rowSpacing))
                }
            } else if results != nil {
                Text(verbatim: AppInterfaceStrings.text("服务未返回模型，可继续手填。")).foregroundStyle(.secondary)
            } else {
                Button { fetch(chooseScope: false) } label: { Text(verbatim: label) }
            }
        }
        .font(.system(size: 12))
        .padding(12)
        .frame(width: 340, alignment: .leading)
        .background(ModelCenterStyle.surface)
    }

    private func fetch(chooseScope: Bool) {
        clearResults()
        do {
            guard let publicHeaders = try? JSONDecoder().decode([String: String].self, from: Data(headers.utf8)) else {
                throw ModelWorkspaceError.invalid("附加请求头 JSON 格式无效。")
            }
            let plan = try ModelListLookup(draft: profile, services: models.document.services ?? [], headers: publicHeaders)
            lookup = plan
            let orderedScopes = scopes.sorted {
                if $0 == .canvasText { return $1 != .canvasText }
                if $1 == .canvasText { return false }
                return $0.rawValue < $1.rawValue
            }
            if chooseScope {
                scope = orderedScopes.first { !(keys[$0] ?? "").isEmpty }
                    ?? (plan.sharedCredential == nil ? orderedScopes.first {
                        plan.savedBinding(profileID: profile.id, scope: $0, document: models.document) != nil
                    } ?? orderedScopes.first : nil)
            }
            let id = profile.id
            let selectedScope = scope
            let inputKey = selectedScope.flatMap { keys[$0] }
            request = Task {
                defer { if !Task.isCancelled { request = nil } }
                do {
                    let fetched = try await models.fetchModelList(plan, profileID: id, scope: selectedScope, draftKey: inputKey)
                    try Task.checkCancellation()
                    results = fetched
                } catch {
                    guard !Task.isCancelled else { return }
                    failure = Self.message(error)
                }
            }
        } catch {
            lookup = nil
            failure = Self.message(error)
        }
    }

    private func clearResults() {
        request?.cancel(); request = nil
        results = nil; failure = nil; search = ""
    }
    private func reset() { clearResults(); lookup = nil }
    private func invalidate() {
        if presented { presented = false; reset() }
    }

    private static func message(_ error: Error) -> String {
        if let error = error as? ModelWorkspaceError {
            switch error {
            case .http(401), .http(403): return "密钥无效或没有模型列表权限，请检查后重试。"
            case .http(404), .http(405): return "服务未开放模型列表，可继续手填模型标识。"
            case .http(429): return "查询过于频繁，请稍后重试。"
            case .response: return "服务未返回有效的模型列表，可继续手填。"
            case .credential: return "请填写或选择可用的查询密钥。"
            default: return error.localizedDescription
            }
        }
        if (error as? URLError)?.code == .timedOut { return "获取模型列表超时，请重试。" }
        return "无法获取模型列表，请检查连接或密钥后重试。"
    }
}
