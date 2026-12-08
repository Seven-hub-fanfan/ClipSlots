import SwiftUI
import ClipSlotsKit

/// Hover and keyboard selection redraw only the result panel, not the slot grid.
final class SearchResultSelection: ObservableObject {
    @Published var id: String?
}

// MARK: - Global Search Results View (v2.5.3)

struct GlobalSearchResultsView: View {
    let results: [SlotGlobalSearchResult]
    var isRunning = false
    var isComplete = true
    var matchedCount = 0
    var resultsRevision = 0
    let currentPageId: String
    let currentGroupId: String
    var onJump: (SlotGlobalSearchResult) -> Void
    @Binding var sortRule: SlotSearchSortRule
    @ObservedObject var selectionModel: SearchResultSelection
    private var selectedResultId: String? {
        get { selectionModel.id }
        nonmutating set { selectionModel.id = newValue }
    }
    var loadPreview: (SlotGlobalSearchResult) async -> SlotContent = { $0.content }

    @State private var compact = false
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    private var interfaceLanguage: AppInterfaceLanguage { AppInterfaceLanguage.resolve(languageRaw) }
    // v2.10.48: 悬停防抖 work item——扫视 / 滚动搜索结果列表时，抑制右侧预览随每一行掠过而
    // 疯狂重新解码切换，消除「预览图狂闪」。停留 ~80ms 后才真正切换选中项。
    @State private var hoverDebounce: DispatchWorkItem?
    @State private var mountedCount = 128
    private var resultHeight: CGFloat { min(288, max(compact ? 108 : 224, CGFloat(results.count) * 54)) }

    private var previewResult: SlotGlobalSearchResult? {
        if let id = selectedResultId,
           let selected = results.first(where: { $0.id == id }) {
            return selected
        }
        return results.first
    }

