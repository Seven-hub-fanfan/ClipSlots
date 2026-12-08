import SwiftUI
import ClipSlotsKit

struct CanvasByteArtistModelLibrary: View {
    let kind: GenerationArtifactKind
    let selected: String
    let select: (GenerationCapability) -> Void
    @State private var rows: [ByteArtistWorkflowSummary] = []
    @State private var loading = true
    @State private var error: String?
    @State private var selectedID: String?

    var body: some View {
        let visible = rows.isEmpty ? ByteArtistCatalogStore.shared.cachedModelList(kind: kind) : rows
        CreativeModelPicker(options: visible.compactMap { row in
            guard let model = ByteArtistModelSelection(id: row.id) else { return nil }
            return CreativeModelOption(id: row.id, title: row.title, subtitle: model.modeTitle,
                details: [row.description, model.modelID].filter { !$0.isEmpty })
        }, selected: selected, loading: loading && visible.isEmpty,
        emptyMessage: "没有匹配的 BA 模型", issue: error,
        disabledIDs: Set(visible.filter { ByteArtistModelSelection(id: $0.id)?.unavailableReason != nil }.map(\.id)),
        preparingID: selectedID, onCancel: selectedID == nil ? nil : { selectedID = nil }) { id in
            if selectedID == nil { error = nil; selectedID = id }
        }
        .task {
            do { rows = try await ByteArtistCatalogStore.shared.modelList(kind: kind) }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            loading = false
        }
        .task(id: selectedID) {
            guard let id = selectedID else { return }
            do {
                let capability = try await ByteArtistCatalogStore.shared.selectModel(id: id)
                if !Task.isCancelled, selectedID == id { select(capability) }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled, selectedID == id { selectedID = nil }
        }
    }
}

struct CanvasByteArtistCloudLibrary: View {
    let environment: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var rows: [ByteArtistCloudCanvas] = []
    @State private var total = 0
    @State private var page = 1
    @State private var request = 0
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                AppLocalizedText("BA 云端画布").font(.headline)
                Spacer()
                Button(localized: "刷新") { page = 1; request += 1 }.disabled(loading)
            }
            AppLocalizedText("在浏览器打开账号中的 BA 画布。本地项目独立保存。")
                .font(.caption).foregroundStyle(.secondary)
            if loading { ProgressView().controlSize(.small) }
            if let error {
                Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                Button(localized: "环境检测", action: environment)
            } else if !loading && rows.isEmpty {
                AppLocalizedText("没有可打开的 BA 云端画布").foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(rows) { row in
                        Button {
                            openURL(row.url)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "rectangle.connected.to.line.below")
                                Text(row.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Image(systemName: "arrow.up.right")
                            }.padding(7)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(maxHeight: 260)
            if rows.count < total {
                Button(localized: "加载更多") { page += 1; request += 1 }.disabled(loading)
            }
        }
        .padding(14).frame(width: 320)
        .background(CanvasTheme.canvasChromeSurface)
        .task(id: request) {
            loading = true; error = nil
            do {
                let next = try await ByteArtistCatalogStore.shared.cloudCanvases(page: page)
                try Task.checkCancellation()
                if page == 1 { rows = next.rows }
                else {
                    let existing = Set(rows.map(\.id))
                    rows += next.rows.filter { !existing.contains($0.id) }
                }
                total = next.rows.isEmpty ? rows.count : next.total
            } catch {
                if !Task.isCancelled {
                    self.error = error.localizedDescription
                    if page > 1 { page -= 1 }
                    else { rows = []; total = 0 }
                }
            }
            if !Task.isCancelled { loading = false }
        }
    }
}
