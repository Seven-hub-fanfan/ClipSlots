import SwiftUI
import ClipSlotsKit
import AVKit

struct SlotCardView: View {
    let slot: Int
    let content: SlotContent
    let specialSlotId: String
    var externalContentRevision: Int = 0
    var label: String = ""
    var saveShortcut: String = ""
    var pasteShortcut: String = ""
    var onPaste: () -> Void
    var onCopy: () -> Void
    var onSave: () -> Void
    var onClear: () -> Void
    var onSetLabel: (String) -> Void
    var onCommitLabel: ((String) -> Bool)? = nil
    var onEditText: ((String) -> Void)? = nil
    var onEditHTML: ((String) -> Void)? = nil
    var onDropFiles: (([URL]) -> Void)? = nil
    var onUploadFile: (() -> Void)? = nil
    // v2.10.19: 单独删除主体文本内容（保留附件）。
    var onClearBody: (() -> Void)? = nil

    // MARK: v2.11.0「槽位缩略图手动上传」回调
    //
    // 三者同时为 nil 时，右上角图标与右键菜单项都不出现——保持节点画布等复用 SlotCardView
    // 的场景零行为变化（它们不传这几个闭包）。
    /// 调起系统交互式截图（screencapture -i），框选结果设为本槽位缩略图。
    var onCaptureThumbnail: (() -> Void)? = nil
    /// 弹出文件选择器，选一张本地图片设为本槽位缩略图。
    var onUploadThumbnail: (() -> Void)? = nil
    /// 移除手动缩略图，回落到自动生成的缩略图。
    var onClearManualThumbnail: (() -> Void)? = nil

    // v2.9.36: when true, this slot was the most recent paste target and shows a
    // Persistent "上次粘贴" badge at the card's upper-right edge.
    var isLastPasted: Bool = false

    // v2.9.37: transient flash highlight triggered by tapping the footer "上次粘贴"
    // button — the card glows for ~2s so the user can spot where the last paste went.
    var isFlashHighlighted: Bool = false

    // v2.7.76: shared store so the main-grid card can host the same attachment
    // button used on the node canvas, reading/writing the same SlotContent.attachments.
    var store: SlotStoreObservable? = nil

    // v2.7.0: Connection props
    var connectionDotColor: Color? = nil
    var isConnectionMode: Bool = false
    var connectedPorts: Set<SlotPort> = []
    var highlightedPort: SlotPort? = nil
    var isPortVisible: Bool = false
    var onBeginDrag: ((SlotPort, CGPoint) -> Void)?
    var onUpdateDrag: ((CGPoint) -> Void)?
    var onEndDrag: (() -> Void)?

    @State private var isHovering = false
    @State private var showingPreview = false
    @State private var isDropTargeted = false
    @State private var attachmentButtonAnchor = AttachmentButtonScreenAnchor()

    private var isOverAttachmentButton: Bool {
        attachmentButtonAnchor.screenRect()?.contains(NSEvent.mouseLocation) == true
    }
    // v2.11.0: 缩略图入口图标的悬停高亮。
    @State private var isHoveringThumbnailEntry = false
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    @AppStorage(SlotNumberStyle.preferenceKey) private var slotNumberStyleRaw = SlotNumberStyle.defaultStyle.rawValue

    // v2.10.70: 拖拽 live-resize 期间去掉卡片软阴影——resize 时 N 张可见卡片的软阴影每帧重合成开销很大。
    @ObservedObject private var liveResize = LiveResizeMonitor.shared

    private var slotAccent: Color {
        AppTheme.slotAccent(slot)
    }

    /// 简洁模式（v2.11.7）。卡片里一共有 4 处彩色装饰，简洁模式各自的去向：
    ///   • 顶部横线 → 跟随编号样式：原版槽位色，点阵浅黑深白。
    ///   • 悬停 / 拖入 / 闪烁描边 → 统一换成紫色选中描边（仍然要有「选中」反馈，只是不再五色轮播）
    ///   • 闪烁时的彩色外发光 → 去掉（描边已经够，外发光是这套界面里最"多彩"的一笔）
    ///   • 槽位编号 → 独立外观设置控制原版槽位色或点阵浅黑深白。
    /// 简洁模式下描边的高亮色：不跟槽位色，统一紫色（浅色淡紫 / 深色霓虹紫）。
    /// 注意这条只管**闪烁定位 / 拖入目标**这两种真状态；鼠标悬停走下面中性的
    /// `hoverOutlineColor`（v2.11.7 hotfix15）。
    private var outlineHighlight: Color {
        AppTheme.minimalSelectionBorder
    }

    /// 悬停描边色（v2.11.7 hotfix15）。
    ///
    /// 简洁模式下原来复用紫色选中描边，于是鼠标划过任意一张卡片都会亮一圈紫边——悬停不是
    /// 状态、只是光标位置的回声，把简洁模式里唯一的彩色出口交给鼠标轨迹是错的。现在收成中性：
    /// 浅色档黑 35%、深色档白 35%（`MinimalSkinPalette.CardHover`）。
    /// 多彩模式不变，继续用槽位色——那本来就是它的品牌高亮语言。
    private var hoverOutlineColor: Color {
        AppTheme.minimalCardHoverBorder
    }

    private var cardOutlineColor: Color {
        if isFlashHighlighted { return outlineHighlight }
        if isDropTargeted { return outlineHighlight.opacity(0.72) }
        if isHovering { return hoverOutlineColor }
        return AppTheme.subtleBorder
    }

    private var cardOutlineWidth: CGFloat {
        if isFlashHighlighted { return 2.5 }
        if isDropTargeted { return 1.2 }
        // hotfix15/16: 简洁模式的悬停描边用中性色（浅色黑 65% / 深色白 60%），线宽与多彩模式
        // 一样是 1.5pt——hotfix15 首版收成 1pt + 35% 实机太淡，静息态描边本身就有黑 15% 的重量，
        // 悬停几乎看不出变化。加粗与提浓一起做，才是「一眼看得出」。
        guard isHovering else { return 1 }
        return MinimalSkinPalette.CardHover.light.width
    }

