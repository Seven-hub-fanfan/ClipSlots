import SwiftUI
import ClipSlotsKit

struct ConnectionManagementSheet: View {
    @ObservedObject var store: SlotStoreObservable
    @Environment(\.dismiss) private var dismiss

    @State private var fromSlot: Int = 1
    @State private var toSlot: Int = 2
    @State private var showingExportScopeSheet = false
    @AppStorage("suppressExportConnectionsPanel") private var suppressExportConnectionsPanel = false

    var body: some View {
        // v2.9.18: 主 VStack 区块间距统一到 AppTheme.spacingLarge。
        VStack(alignment: .leading, spacing: AppTheme.spacingLarge) {
            header
            Divider()
            chainSummarySection
            addConnectionSection
            edgeListSection
            Divider()
            footer
        }
        // v2.9.18: 外层内边距统一到 AppTheme.sheetPadding（取代 18）。
        .padding(AppTheme.sheetPadding)
        .background(AppTheme.windowBackground)
        .tint(AppTheme.minimalControlInk)
        .accentColor(AppTheme.minimalControlInk)
        .buttonStyle(AppControlButtonStyle())
        .sheet(isPresented: $showingExportScopeSheet) {
            ConnectionExportScopeSheet(
                suppressNextTime: $suppressExportConnectionsPanel,
                onCancel: { showingExportScopeSheet = false },
                onExportCurrentGroup: {
                    showingExportScopeSheet = false
                    store.exportConnectionTemplate(scope: .currentGroup)
                },
                onExportCurrentPage: {
                    showingExportScopeSheet = false
                    store.exportConnectionTemplate(scope: .currentPage)
                },
                onExportAll: {
                    showingExportScopeSheet = false
                    store.exportConnectionTemplate(scope: .all)
                }
            )
            .frame(width: 420)
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("连接管理")
                    // v2.9.18: 标题统一到 AppTheme.Fonts.title（18pt）。
                    .font(AppTheme.Fonts.title)
                Text("使用稳定列表管理连接，主界面仅保留色点提醒。")
                    // v2.9.18: 精简冗余版本备注文案，说明字统一 AppTheme.Fonts.caption。
                    .font(AppTheme.Fonts.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("完成") { dismiss() }
                .buttonStyle(AppControlButtonStyle(role: .primary))
        }
    }

    private var chainSummarySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("当前链路")
                .font(.headline)
            let chains = store.connectionChainSummaries()
            if chains.isEmpty {
                Text("当前槽位组还没有连接")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius).fill(Color.secondary.opacity(0.08)))
            } else {
                ForEach(chains, id: \.self) { chain in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(SlotConnectionColor.color(for: store.currentConnectionMap.colorId(for: chain.first ?? 1)))
                            .frame(width: 8, height: 8)
                        Text(compactChainDescription(chain))
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text("串联 \(chain.count) 个")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius).fill(Color.secondary.opacity(0.08)))
                }
            }
        }
    }

    private var addConnectionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("新增连接")
                .font(.headline)
            HStack(spacing: 10) {
                Picker("从槽位", selection: $fromSlot) {
                    ForEach(1...10, id: \.self) { Text("\($0)").tag($0) }
                }
                .frame(width: 120)

                Image(systemName: "arrow.right")
                    .foregroundColor(.secondary)

                Picker("到槽位", selection: $toSlot) {
                    ForEach(1...10, id: \.self) { Text("\($0)").tag($0) }
                }
                .frame(width: 120)

                Button {
                    store.addManagedConnection(fromSlot: fromSlot, toSlot: toSlot)
                } label: {
                    Label("添加连接", systemImage: "plus")
                }
                .buttonStyle(AppControlButtonStyle(role: .primary))
                .disabled(fromSlot == toSlot)
            }
        }
    }

    private var edgeListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("连接列表")
                .font(.headline)
            if store.currentConnectionMap.edges.isEmpty {
                Text("暂无连接边")
                    .font(.callout)
                    .foregroundColor(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(store.currentConnectionMap.edges) { edge in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(SlotConnectionColor.color(for: edge.colorId))
                                    .frame(width: 8, height: 8)
                                Text("槽位 \(edge.fromSlot) → 槽位 \(edge.toSlot)")
                                    .font(.system(size: 13, weight: .medium))
                                Spacer()
                                Button(role: .destructive) {
                                    store.deleteManagedConnection(edge.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius).fill(Color.secondary.opacity(0.08)))
                        }
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("十槽位全串联") { store.applyBuiltInFullChainTemplate() }
            Button("导出模板") { showingExportScopeSheet = true }
            Button("导入模板") { store.importConnectionTemplate() }
            Spacer()
            Button("清除连接", role: .destructive) { store.confirmAndClearCurrentConnections() }
        }
        .buttonStyle(.bordered)
    }
}