    // v2.10.48: 搜索词变化时用它作为动画驱动键——列表按结果集身份做淡入淡出过渡，
    // 而不是硬切跳变。
    //
    // v2.10.87 (perf): 原实现是 `results.map(\.id)`，返回 `[String]`。它是计算属性，因此本视图
    // **每次** body 求值都会重跑一遍：新建一个 N 元数组 + N 次 String 引用计数操作。而 body 求值远不止
    // 「换搜索词」这一种诱因——hover 某一行、切换选中项、改排序规则、父视图重算都会走一遍。全局搜索
    // 命中几百条时，就是每帧几百次无谓分配，正好落在「输入搜索词」这个最需要跟手的路径上。
    //
    // 改为把全部 id 折进一个 Hasher 得到 Int：语义等价（结果集的增删改序都会改变哈希，仍能正确驱动
    // 过渡），但零堆分配、无引用计数。Hasher 每进程随机种子，同一进程内多次 body 求值间的比较依然
    // 有效（SwiftUI 只在同进程内比较新旧值）。
    private var resultsSignature: Int {
        resultsRevision
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            if results.isEmpty {
                emptyView
                    .transition(.opacity)
            } else {
                HStack(alignment: .top, spacing: 16) {
                    resultList
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !compact {
                        previewPanel
                            .frame(width: 244)
                    }
                }
                .transition(.opacity)
            }
        }
        // v2.10.48: 搜索结果集变化（换搜索词 / 排序）时做柔性过渡，避免列表与预览硬切跳变。
        .animation(Anim.status, value: resultsSignature)
        .onChange(of: resultsRevision) { _ in
            mountedCount = 128
            hoverDebounce?.cancel()
            if let selectedResultId, !results.contains(where: { $0.id == selectedResultId }) {
                self.selectedResultId = nil
            }
        }
        .onDisappear { hoverDebounce?.cancel() }
        .background {
            GeometryReader { proxy in
                Color.clear.onAppear { compact = proxy.size.width < 570 }
                    .onChange(of: proxy.size.width) { compact = $0 < 570 }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(AppTheme.elevatedBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundColor(.secondary)

            AppLocalizedText(isRunning ? (matchedCount > 0 ? "已找到 %ld 个，继续搜索…" : "正在搜索…")
                 : !isComplete ? "搜索尚未完成，请重试"
                 : results.isEmpty ? "全局未找到匹配槽位"
                : "%ld 个结果", isRunning ? matchedCount : results.count)
                .font(.caption.weight(.medium))
                .foregroundColor(.secondary)
                #if DEBUG
                .accessibilityIdentifier("global-search-count-\(results.count)")
                #endif

            Spacer()

            if !results.isEmpty {
                Menu {
                    ForEach(SlotSearchSortRule.allCases) { rule in
                        Button { sortRule = rule } label: {
                            Label(localized: rule.title, systemImage: sortRule == rule ? "checkmark" : "arrow.up.arrow.down")
                        }
                    }
                } label: {
                    Label(localized: sortRule.title, systemImage: "arrow.up.arrow.down")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 9).frame(height: 28)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityIdentifier("global-search-sort")
                .localizedHelp("结果排序方式")
            }
        }
    }

    // MARK: - Empty

    private var emptyView: some View {
        HStack(spacing: 8) {
            if isRunning { ProgressView().controlSize(.small) }
            else { DotMatrixIcon(glyph: .search, size: 22).foregroundColor(.secondary) }
            AppLocalizedText(isRunning ? "正在查找匹配槽位"
                 : isComplete ? "没有匹配的全局结果" : "搜索未完成，未确认全部结果")
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
        }
        .padding(.vertical, 8)
    }

    // MARK: - Result List (Left)

    private var resultList: some View {
        ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(spacing: 6) {
                ForEach(results.prefix(mountedCount)) { result in
                    resultRow(result).id(result.id)
                }
                if mountedCount < results.count {
                    ProgressView().controlSize(.small)
                        .onAppear { mountedCount = min(results.count, mountedCount + 128) }
                }
            }
            .padding(.trailing, 4)
        }
        .frame(height: resultHeight)
        .onChange(of: selectedResultId) { id in
            guard let id, let index = results.firstIndex(where: { $0.id == id }) else { return }
            if index >= mountedCount { mountedCount = min(results.count, index + 128) }
            DispatchQueue.main.async { proxy.scrollTo(id) }
        }
        }
    }

    private func resultRow(_ result: SlotGlobalSearchResult) -> some View {
        let isCurrent = result.pageId == currentPageId && result.groupId == currentGroupId
        let isSelected = (selectedResultId ?? results.first?.id) == result.id

        return Button {
            hoverDebounce?.cancel()
            selectedResultId = result.id
            onJump(result)
        } label: {
        HStack(spacing: 10) {
            // Slot badge
            Text("\(result.slot)")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.secondary)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.06)))

            // Info
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if isCurrent {
                        AppLocalizedText("当前")
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                            .foregroundColor(.secondary)
                    }

                    Text(result.interfaceDisplayTitle(language: interfaceLanguage))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }

                Text(result.interfaceDisplaySubtitle(language: interfaceLanguage))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()
            Image(systemName: "arrow.up.right")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.secondary.opacity(isSelected ? 1 : 0.35))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.primary.opacity(0.065) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(
                    isSelected
                    ? Color.primary.opacity(0.12)
                    : Color.clear,
                    lineWidth: 1
                )
        )
        .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("global-search-result-\(result.id)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .onHover { hovering in
            // v2.10.48: 悬停防抖。滚动 / 扫视时鼠标会连续掠过多行，若每次进入都立刻改
            // selectedResultId，右侧预览会随之疯狂重解码闪烁。改为进入后延迟 ~80ms 再切换，
            // 若期间已离开或掠到别的行则取消，只有真正「停留」才更新预览。
            hoverDebounce?.cancel()
            guard hovering else { return }
            let target = result.id
            let work = DispatchWorkItem {
                selectedResultId = target
            }
            hoverDebounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
        }
        .localizedHelp("点击跳转到该槽位")
        .transition(.opacity)
    }

    // MARK: - Preview Panel (Right)

    private var previewPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let result = previewResult {
                Text(result.interfaceDisplayTitle(language: interfaceLanguage))
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)

                Text(result.interfaceDisplaySubtitle(language: interfaceLanguage))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)

                previewContent(for: result)

                actionButtons(for: result)
            } else {
                Spacer(minLength: 0)
                AppLocalizedText("暂无预览")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .frame(height: resultHeight, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }

    // MARK: - Preview Content (v2.5.3: real thumbnail support)

    @ViewBuilder
    private func previewContent(for result: SlotGlobalSearchResult) -> some View {
        // Try real image preview first (v2.8.0 perf H4: the image branch now loads
        // any on-disk image asynchronously instead of decoding it on the main thread
        // inside the view body).
        if hasImagePreview(for: result) {
            SearchResultHydratedPreview(result: result, load: loadPreview)
                // v2.9.18: 预览图最大高度由 120 放大到 160，提升缩略图可读性。
                .frame(maxWidth: .infinity, maxHeight: 160)
                .background(Color.black.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if let webURL = result.content.detectedWebURL {
            VStack(spacing: 6) {
                Image(systemName: "link")
                    .font(.system(size: 28))
                    .foregroundColor(.secondary)
                Text(webURL.host ?? webURL.absoluteString)
                    .font(.caption2)
                    .lineLimit(1)
                    .foregroundColor(.secondary)
                Text(webURL.absoluteString)
                    .font(.caption2)
                    .lineLimit(2)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 90)
        } else if let fileURL = result.content.primaryFileURL {
            VStack(spacing: 6) {
                Image(systemName: result.previewIconName)
                    .font(.system(size: 30))
                    .foregroundColor(.secondary)
                Text(fileURL.lastPathComponent)
                    .font(.caption2)
                    .lineLimit(2)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 90)
        } else {
            Text(result.content.preview)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(6)
                .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
        }
    }

    // MARK: - Preview Image Helper

    /// Whether this result should render an image preview. Cheap and synchronous:
    /// `hasImage` only inspects item type strings and the file branch only checks
    /// existence, never decodes. The actual pixel load happens asynchronously in
    /// `SearchResultPreviewImage`.
    private func hasImagePreview(for result: SlotGlobalSearchResult) -> Bool {
        // ATT-2 (v2.10.32): use the cheap `hasImage` type check instead of `inlineImage`.
        // This runs for every result row; `inlineImage` would fully decode a pasted
        // image on the main thread. This was previously masked by the grid warming the
        // full-res cache, but the grid now decodes only a downsampled thumbnail.
        if result.content.hasImage { return true }
        if let fileURL = result.content.primaryFileURL,
           result.content.isImageFile,
           FileManager.default.fileExists(atPath: fileURL.path) {
            return true
        }
        return false
    }

    // MARK: - Action Buttons

    @ViewBuilder
    private func actionButtons(for result: SlotGlobalSearchResult) -> some View {
        HStack(spacing: 8) {
            // Jump
            Button {
                onJump(result)
            } label: {
                Label(localized: "定位槽位", systemImage: "arrow.up.right")
            }
            .buttonStyle(CompactActionStyle())

            Menu {
            // File actions
            if let fileURL = result.content.primaryFileURL {
                let exists = FileManager.default.fileExists(atPath: fileURL.path)

                Button {
                    SlotTypeActions.openFile(fileURL)
                } label: {
                    Label(localized: "打开文件", systemImage: "doc")
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(!exists)

                Button {
                    SlotTypeActions.revealInFinder(fileURL)
                } label: {
                    Label(localized: "打开所在目录", systemImage: "folder")
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(!exists)

                Button {
                    SlotTypeActions.copyFilePath(fileURL)
                } label: {
                    Label(localized: "复制路径", systemImage: "doc.on.doc")
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }

            // URL actions
            if let webURL = result.content.detectedWebURL {
                Button {
                    SlotTypeActions.openWebURL(webURL)
                } label: {
                    Label(localized: "打开链接", systemImage: "safari")
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                Button {
                    SlotTypeActions.copyString(webURL.absoluteString)
                } label: {
                    Label(localized: "复制链接", systemImage: "link")
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                Button {
                    SlotTypeActions.copyMarkdownLink(webURL)
                } label: {
                    Label(localized: "复制 Markdown", systemImage: "text.badge.plus")
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
            } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 32)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .localizedHelp("更多操作")
            .disabled(result.content.primaryFileURL == nil && result.content.detectedWebURL == nil)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Async Preview Image (v2.8.0 perf H4)

private struct SearchResultHydratedPreview: View {
    let result: SlotGlobalSearchResult
    let load: (SlotGlobalSearchResult) async -> SlotContent
    @State private var loaded: SlotContent?
    private var key: String { "\(result.id)::\(result.content.contentId)::\(result.content.updatedAt)" }
    var body: some View {
        Group {
            if let loaded { SearchResultPreviewImage(content: loaded) }
            else { ProgressView().controlSize(.small) }
        }.task(id: key) {
            loaded = nil
            let content = await load(result)
            guard !Task.isCancelled else { return }
            loaded = content
        }
    }
}

/// Renders the selected search result's image preview. Inline (pasteboard) images
/// come from the cached `inlineImage` (v2.8.0 H1) and appear immediately; on-disk
/// image files are decoded on a background queue and swapped in when ready, so
/// selecting an image-file result no longer stalls the main thread while a
/// full-resolution `NSImage(contentsOf:)` decodes.
private struct SearchResultPreviewImage: View {
    let content: SlotContent
    @State private var fileImage: NSImage?
    // ATT-2 (v2.10.32): inline (pasteboard) image decoded off the main thread.
    @State private var inlineImage: NSImage?

    // P1-5 (v2.10.35): 内容标识键。用 contentId::updatedAt + 文件路径唯一标识一条结果的图片。
    // 当右侧预览从图片结果 A 切到图片结果 B 时，二者命中同一 `if hasImagePreview` 分支、SwiftUI 复用同一
    // 视图实例仅更新 content 常量、视图身份不变 → 旧的 `.onAppear` 只触发一次、@State 保留 A 的旧图，导致
    // B 的预览显示 A 的图。改用 `.task(id:)` 绑定该键：键变即重跑加载，先清空旧图再按新 content 解码。
    private var previewKey: String {
        "\(content.contentId)::\(content.updatedAt)::\(content.primaryFileURL?.path ?? "")"
    }

    var body: some View {
        ZStack {
            if let image = inlineImage ?? fileImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // P1-5 (v2.10.35): 随内容标识刷新（替换只触发一次的 .onAppear）。切换结果时先清空上一张的解码结果，
        // 再按当前 content 重新加载，彻底消除 A→B 预览残影。
        .task(id: previewKey) {
            inlineImage = nil
            fileImage = nil
            loadImageIfNeeded()
        }
    }

    private func loadImageIfNeeded() {
        // ATT-2 (v2.10.32): previously the body read `content.inlineImage` directly,
        // which fully decodes a pasted image on the main thread when a result is
        // selected. Decode it (and on-disk image files) off the main thread instead.
        // P1-5 (v2.10.35): 捕获发起时的内容键，异步完成回主线程时若已切到别的结果则丢弃，防串图。
        let keyAtDispatch = previewKey
        if content.hasRenderableInlineImage, inlineImage == nil {
            let snapshot = content
            DispatchQueue.global(qos: .userInitiated).async {
                let decoded = snapshot.decodedInlineImage()
                DispatchQueue.main.async {
                    guard self.previewKey == keyAtDispatch else { return }
                    self.inlineImage = decoded
                }
            }
            return
        }
        guard fileImage == nil,
              let url = content.primaryFileURL, content.isImageFile else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            // P1-6 (v2.10.35): 此前用 NSImage(contentsOf:) 把磁盘图片文件全尺寸解码进内存，一张几十 MB 的
            // 高分辨率图会在预览时造成内存尖峰。改走 ImageIO 下采样（长边 ≤ 2048px，增量解码，全尺寸位图
            // 永不落内存）；极少数 ImageIO 无法解码的格式再回退到 NSImage 兜底。
            let image = ClipSlotsImageIO.downsampledImage(url: url, maxPixel: 2048) ?? NSImage(contentsOf: url)
            DispatchQueue.main.async {
                guard self.previewKey == keyAtDispatch else { return }
                self.fileImage = image
            }
        }
    }
}