    var body: some View {
        WorkspaceContentBoundary {
        VStack(alignment: .leading, spacing: AppTheme.spacingMedium) {
            WorkspaceContentBoundary { headerRow }

            // Thumbnail area — split empty vs filled to prevent @State image reuse
            WorkspaceContentBoundary {
                if content.hasEmptyBody, let onUploadFile {
                    ZStack {
                        if content.hasManualThumbnail {
                            SlotThumbnailView(content: content, specialSlotId: specialSlotId, slot: slot)
                                .id(externalContentRevision)
                        } else { EmptySlotThumbnailView(allowsUpload: true) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.slotPreviewCornerRadius, style: .continuous))
                    .overlay(FirstMouseClickHandle(action: onUploadFile))
                    .accessibilityElement(children: .ignore)
                    .localizedAccessibilityLabel("上传文件到槽位 %ld", slot)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onUploadFile() }
                    .localizedHelp("点击上传单个文件到槽位 %ld", slot)
                } else if content.hasManualThumbnail {
                    // v2.11.0「槽位缩略图手动上传」：手动封面图优先级最高，压过空槽占位、
                    // 视频内联播放器和自动缩略图三条分支。真正的取图优先级在
                    // ThumbnailProvider.load 里实现——这里只是把渲染入口统一收敛到
                    // SlotThumbnailView，避免视图层再分叉出第二套缩略图状态机。
                    SlotThumbnailView(content: content, specialSlotId: specialSlotId, slot: slot)
                        .id(externalContentRevision)
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.slotPreviewCornerRadius, style: .continuous))
                        .onTapGesture {
                            if content.canPreview {
                                showingPreview = true
                            }
                        }
                        .localizedHelp(content.htmlFilePreviewURL != nil ? "点击预览网页" :
                            content.canPreview ? "点击查看大图（当前显示的是手动设置的缩略图）" : "当前显示的是手动设置的缩略图")
                } else if content.isEmpty {
                    EmptySlotThumbnailView()
                } else if content.isVideoFile, let url = content.primaryFileURL {
                    InlineSlotVideoPreview(url: url, contentKey: content.thumbnailKey(specialSlotId: specialSlotId, slot: slot))
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.slotPreviewCornerRadius, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: AppTheme.slotPreviewCornerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.slotPreviewCornerRadius, style: .continuous)
                                .fill(Color.clear)
                                .contentShape(RoundedRectangle(cornerRadius: AppTheme.slotPreviewCornerRadius, style: .continuous))
                                .onTapGesture {
                                    // v2.7.35: AVPlayerView is an NSView and can swallow SwiftUI gestures.
                                    // Put the click layer above it so video behaves like image cards.
                                    showingPreview = true
                                }
                        )
                        .localizedHelp("点击查看视频大图预览")
                } else {
                    SlotThumbnailView(content: content, specialSlotId: specialSlotId, slot: slot)
                        .id(externalContentRevision)
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.slotPreviewCornerRadius, style: .continuous))
                        .onTapGesture {
                            if content.canPreview {
                                showingPreview = true
                            }
                        }
                        .localizedHelp(content.htmlFilePreviewURL != nil ? "点击预览网页" :
                            content.canPreview ? "点击查看大图" : "")
                }
            }
            .modifier(SlotBodyDragModifier(content: content, groupID: specialSlotId, slot: slot, store: store,
                onOpen: { if content.canPreview { showingPreview = true } }))
            // v2.10.20: 「删除主体文本」叉号位于内容预览框左上角，
            // 避开右上角卡片级「上次粘贴」角标；仅当槽位有主体内容时显示。
            .overlay(alignment: .topLeading) {
                if isHovering, let onClearBody, !content.items.isEmpty || content.htmlSource != nil {
                    Button(action: onClearBody) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundColor(.secondary.opacity(0.75))
                            .background(
                                Circle()
                                    .fill(Color(NSColor.controlBackgroundColor).opacity(0.9))
                                    .frame(width: 14, height: 14)
                            )
                    }
                    .buttonStyle(.plain)
                    .localizedAccessibilityLabel("删除此槽位的文本内容（保留附件）")
                    .accessibilityIdentifier("slot-preview-clear-body-\(slot)")
                    .localizedHelp("删除此槽位的文本内容（保留附件）")
                    .padding(6)
                    .transition(.identity)
                }
            }
            // v2.11.0「槽位缩略图手动上传」：缩略图入口图标钉在**预览框**右上角。
            // 位置论证：卡片级「上次粘贴」角标在卡片根视图的 .topTrailing（更靠上、在 headerRow 那一行），
            // 附件角标在预览框下方的 metadata 行，删除主体文本的叉号在预览框 .topLeading —— 本图标落在
            // 预览框 .topTrailing，与三者均无重叠。
            .overlay(alignment: .topTrailing) {
                if isHovering && hasThumbnailActions {
                    thumbnailEntryButton
                        .padding(6)
                        .transition(.identity)
                }
            }

            // Metadata — fixed single-line, with the attachment button pinned on the right.
            // v2.7.76: moved the attachment button off the header row (it squeezed the slot
            // title) down here just above the action buttons. It's a plain Button, so it
            // won't trigger the card's paste/edit/hover/drag.
            WorkspaceContentBoundary {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                // v2.11.7 hotfix12: 纯文本槽位的 metadataSummary 现在是空串（不再显示
                // 「0 B 文本」体积标签），所以这里显式判空——渲染一个空 Text 会留下一道
                // 空基线占位，把右侧附件按钮的行高撑成一条空白行。图片/文件槽位仍照旧显示
                // 「PNG · 512×512」/「PDF 文件」。
                let summary = content.interfaceMetadataSummary(language: AppInterfaceLanguage.resolve(languageRaw))
                if !summary.isEmpty {
                    Text(summary)
                        .font(.caption2)
                        .foregroundColor(.secondary.opacity(0.68))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(summary)
                }

                Spacer(minLength: 4)

                if let store = store {
                    // v2.10.89 (perf): 把附件数直接传给按钮，热路径零存储读。
                    // 卡片本来就持有权威的 `content`，而按钮内部原先靠 `store.attachments(for:)`
                    // 自己做存储读（stat 系统调用 + queue.sync），一次 body 要读 9 次、×10 张卡片
                    // ≈ 90 次主线程同步 I/O，且因按钮自己观察主 store 而绕过了卡片 .equatable() 短路。
                    // 这是 v2.10.88 两处渲染优化之外、hover 切槽位卡顿的第二条根因，影响面还覆盖
                    // 每次保存/清空/Toast/切组（详见 NodeAttachmentButton 的注释）。
                    NodeAttachmentButton(
                        slot: slot,
                        store: store,
                        attachmentCountOverride: content.attachments.count,
                        groupId: specialSlotId,
                        sharedDropAnchor: attachmentButtonAnchor
                    )
                }
            }
            // v2.8.2 (P2-5): use minHeight so the row can grow to fit the 22pt
            // NodeAttachmentButton pill instead of clipping it / shrinking its hit area.
            .frame(minHeight: 22, alignment: .leading)
            .padding(.horizontal, 2)
            }

            WorkspaceContentBoundary { actionRow }
        }
        }
        // v2.9.22: 卡片最小高度 280 → 216，配合空槽/缩略图/按钮区一起收紧，
        // 让 10 个槽位尽量不滚动就能看全；长文本卡片仍可自适应撑开。
        .frame(minHeight: 216, alignment: .top)
        // C-2 (v2.10.31): removed `.id(content.thumbnailKey(...))` from the card root.
        // thumbnailKey embeds updatedAt, so any minor content/metadata change (background
        // sync, label update) mutated the id and destroyed+rebuilt the whole card, wiping
        // its internal @State (editingLabel/labelText/editingText) — losing in-progress,
        // unsaved edits.
        // v2.10.73（方案③）：缩略图刷新不再依赖任何 `.id`。SlotThumbnailView 已去掉内部
        // `.id(currentKey)`，改为观察 ThumbnailProvider（keyed 共享缓存单一数据源）——currentKey
        // 变化即读新 key、命中秒出/未命中异步填充，卡片编辑态得以在切换/复用中存活。
        .padding(.horizontal, AppTheme.slotCardPadding)
        .padding(.bottom, AppTheme.slotCardPadding)
        .padding(.top, 10)
        .background(
            WorkspaceContentBoundary {
                if WorkspaceCardBackground.useNativeSurface {
                    WorkspaceCardBackground(
                        fill: AppTheme.cardBackground(isEmpty: content.isEmpty),
                        shadow: liveResize.isResizing ? .clear : AppTheme.cardShadow(isEmpty: content.isEmpty),
                        cornerRadius: AppTheme.slotCardCornerRadius,
                        shadowRadius: liveResize.isResizing ? 0 : (content.isEmpty ? 3 : 5),
                        shadowOffset: liveResize.isResizing ? 0 : 2)
                } else {
                    RoundedRectangle(cornerRadius: AppTheme.slotCardCornerRadius, style: .continuous)
                        .fill(AppTheme.cardBackground(isEmpty: content.isEmpty))
                        .shadow(color: liveResize.isResizing ? .clear : AppTheme.cardShadow(isEmpty: content.isEmpty),
                                radius: liveResize.isResizing ? 0 : (content.isEmpty ? 3 : 5),
                                y: liveResize.isResizing ? 0 : 2)
                }
            }
                .allowsHitTesting(false)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.slotCardCornerRadius, style: .continuous)
                .strokeBorder(cardOutlineColor, lineWidth: cardOutlineWidth)
                .allowsHitTesting(false)
        )
        // 卡片顶部横线与槽位编号共用配色。
        //
        // v2.10.94 (bugfix · 拖入文件时横线左端露出方块): 原实现是 `.overlay(alignment: .topLeading)`
        // 直接摆一条 34×3 的 Capsule，**没有做任何裁剪**。它的 y 范围是 0...3（贴着卡片上沿），而卡片
        // 圆角半径 24 —— 在 y≈0 处卡片的填充区其实还没开始（左上角正被圆角切掉），所以横线最左侧一小段
        // 落在卡片形状之外。
        //
        // 静止态下这段溢出压在窗口背景上、与横线本体连成一体，肉眼几乎看不出；但 drag-over 时
        // `DropImportOverlay` 会用同样圆角的 RoundedRectangle + ultraThinMaterial 蒙住卡片，
        // **圆角之内**的横线被蒙层压暗、**圆角之外**那一小段却没人遮 —— 于是它以一个饱和度不变的
        // 小方块形式孤零零地凸在左上角（用户截图红框处）。
        //
        // 修复：把横线放进一个与卡片等大的容器并按卡片圆角 clip，横线永远不可能画到卡片形状之外。
        // 位置、尺寸、配色一律不变（不动任何胶囊坐标），只是左端会被圆角自然切齐。
        .overlay {
            // 原版保留槽位色；点阵与数字统一为浅色黑、深色白。
            Capsule()
                .fill(SlotNumberStyle.resolve(slotNumberStyleRaw) == .dotMatrix
                      ? SlotNumberPalette.monochrome : slotAccent)
                .frame(width: 34, height: 3)
                .padding(.leading, AppTheme.slotCardPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.slotCardCornerRadius, style: .continuous))
                .allowsHitTesting(false)
        }
        .overlay(alignment: .topTrailing) {
            if isLastPasted {
                lastPasteBadge
                    .padding(.trailing, AppTheme.slotCardPadding)
                    .offset(y: -7)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        // Hover state only; the composed-card transform is applied after every visual overlay.
        .onHover { hovering in
            isHovering = hovering
        }
        .onDrop(of: [AttachmentTransfer.bodyType, AttachmentTransfer.bundleType, .fileURL], delegate: FileTransferDropDelegate(
            isTargeted: $isDropTargeted, types: [AttachmentTransfer.bodyType, AttachmentTransfer.bundleType, .fileURL],
            canReceiveHere: { AttachmentTransfer.localSlotType != AttachmentTransfer.bundleType || isOverAttachmentButton },
            receive: { providers in
            // SwiftUI may dispatch the drop to the card around the attachment
            // button. Use the button's native bounds to keep the same target.
            if providers.contains(where: { $0.hasItemConformingToTypeIdentifier(AttachmentTransfer.bundleType.identifier) }) {
                guard isOverAttachmentButton, let store else { return false }
                return AttachmentTransfer.receive(providers) {
                    store.acceptTransferInBackground($0, groupID: specialSlotId, slot: slot, destination: .attachments)
                }
            }
            if providers.contains(where: { $0.hasItemConformingToTypeIdentifier(AttachmentTransfer.bodyType.identifier) }),
               let store {
                return AttachmentTransfer.receive(providers) {
                    store.acceptTransferInBackground($0, groupID: specialSlotId, slot: slot, destination: .body)
                }
            }
            return handleFileDrop(providers)
        }))
        .overlay(alignment: .center) {
            if isDropTargeted {
                DropImportOverlay(slot: slot)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    .allowsHitTesting(false)
            }
        }
        .animation(Anim.status, value: isFlashHighlighted)
        .animation(Anim.transition, value: isLastPasted)
        // Apply one transform to the fully composed card. The outline is already unified,
        // so scaling cannot reveal multiple independently rasterized hard edges.
        //
        // v2.10.90 (perf · hover 光效不丝滑): **移除** v2.10.88 加的 `.compositingGroup()`。
        //
        // v2.10.88 的想法是「缩放前先把卡片拍平成一层，让 0.12s 的缩放退化成对单个位图做 GPU 变换」。
        // 这个推理只在「被拍平的内容在动画期间保持不变」时成立，而这里两个前提都不满足：
        //
        //   1) 描边就在这个组里，而且和缩放**由同一个 isHovering、在同一个 0.12s 窗口里一起变**
        //      （cardOutlineColor 淡入 accent、cardOutlineWidth 1 → 1.5）。内容每帧都在变 → 拍平出来的
        //      位图每帧都失效、必须重新生成。缓存收益为零，却凭空多出一次**离屏合成 pass**。
        //   2) 卡片子树里含 AppKit 视图：附件胶囊的 `AttachmentButtonAnchorReporter`
        //      （NSViewRepresentable，见 AttachmentManagerPanel.swift）持续上报锚点矩形；视频槽位还有
        //      `SafeInlineAVPlayerView`。compositingGroup 要维持这一层位图，就得在每帧对这些 NSView
        //      做快照再合成，这是 CPU/GPU 同步开销，比它想省掉的重采样更贵。
        //
        // 净效果是负优化——这正是「hover 光效慢慢的、感觉很卡」的主因。去掉后回到 SwiftUI 默认路径：
        // 描边是廉价矢量重绘，缩放是普通图层变换，两者互不放大。
        //
        // ⚠️ 不要因为「拍平能优化缩放」这条一般性经验再把它加回来：要加之前先确认组内没有随动画变化的
        // 内容、也没有 NSViewRepresentable，否则必然是净损失。
        // v2.10.88: 1.015 → 1.012。缩放比例直接决定重采样的像素量与外扩重绘面积；1.012 仍能读出
        // 「这张卡浮起来了」，但在 hover 快速掠过多张卡片时更轻。
        .scaleEffect(isHovering ? 1.012 : 1)
        .animation(Anim.interactive, value: isHovering)
        .sheet(isPresented: $showingPreview) {
            SlotPreviewView(content: content)
                .frame(width: 640, height: 500)
        }
        .contextMenu {
            // v2.5: Type-specific actions
            typeSpecificMenuItems

            // v2.11.0「槽位缩略图手动上传」：右键菜单是第二个入口，放在**现有菜单项末尾**，
            // 内容与右上角图标菜单完全一致（共用 thumbnailMenuItems）。
            if hasThumbnailActions {
                Divider()
                Menu {
                    thumbnailMenuItems
                } label: {
                    Label(localized: content.hasManualThumbnail ? "更改缩略图…" : "设置缩略图…",
                          systemImage: content.hasManualThumbnail ? "photo.fill.on.rectangle.fill" : "photo.badge.plus")
                }
            }
        }
        .perfCount("SlotCardView.body")
    }

    // Lightweight badge kept clear of the title menu and thumbnail controls.
    private var lastPasteBadge: some View {
        HStack(spacing: 3) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 9, weight: .bold))
            AppLocalizedText("上次粘贴")
                .font(.system(size: 9, weight: .semibold))
        }
        // 简洁模式：这枚角标只有 9pt，中性灰底会直接消失在卡片里，所以反相成「近黑底白字 /
        // 白底黑字」——靠明度而不是色相把它从卡片上拎出来，仍然不引入第二种颜色。
        .foregroundColor(AppTheme.minimalCTAInk)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(AppTheme.minimalCTAFill)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("slot-last-paste-badge")
        .localizedHelp("这是最近一次粘贴的槽位")
    }

    /// Both styles reserve the same width so titles stay put during live preview.
    private var slotNumberBadge: some View {
        SlotNumberBadge(slot: slot, style: SlotNumberStyle.resolve(slotNumberStyleRaw))
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            slotNumberBadge

            // v2.7.9: Connection indicator with capsule badge
            if let dotColor = connectionDotColor {
                HStack(spacing: 4) {
                    Circle().fill(dotColor).frame(width: 6, height: 6)
                    Image(systemName: "link")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(dotColor)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(Capsule().fill(dotColor.opacity(0.14)))
                .overlay(Capsule().stroke(dotColor.opacity(0.35), lineWidth: 0.8))
                .localizedHelp("此槽位属于串联链路")
            }

            SlotTitleEditor(label: label, groupID: specialSlotId, slot: slot,
                onCommit: onCommitLabel ?? { onSetLabel($0); return true })
            .id("\(specialSlotId)/\(slot)")
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)

            moreActionsMenu
        }
    }

    // MARK: - v2.11.0 手动缩略图入口

    /// 是否有任何缩略图动作可用（决定右上角图标与右键菜单项是否出现）。
    private var hasThumbnailActions: Bool {
        onCaptureThumbnail != nil || onUploadThumbnail != nil
    }

    /// 预览框右上角的缩略图入口图标。已设置手动缩略图时换成**填充态**图标并染上强调色，
    /// 让用户一眼看出「这张卡的封面是我自己设的，不是自动生成的」。
    private var thumbnailEntryButton: some View {
        Menu {
            thumbnailMenuItems
        } label: {
            Image(systemName: content.hasManualThumbnail ? "photo.fill.on.rectangle.fill" : "photo.badge.plus")
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(thumbnailEntryTint)
                .frame(width: 22, height: 22)
                // 半透明**深色**底片而非浅色：预览框里可能是任意一张图，白底 + 白图标在浅色截图上
                // 会彻底看不见。深色底片配白图标在任何背景上都成立，也贴合原型「半透明白色图标」的观感。
                .background(
                    Circle()
                        .fill(Color.black.opacity(isHoveringThumbnailEntry ? 0.58 : 0.34))
                )
                .contentShape(Circle())
        }
        // .borderlessButtonMenuIndicator + .menuStyle(.borderlessButton) 会画一个下拉箭头，
        // 在 16pt 的小图标上非常拥挤；隐藏指示器只保留纯图标。
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 24, height: 24)
        .onHover { isHoveringThumbnailEntry = $0 }
        .localizedAccessibilityLabel("设置缩略图")
        .accessibilityIdentifier("slot-preview-thumbnail-\(slot)")
        .localizedHelp(content.hasManualThumbnail
              ? "已设置手动缩略图 · 点击可更换或移除"
              : "设置槽位缩略图（截图 / 上传图片）")
    }

    private var thumbnailEntryTint: Color {
        // 已设置手动缩略图 → 用槽位强调色的高亮版，一眼可辨「这张封面是我设的」。
        if content.hasManualThumbnail { return isHoveringThumbnailEntry ? .white : .white.opacity(0.95) }
        return .white.opacity(isHoveringThumbnailEntry ? 1.0 : 0.82)
    }

    /// 缩略图菜单项。右上角图标菜单与右键菜单共用同一份定义，保证两个入口行为**永远一致**
    /// （需求明确要求「右键菜单与图标功能相同」——共用而非复制是唯一能持续保证这点的写法）。
    @ViewBuilder
    private var thumbnailMenuItems: some View {
        if let onCaptureThumbnail {
            Button(action: onCaptureThumbnail) {
                Label(localized: "截图", systemImage: "camera.viewfinder")
            }
        }
        if let onUploadThumbnail {
            Button(action: onUploadThumbnail) {
                Label(localized: "上传图片…", systemImage: "photo.on.rectangle")
            }
        }
        if content.hasManualThumbnail, let onClearManualThumbnail {
            Divider()
            Button(role: .destructive, action: onClearManualThumbnail) {
                Label(localized: "移除手动缩略图", systemImage: "arrow.uturn.backward")
            }
        }
    }

    private var contentPreview: some View {
        Group {
            if content.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Image(systemName: "tray")
                            .font(.callout)
                            .foregroundColor(.secondary.opacity(0.55))
                        AppLocalizedText("暂无内容")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.secondary)
                    }

                    if !saveShortcut.isEmpty {
                        AppLocalizedText("使用 %@ 保存到此槽位", saveShortcut)
                            .font(.caption2)
                            .foregroundColor(.secondary.opacity(0.72))
                            .lineLimit(1)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: contentTypeIcon)
                        .font(.system(size: 15, weight: .semibold))
                        // v2.11.7 hotfix: 内容类型图标（文本/链接/图片…）是装饰性强调色，
                        // 简洁模式收成中性墨色。
                        .foregroundColor(AppTheme.chromeAccentInk)
                        .frame(width: 20)

                    Text(content.preview)
                        .font(.system(size: 12))
                        .foregroundColor(.primary)
                        // v2.9.23: 统一所有槽位卡片文本预览行数为 28，避免部分卡片过早省略。
                        .lineLimit(28)
                        .truncationMode(.tail)

                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var actionRow: some View {
        VStack(spacing: 6) {
            if !content.isEmpty {
                HStack(spacing: 8) {
                    Button(action: beginEditing) {
                        Label(localized: editActionTitle, systemImage: "pencil")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SlotActionButtonStyle(kind: .editable))
                    .disabled(!canEditContent)
                    .localizedHelp(editActionHelp)
                    .frame(maxWidth: .infinity)

                    Button(role: .destructive) { onClear() } label: {
                        Label(localized: "清空", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SlotActionButtonStyle(kind: .destructive))
                    .localizedHelp("清空槽位内容（需要确认）")
                    .frame(maxWidth: .infinity)
                }
            } else {
                // 简洁模式的空卡片上，这枚按钮是**唯一**的交互元素。多彩模式靠彩色按钮 + 顶部
                // 装饰条 + 彩色编号三处一起说「这张卡片属于槽位 N，你可以往里存东西」；简洁模式
                // 把前两处都收掉了，引导的担子全压在这里，所以让它反相并撑满整个底部区域。
                Button { onSave() } label: {
                    Label { AppLocalizedText("保存到槽位 %ld", slot) } icon: {
                        Image(systemName: "square.and.arrow.down")
                    }
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SlotActionButtonStyle(kind: .cta, layout: .hero))
                .help(saveShortcut.isEmpty ? AppInterfaceStrings.format("保存当前剪贴板内容到槽位 %ld",
                    language: AppInterfaceLanguage.resolve(languageRaw), arguments: [slot]) : saveShortcut)

            }
        }
        .frame(height: 52)
    }

    private var canEditContent: Bool {
        (content.isMarkdownFile && store != nil) || (content.isHTMLContent && onEditHTML != nil)
            || (content.isPlainEditableText && onEditText != nil)
    }

    private var editActionTitle: String {
        canEditContent ? "编辑" : "不可编辑"
    }

    private var editActionHelp: String {
        if content.isMarkdownFile, store != nil { return "编辑 Markdown 文件，保存后仍为 .md 文件" }
        if content.isHTMLContent && onEditHTML != nil { return "编辑 HTML 原文" }
        if content.isPlainEditableText && onEditText != nil { return "直接编辑此文本槽位" }
        return "此内容类型不支持直接编辑"
    }

    private func beginEditing() {
        guard let store else { return }
        SlotEditorWindowController.present(slot: slot, groupID: specialSlotId, store: store)
    }

    private var moreActionsMenu: some View {
        Menu {
            if content.isEmpty {
                Button { onSave() } label: {
                    Label(localized: saveShortcut.isEmpty ? "保存到槽位" : "保存到槽位（%@）",
                          arguments: saveShortcut.isEmpty ? [] : [saveShortcut], systemImage: "square.and.arrow.down")
                }
            } else {
                Button { onPaste() } label: {
                    Label(localized: pasteShortcut.isEmpty ? "粘贴" : "粘贴（%@）",
                          arguments: pasteShortcut.isEmpty ? [] : [pasteShortcut], systemImage: "arrow.up.doc.fill")
                }
                Button { onCopy() } label: {
                    Label(localized: "复制", systemImage: "doc.on.doc")
                }

                Divider()

                if content.isMarkdownFile, store != nil {
                    Button(action: beginEditing) { Label(localized: "编辑 Markdown", systemImage: "pencil") }
                }
                if content.isPlainEditableText, onEditText != nil {
                    Button(action: beginEditing) { Label(localized: "编辑文本", systemImage: "pencil") }
                }
                if content.isHTMLContent, onEditHTML != nil {
                    Button(action: beginEditing) { Label(localized: "编辑 HTML", systemImage: "chevron.left.forwardslash.chevron.right") }
                }
                Button { onSave() } label: {
                    Label(localized: saveShortcut.isEmpty ? "覆盖" : "覆盖（%@）",
                          arguments: saveShortcut.isEmpty ? [] : [saveShortcut], systemImage: "arrow.triangle.2.circlepath")
                }

                if let onClearBody, !content.items.isEmpty || content.htmlSource != nil {
                    Button(role: .destructive, action: onClearBody) {
                        Label(localized: "删除主体内容（保留附件）", systemImage: "doc.badge.minus")
                    }
                }

                typeSpecificMenuItems

                Divider()
                Button(role: .destructive) { onClear() } label: {
                    Label(localized: "清空槽位…", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .localizedHelp("更多操作")
        .localizedAccessibilityLabel("槽位 %ld 更多操作", slot)
    }

    private var displayTitle: String {
        if label.isEmpty {
            return AppInterfaceStrings.format("槽位 %ld",
                language: AppInterfaceLanguage.resolve(languageRaw), arguments: [slot])
        }
        return label
    }

    private var contentTypeIcon: String {
        if content.isEmpty { return "tray" }
        let text = content.preview
        if text.hasPrefix("[富文本]") { return "doc.richtext" }
        if text.hasPrefix("[图片") { return "photo" }
        if content.isVideoFile { return "film" }
        if text.hasPrefix("[文件") { return "doc" }
        if text.hasPrefix("http://") || text.hasPrefix("https://") { return "link" }
        return "doc.text"
    }

    private var contentTypeTitle: String {
        let text = content.preview
        if text.hasPrefix("[富文本]") { return "富文本" }
        if text.hasPrefix("[图片") { return "图片" }
        if content.isVideoFile { return "视频" }
        if text.hasPrefix("[文件") { return "文件" }
        if text.hasPrefix("http://") || text.hasPrefix("https://") { return "链接" }
        return "文本"
    }

    // MARK: - Context Menu (v2.5)

    @ViewBuilder
    private var typeSpecificMenuItems: some View {
        if let fileURL = content.primaryFileURL {
            Divider()

            let exists = SlotTypeActions.fileExists(fileURL)

            Button(localized: "打开文件") {
                SlotTypeActions.openFile(fileURL)
            }
            .disabled(!exists)

            Button(localized: "在 Finder 中显示") {
                SlotTypeActions.revealInFinder(fileURL)
            }
            .disabled(!exists)

            Button(localized: "复制文件路径") {
                SlotTypeActions.copyFilePath(fileURL)
            }

            Button(localized: "复制文件名") {
                SlotTypeActions.copyFileName(fileURL)
            }
        }

        if let webURL = content.detectedWebURL {
            Divider()

            Button(localized: "打开链接") {
                SlotTypeActions.openWebURL(webURL)
            }

            Button(localized: "复制链接") {
                SlotTypeActions.copyString(webURL.absoluteString)
            }

            Button(localized: "复制 Markdown 链接") {
                SlotTypeActions.copyMarkdownLink(webURL)
            }
        }
    }

    // MARK: - v2.7.0 Port Overlay

    @ViewBuilder
    private var portOverlay: some View {
        if isPortVisible || !connectedPorts.isEmpty {
            SlotPortLayer(
                slot: slot,
                size: CGSize(width: 250, height: 270),
                color: connectionDotColor ?? .accentColor,
                isVisible: isPortVisible,
                connectedPorts: connectedPorts,
                highlightedPort: highlightedPort,
                onBeginDrag: onBeginDrag ?? { _, _ in },
                onUpdateDrag: onUpdateDrag ?? { _ in },
                onEndDrag: onEndDrag ?? {}
            )
        }
    }

    // MARK: - v2.7.27 File Drop

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let onDropFiles else { return false }
        // v2.10.66: `loadItem` 的 completion 在任意（并发）队列回调，旧实现对共享 `var urls`
        // 无锁 append——多文件同时拖入时，数组扩容 / copy-on-write 与 retain/release 在多线程下
        // 竞争，会偶发丢文件甚至崩溃。改用专用串行队列串行化所有 append，并在主线程 notify 中
        // 同样经该队列读取以保证内存可见性。
        var urls = Array<URL?>(repeating: nil, count: providers.count)
        let collectQueue = DispatchQueue(label: "com.clipslots.filedrop.collect")
        let group = DispatchGroup()

        for (index, provider) in providers.enumerated() {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                let resolved: URL?
                if let data = item as? Data {
                    resolved = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    resolved = url
                } else if let raw = item as? String {
                    resolved = URL(string: raw)
                } else {
                    resolved = nil
                }
                if let resolved, resolved.isFileURL {
                    collectQueue.sync { urls[index] = resolved }
                }
            }
        }

        group.notify(queue: .main) {
            collectQueue.sync {
                let resolved = urls.compactMap { $0 }
                if !resolved.isEmpty { onDropFiles(resolved) }
            }
        }
        return true
    }
}

// MARK: - v2.10.76 (Phase 1.2 · 让 SwiftUI 跳过未变卡片的 body)
//
// 主网格是 10 张 SlotCardView 的 ForEach。此前只要 ContentView.body 重新求值（任一 store.slots /
// labels / 其他 @Published 变更），10 张卡片的值都会被重建，SwiftUI 逐张 diff 其庞大的 body（缩略图 /
// 元数据 / 动作区 / 多个 overlay），即使只有一张槽位内容真正变化，其余 9 张也白白重算 body。
//
// 让 SlotCardView 遵循 Equatable 并在网格里用 `.equatable()` 包裹后，SwiftUI 会先用下面的 == 判断：
// 输入等价则直接复用上一帧渲染、跳过 body 求值。这样「保存 1 号槽 / hover / 切页」只让真正变动的那张
// 卡片重算 body，其余卡片零成本。
//
// == 覆盖了所有影响本卡片自身渲染的输入：
//   • thumbnailKey：编码 (specialSlotId, slot, contentId, updatedAt)，空槽固定为 ::empty——它既是
//     缩略图/预览/元数据/可编辑性的内容版本键（保证 v2.10.73 keyed 缩略图刷新正确），也天然覆盖
//     「内容变更 / 覆盖 / 切组切页」；
//   • label（标题）、saveShortcut/pasteShortcut（按钮与提示文案）；
//   • isLastPasted（右上角「上次粘贴」角标）、isFlashHighlighted（发光高亮）——最近粘贴视觉输入；
//   • connectionDotColor / 连线相关（连线口显隐与配色）；
//   • store 引用身份（附件按钮观察的是同一 store 实例，内容变化经 thumbnailKey 反映）。
// 注意：卡片内部的 hover（isHovering）、编辑态等是 @State，Equatable 命中复用时会被 SwiftUI 原样保留，
// 不受影响；hover 缩放/描边由卡片自身 onHover 驱动，无需进入 ==。
extension SlotCardView: Equatable {
    static func == (lhs: SlotCardView, rhs: SlotCardView) -> Bool {
        lhs.slot == rhs.slot
            && lhs.specialSlotId == rhs.specialSlotId
            && lhs.externalContentRevision == rhs.externalContentRevision
            && lhs.content.thumbnailKey(specialSlotId: lhs.specialSlotId, slot: lhs.slot)
                == rhs.content.thumbnailKey(specialSlotId: rhs.specialSlotId, slot: rhs.slot)
            && lhs.label == rhs.label
            && lhs.saveShortcut == rhs.saveShortcut
            && lhs.pasteShortcut == rhs.pasteShortcut
            && (lhs.onUploadFile != nil) == (rhs.onUploadFile != nil)
            && lhs.isLastPasted == rhs.isLastPasted
            && lhs.isFlashHighlighted == rhs.isFlashHighlighted
            && lhs.connectionDotColor == rhs.connectionDotColor
            && lhs.isConnectionMode == rhs.isConnectionMode
            && lhs.connectedPorts == rhs.connectedPorts
            && lhs.highlightedPort == rhs.highlightedPort
            && lhs.isPortVisible == rhs.isPortVisible
            && lhs.store === rhs.store
    }
}

// MARK: - Slot card action buttons

/// A compact rounded-rectangle style used by the card's primary actions.
/// It intentionally avoids the system bordered styles so a slot keeps its own identity.
private struct SlotActionButtonStyle: ButtonStyle {
    /// **配色**语义。
    enum Kind {
        case accent(Color)
        case editable
        case destructive
        /// 简洁模式空槽的主行动按钮配色：反相（浅色近黑底白字 / 深色白底黑字）。
        case cta
    }

    /// **尺寸**语义。
    ///
    /// ★ v2.11.7 hotfix19：尺寸从 `Kind` 里拆出来。
    ///
    /// 之前尺寸是由配色顺带决定的 —— `isCTA` 同时管着「反相配色」和「44pt 撑满高度」。
    /// 于是简洁模式空槽（`.cta`）是一枚撑满 52pt 底部区的大按钮，而多彩模式空槽走
    /// `.accent` 只有 36pt 再加一块 `Color.clear` 占位，两个皮肤下同一枚「保存到槽位 N」
    /// 高矮不一。用户反馈的正是这个。
    ///
    /// 把两个维度分开之后，「配色随皮肤变、尺寸不随皮肤变」才能被表达出来。
    enum Layout {
        /// 与其他动作按钮并排时用（粘贴 / 复制 / 编辑 / 清空）：固定 36pt。
        case compact
        /// 空槽卡片上唯一的主行动按钮：撑满卡片底部动作区。
        case hero
    }

    let kind: Kind
    var layout: Layout = .compact

    func makeBody(configuration: Configuration) -> some View {
        SlotActionButtonBody(configuration: configuration, kind: kind, layout: layout)
    }
}

private struct SlotActionButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let kind: SlotActionButtonStyle.Kind
    let layout: SlotActionButtonStyle.Layout

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var isDangerActive: Bool {
        if case .destructive = kind { return isHovering || configuration.isPressed }
        return false
    }

    /// 是否用反相配色。**只影响颜色**，不再影响尺寸（尺寸看 `layout`）。
    private var isCTA: Bool {
        if case .cta = kind { return true }
        return false
    }

    private var isHero: Bool { layout == .hero }

    private var backgroundColor: Color {
        guard isEnabled else {
            return AppTheme.actionButtonDisabledBackground
        }
        switch kind {
        case .editable:
            return isHovering || configuration.isPressed ? AppTheme.minimalCTAFill : AppTheme.softButtonBackground
        case .accent(let color):
            return color
        case .cta:
            return AppTheme.minimalCTAFill
        case .destructive:
            if isDangerActive {
                return AppTheme.actionButtonDangerActiveBackground
            }
            return AppTheme.actionButtonDangerIdleBackground
        }
    }

    private var foregroundColor: Color {
        guard isEnabled else { return .secondary }
        switch kind {
        case .editable:
            return isHovering || configuration.isPressed ? AppTheme.minimalCTAInk : AppTheme.minimalControlInk
        case .accent:
            // Both themes use dark ink to preserve contrast over the vivid slot colors.
            return AppTheme.actionButtonAccentText
        case .cta:
            return AppTheme.minimalCTAInk
        case .destructive:
            // 深色：白字；浅色：激活时红字、静息时深灰字。
            return isDangerActive ? dangerActiveText : AppTheme.actionButtonDangerIdleText
        }
    }

    /// 按钮顶部的高光描边。
    ///
    /// 多彩模式是压在鲜亮槽位色上的一道白，作用是让塑料质感的按钮「鼓」起来。简洁模式不要这种
    /// 拟物高光：中性灰底上的白描边会变成一道脏边，CTA 的白底上更是直接看不见却拉低了纯度。
    /// 于是简洁模式改用一道与卡片同源的细边框（CTA 自身对比度已经够强，不需要边框）。
    private var strokeColor: Color {
        return isCTA ? .clear : AppTheme.subtleBorder
    }

    /// 按钮自身的彩色投影。简洁模式一律取消——那是「按钮在发光」，与中性克制的目标相反。
    private var dropShadowColor: Color {
        .clear
    }

    /// 浅色模式下 hover 时把强调色按钮压暗一点。
    /// v2.10.93: 原实现读 `@Environment(\.colorScheme)`，那会让整棵按钮子树在切主题时被迫重算；
    /// 改为在需要时直接问当前 appearance（一次布尔判断，不建立视图依赖）。
    private var backgroundBrightness: Double {
        guard !AppTheme.isDarkAppearance, isHovering else { return 0 }
        if case .accent = kind { return -0.04 }
        return 0
    }

    /// 危险操作激活态文字：深色白字、浅色红字。
    private var dangerActiveText: Color {
        AppTheme.isDarkAppearance ? AppTheme.onAccentText : AppTheme.danger
    }

    var body: some View {
        configuration.label
            // 字号 / 内边距 / 高度**只看 layout**，与皮肤和配色无关 —— 这是 hotfix19 的全部要点：
            // 同一枚「保存到槽位 N」在多彩与简洁下必须一样大，差别只在颜色。
            .font(.system(size: isHero ? 13 : 12, weight: .bold))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity,
                   minHeight: isHero ? 44 : 36,
                   maxHeight: isHero ? .infinity : 36)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(backgroundColor)
                    .brightness(backgroundBrightness)
                    .overlay(alignment: .top) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(strokeColor, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                    .shadow(
                        color: dropShadowColor,
                        radius: configuration.isPressed ? 1 : 4,
                        y: configuration.isPressed ? 0 : 2
                    )
                    .allowsHitTesting(false)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(isEnabled ? 1 : 0.68)
            .offset(y: configuration.isPressed ? 1 : 0)
            .animation(reduceMotion ? nil : Anim.interactive, value: configuration.isPressed)
            .animation(reduceMotion ? nil : Anim.interactive, value: isHovering)
            .onHover { isHovering = $0 }
    }
}

// MARK: - v2.7.27 SlotContent Text Edit Helpers

// v2.10.90 (perf): `isHTMLContent` 的记忆化缓存。
//
// 它原本每次求值都要 `(plainText ?? preview).lowercased()` —— 对全文做一次**完整拷贝 + 大小写折叠**，
// 再跑三次 `contains`。而它在卡片 body 路径上被反复触发：`canEditContent` 直接调它一次，若为 false 还会
// 走 `isPlainEditableText`，后者内部**又**调一次；`editActionTitle` 再走一遍 `canEditContent` →
// 一次卡片 body 求值最多 4 次全文 lowercased()。hover 会重算整张卡片 body，编辑长文本时更是每个字符
// 都要重来一轮，正好落在最需要跟手的两条路径上。
//
// 沿用本项目既有做法（`SlotContent.preview` / `plainText` 已用同款 NSCache），以
// `contentId::updatedAt` 为键——内容一变键就变，不会读到过期结果。
private let slotIsHTMLCache: NSCache<NSString, NSNumber> = {
    let cache = NSCache<NSString, NSNumber>()
    cache.countLimit = 500
    return cache
}()

private extension SlotContent {
    var isHTMLContent: Bool {
        let key = "\(contentId)::\(updatedAt)::isHTML" as NSString
        if let cached = slotIsHTMLCache.object(forKey: key) { return cached.boolValue }
        let result = computeIsHTMLContent()
        slotIsHTMLCache.setObject(NSNumber(value: result), forKey: key)
        return result
    }

    private func computeIsHTMLContent() -> Bool {
        if let htmlSource, !htmlSource.isEmpty { return true }
        if let url = primaryFileURL, ["html", "htm"].contains(url.pathExtension.lowercased()) { return true }
        let raw = (plainText ?? preview).lowercased()
        return raw.contains("<html") || raw.contains("<!doctype html") || raw.contains("<body")
    }
    var htmlEditableValue: String { htmlSource ?? plainText ?? preview }
    var isPlainEditableText: Bool {
        // ATT-2 (v2.10.32): use the cheap `hasImage` type check instead of `inlineImage`.
        // This is evaluated in the card's actionRow body on every render; `inlineImage`
        // would fully decode a pasted image on the main thread. That used to be masked
        // because the grid thumbnail warmed the full-res cache, but the grid now decodes
        // only a downsampled thumbnail (see decodedInlineThumbnail), so reading
        // `inlineImage` here would re-introduce a main-thread full decode.
        primaryFileURL == nil && !hasImage && !isHTMLContent && !preview.hasPrefix("[图片") && !preview.hasPrefix("[文件") && !preview.hasPrefix("[富文本]")
    }
    // 空槽保存计划 P2：空白文本编辑初值必须是 ""，不能把 "(空)" 占位填进正文。
    var editableTextValue: String { isBlankText ? "" : (plainText ?? preview) }
}

// MARK: - v2.7.23 Inline Video Preview

private struct InlineSlotVideoPreview: View {
    let url: URL
    let contentKey: String
    @State private var player: AVPlayer?
    @State private var poster: (key: String, image: NSImage)?
    @State private var playerKey: String?
    @State private var requestedPosterKey: String?

    var body: some View {
        ZStack {
            // v2.7.35: match image thumbnail background instead of hard black.
            Color(NSColor.controlBackgroundColor).opacity(0.55)

            if let poster, poster.key == contentKey {
                SlotThumbnailAmbient(image: poster.image, contentKey: contentKey)
            }

            if let player, playerKey == contentKey {
                SafeInlineAVPlayerView(player: player)
                    .padding(0)
            } else if let poster, poster.key == contentKey {
                Image(nsImage: poster.image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "film")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(.secondary.opacity(0.85))
                    AppLocalizedText("视频")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            VStack {
                Spacer()
                HStack {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .bold))
                    AppLocalizedText("点击预览")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundColor(AppTheme.onAccentText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.black.opacity(0.38)))
                .padding(.bottom, 7)
            }
        }
        .frame(maxWidth: .infinity)
        // v2.9.18: 与图片/文本缩略图一致，视频预览也改自适应高度填满灰框。
        .frame(minHeight: 120, idealHeight: 160, maxHeight: .infinity)
        .task(id: contentKey) {
            if playerKey != contentKey {
                player?.pause()
                player = nil
                playerKey = nil
            }
            do {
                try await Task.sleep(nanoseconds: 180_000_000)
                try Task.checkCancellation()
                loadPosterIfNeeded()
                guard player == nil else { player?.play(); return }
                let p = AVPlayer(url: url)
                p.isMuted = true
                player = p
                playerKey = contentKey
                p.play()
            } catch is CancellationError {
                return
            } catch {
                return
            }
        }
        .onDisappear {
            player?.pause()
            player = nil
            playerKey = nil
            requestedPosterKey = nil
        }
    }

    private func loadPosterIfNeeded() {
        let key = contentKey
        guard poster?.key != key else { return }
        requestedPosterKey = key
        ThumbnailProvider.shared.thumbnail(
            for: url,
            cacheKey: key + "::video-card-poster",
            size: CGSize(width: 420, height: 240)
        ) { image, _ in
            if requestedPosterKey == key, let image { poster = (key, image) }
        }
    }
}

private struct SafeInlineAVPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        // v2.7.34: show the complete video composition in the card thumbnail.
        // resizeAspectFill cropped faces/edges and made the thumbnail look incomplete.
        view.videoGravity = .resizeAspect
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player { nsView.player = player }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player?.pause()
        nsView.player = nil
    }
}

// MARK: - v2.7.28 Refined Drop UX

private struct DropImportOverlay: View {
    let slot: Int

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: AppTheme.slotCardCornerRadius, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.slotCardCornerRadius, style: .continuous)
                        .fill(AppTheme.minimalControlInk.opacity(0.08))
                )

            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(AppTheme.minimalControlInk.opacity(0.16))
                        .frame(width: 46, height: 46)
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(AppTheme.minimalControlInk)
                }

                VStack(spacing: 3) {
                    AppLocalizedText("松开导入到槽位 %ld", slot)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.primary)
                    AppLocalizedText("图片、视频、PDF、文件夹")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 18)
        }
    }
}
