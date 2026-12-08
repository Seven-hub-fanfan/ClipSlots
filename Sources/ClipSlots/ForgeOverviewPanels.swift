import SwiftUI
import ClipSlotsKit
import Darwin

struct ForgeDashboardRankingConfiguration {
    let chart: Binding<ForgeDashboardChart>
    let days: Binding<Int>
    let height: CGFloat
}

struct ForgeModelRanking: View {
    let records: [ModelUsageRecord]
    var dashboard: ForgeDashboardRankingConfiguration? = nil
    private struct UsageRank: Identifiable {
        let id: String
        let name: String
        let count: Int
    }
    private var usageRanks: [UsageRank] {
        let groups = Dictionary(grouping: records, by: \.profileID)
        let rows: [UsageRank] = groups.values.compactMap { values in
            guard let first = values.first else { return nil }
            return UsageRank(id: first.profileID, name: first.modelName, count: values.count)
        }
        return rows.sorted { left, right in
            if left.count != right.count { return left.count > right.count }
            let order = left.name.localizedStandardCompare(right.name)
            return order == .orderedSame ? left.id < right.id : order == .orderedAscending
        }
    }

    var body: some View {
        if let dashboard {
            ForgeDashboardPanel(minHeight: dashboard.height) {
                ForgeDashboardChartPicker(choice: dashboard.chart)
            } actions: { EmptyView() } content: {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Spacer()
                        ForgeDashboardPeriodPicker(days: dashboard.days)
                    }
                    ScrollView {
                        rankingRows.frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                .padding(16)
                .frame(height: dashboard.height - ForgeDashboardStyle.railHeight - 2, alignment: .top)
            }
        } else {
            ModelCenterPanel("") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        AppLocalizedText("模型排行榜").font(.system(size: 16, weight: .semibold))
                    }
                    rankingRows
                    Spacer(minLength: 0)
                }.frame(minHeight: 226, alignment: .topLeading)
            }
        }
    }

    private var rankingRows: some View {
        let usage = usageRanks
        return VStack(alignment: .leading, spacing: 12) {
            if usage.isEmpty {
                empty("暂无模型调用", icon: "chart.bar.xaxis")
            } else {
                ForEach(Array(usage.prefix(5).enumerated()), id: \.element.id) { index, row in
                    rank(index, row.name, row.count.formatted(), progress: Double(row.count) / Double(max(usage.first?.count ?? 1, 1)))
                }
            }
        }
    }

    private func rank(_ index: Int, _ title: String, _ value: String, progress: Double) -> some View {
        HStack(spacing: 11) {
            Text(String(format: "%02d", index + 1)).font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(ModelCenterStyle.muted).frame(width: 22, alignment: .leading)
            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            meter(progress).frame(width: 60)
            Text(value).font(.system(size: 13, weight: .semibold, design: .monospaced))
                .frame(minWidth: 40, alignment: .trailing)
        }.padding(.vertical, 4)
    }
    private func meter(_ progress: Double) -> some View {
        GeometryReader { geometry in
            Capsule().fill(ModelCenterStyle.inset)
            Capsule().fill(ModelCenterStyle.ink.opacity(0.78))
                .frame(width: geometry.size.width * min(1, max(0, progress)))
        }.frame(height: 5).accessibilityHidden(true)
    }
    private func empty(_ title: String, icon: String) -> some View {
        Label(AppInterfaceStrings.text(title), systemImage: icon)
            .font(.system(size: 14)).foregroundStyle(ModelCenterStyle.muted)
            .frame(maxWidth: .infinity, minHeight: 112)
    }
}

struct ForgeStoragePanel: View {
    let width: CGFloat
    var dashboardHeight: CGFloat? = nil
    @State private var footprint: ForgeFootprint?
    @State private var highlighted: ForgeFootprint.Area?
    @State private var refreshing = false

    var body: some View {
        ForgeDiskCard(footprint: footprint, width: width, refreshing: refreshing,
                      highlighted: $highlighted, dashboardHeight: dashboardHeight) { Task { await refresh() } }
            .task { if footprint == nil { await refresh() } }
    }

    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let worker = Task.detached(priority: .utility) { ForgeFootprint.read() }
        let value = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        if !Task.isCancelled {
            highlighted = nil
            footprint = value
        }
    }
}

struct ForgeFootprint: Sendable {
    enum Area: String, CaseIterable, Identifiable, Sendable {
        case slots = "槽位磁盘", canvas = "画布磁盘", cinemap = "Cinemap 磁盘"
        var id: Self { self }
        var shortTitle: String {
            switch self { case .slots: return "Slots"; case .canvas: return "Canvas"; case .cinemap: return "Cinemap" }
        }
        var icon: String {
            switch self {
            case .slots: return "square.grid.3x3"
            case .canvas: return "square.on.square"
            case .cinemap: return "cube"
            }
        }
    }
    let resident: Int64?
    let disk: [Area: Int64]
    let slices: [ForgeDiskPie.Slice]

    init(resident: Int64?, disk: [Area: Int64]) {
        self.resident = resident
        self.disk = disk
        self.slices = ForgeDiskPie.slices(for: disk)
    }

    static func read(root: URL = ClipSlotsPaths.dataRoot) -> Self {
        let roots: [Area: [String]] = [.slots: ["slots", "special_slots", "imported_attachments"], .canvas: ["canvas"],
                                     .cinemap: ["cinemap-original"]]
        var disk: [Area: Int64] = [:]
        for (area, paths) in roots {
            var sum: Int64 = 0
            var measured = true
            for path in paths {
                guard let bytes = bytes(in: root.appendingPathComponent(path, isDirectory: true)) else {
                    measured = false; break
                }
                sum += bytes
            }
            if measured { disk[area] = sum }
        }
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return Self(resident: result == KERN_SUCCESS ? Int64(clamping: info.resident_size) : nil, disk: disk)
    }

    private static func bytes(in root: URL) -> Int64? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        do {
            if try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]).isSymbolicLink == true { return nil }
        } catch let error as NSError {
            return error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError ? 0 : nil
        }
        var failed = false
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                 errorHandler: { _, _ in failed = true; return false }) else { return nil }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            if Task.isCancelled { return nil }
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
            if values.isRegularFile == true { total += Int64(values.fileSize ?? 0) }
        }
        return failed ? nil : total
    }
}
