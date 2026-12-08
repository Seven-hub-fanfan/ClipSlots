import SwiftUI
import ClipSlotsKit

private func baTaskSource(_ id: String) -> String {
    if let model = ByteArtistModelSelection(id: id) { return "BA 模型：\(model.modelID) · \(model.modeTitle)" }
    return "BA 工作流：\(id)"
}

/// 生成操作保持屏幕字号；提示词编辑和媒体预览可以同时进行。
struct CanvasNodeComposer<Controls: View>: View {
    private typealias TapSkin = CanvasSkin
    let node: CanvasNode
    let text: String
    let editing: Bool
    let inputCount: Int
    var inputSummary: String? = nil
    var inputDetail: String = ""
    let referenceNodes: [CanvasNode]
    let referenceMedia: [String: SlotContent.SlotAttachment]
    let inputAttachments: [SlotContent.SlotAttachment]
    let slotImageCounts: [String: Int]
    var upstreamPromptIDs: Set<String> = []
    let onReference: (CanvasNode) -> Void
    let onInputPreview: (SlotContent.SlotAttachment) -> Void
    let onBegin: () -> Void
    let onCommit: (String) -> Void
    let onCancel: () -> Void
    let onInputs: () -> Void
    let onManageInputs: () -> Void
    let onRecover: (() -> Void)?
    var onRestart: (() -> Void)? = nil
    var cinemaGuideSize: CGSize = .init(width: 760, height: 650)
    var cinemaGuideExpanded = false
    var cinemaTools: [CanvasFilmTool] = []
    var onToggleCinemaGuide: () -> Void = {}
    var onApplyCinemaOptics: ((CanvasCinemaOptics) -> Void)? = nil
    var onApplyFilmPreset: (CanvasFilmTool, CanvasFilmPreset?) -> Bool = { _, _ in false }
    @ViewBuilder let controls: () -> Controls
    @State private var draft = ""
    @State private var showingError = false
    @State private var filmTool: CanvasFilmTool?
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    private var language: AppInterfaceLanguage { AppInterfaceLanguage.resolve(languageRaw) }

    var body: some View {
        VStack(spacing: 0) {
            if cinemaGuideExpanded, !cinemaTools.isEmpty {
                CanvasCinemaGuideRibbon(node: node, tools: cinemaTools, onOpen: { filmTool = $0 }) { tool in
                    if tool == .camera { onApplyCinemaOptics?(.init()) }
                    else { _ = onApplyFilmPreset(tool, nil) }
                }
                    .transition(.identity)
            }
            editor
        }
        .foregroundColor(TapSkin.chromeInk)
        .background(TapSkin.cardEmptyFill, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(TapSkin.border, lineWidth: 1)
            .allowsHitTesting(false))
        .filmDirectionSheet(tool: $filmTool, node: node, size: cinemaGuideSize,
                            sourceImages: inputAttachments + referenceNodes.compactMap { referenceMedia[$0.id] },
                            applyOptics: { onApplyCinemaOptics?($0) },
                            applyPreset: onApplyFilmPreset)
        .onAppear { draft = text }
        .onChange(of: text) { if !editing { draft = $0 } }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(action: onInputs) {
                    Image(systemName: "plus")
                        .font(.system(size: 14))
                        .frame(width: 32, height: 32)
                        .background(RoundedRectangle(cornerRadius: 7).fill(TapSkin.subtleFill))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(TapSkin.border))
                }
                .buttonStyle(.plain)
                .localizedHelp("添加参考文件")
                .localizedAccessibilityLabel("添加参考文件")
                .canvasControlRegion("composer-add-input")
                if !referenceNodes.isEmpty || !inputAttachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(referenceNodes) { reference in
                                Button { onReference(reference) } label: {
                                    HStack(spacing: 4) {
                                        if let media = referenceMedia[reference.id] {
                                            CanvasAttachmentPreviewImage(attachment: media, maxPixel: 80)
                                                .frame(width: 32, height: 32)
                                                .background(TapSkin.subtleFill)
                                                .clipShape(RoundedRectangle(cornerRadius: 7))
                                                .overlay(alignment: .bottomTrailing) {
                                                    if media.canvasIsVideoLike {
                                                        Image(systemName: "play.fill")
                                                            .font(.system(size: 7))
                                                            .foregroundColor(.white)
                                                            .padding(3)
                                                            .background(Circle().fill(.black.opacity(0.6)))
                                                            .padding(2)
                                                    }
                                                }
                                                .canvasControlRegion("composer-reference-media-\(reference.id)-\(media.id.uuidString)")
                                        } else {
                                            Image(systemName: reference.kind.symbolName)
                                                .frame(width: 32, height: 32)
                                        }
                                        if reference.kind == .slot {
                                            let count = slotImageCounts[reference.id] ?? 0
                                            let includesText = upstreamPromptIDs.contains(reference.id)
                                            AppLocalizedText(
                                                includesText ? (count > 0 ? "文本 · %ld 图" : "文本")
                                                    : (count > 0 ? "槽位 · %ld 图" : "槽位"), count)
                                                .lineLimit(1)
                                                .padding(.trailing, 8)
                                        }
                                    }
                                    .font(.system(size: 11))
                                    .background(RoundedRectangle(cornerRadius: 7).fill(TapSkin.nodeAccent(reference.kind).opacity(0.12)))
                                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(TapSkin.border))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .localizedHelp("查看引用%@", AppInterfaceStrings.text(reference.kind == .slot ? "槽位" : (reference.kind == .text ? "文本" : (reference.kind == .image ? "图片" : "视频")), language: language))
                                .localizedAccessibilityLabel("连接的%@", AppInterfaceStrings.text(reference.kind.displayName, language: language))
                                .canvasControlRegion("composer-reference-\(reference.id)")
                            }
                            ForEach(inputAttachments) { attachment in
                                Button { onInputPreview(attachment) } label: {
                                    CanvasAttachmentPreviewImage(attachment: attachment, maxPixel: 80)
                                        .frame(width: 32, height: 32)
                                        .background(RoundedRectangle(cornerRadius: 7).fill(TapSkin.subtleFill))
                                        .clipShape(RoundedRectangle(cornerRadius: 7))
                                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(TapSkin.border))
                                }
                                .buttonStyle(.plain)
                                .localizedHelp("入参：%@", attachment.name)
                                .localizedAccessibilityLabel("参考文件 %@", attachment.name)
                                .canvasControlRegion("composer-input-\(attachment.id.uuidString)")
                            }
                        }
                    }.frame(height: 32)
                }
                if inputCount > 0 || inputSummary != nil {
                    Text(verbatim: inputSummary ?? AppInterfaceStrings.format("%ld 张参考图", language: language, arguments: [inputCount]))
                        .font(.system(size: 11)).foregroundColor(TapSkin.chromeInkDim)
                        .lineLimit(1)
                        .help(inputDetail)
                }
                Button(action: onManageInputs) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12))
                        .frame(width: 28, height: 32)
                }
                .buttonStyle(.plain)
                .localizedHelp("管理入参文件")
                .localizedAccessibilityLabel("管理入参文件")
                Spacer()
                if case .failed(let reason) = node.state {
                    Button(localized: "错误详情") { showingError = true }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundColor(.orange)
                        .popover(isPresented: $showingError) {
                            VStack(alignment: .leading, spacing: 12) {
                                AppLocalizedText("生成失败").font(.headline)
                                ScrollView { Text(reason).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                                    .frame(maxHeight: 200)
                                AppLocalizedText(node.taskId == nil ? "检查提示词、参考文件及模型设置后重试。" : "任务已提交，可先继续查询结果；重新生成会提交新任务。")
                                    .font(.caption).foregroundColor(.secondary)
                                Button(localized: "复制诊断信息") {
                                    NSPasteboard.general.clearContents()
                                    let source = node.generationTask?.context.provider == .byteartist
                                        ? baTaskSource(node.generationTask?.capabilityID ?? node.byteArtist.workflowID)
                                        : "Crate 模型：" + node.model
                                    let diagnostic = node.generationDiagnostic
                                    NSPasteboard.general.setString("ClipFlow \(AppVersion.current)\n\(source)\n任务：\(node.taskId ?? "未提交")\n阶段：\(diagnostic?.stage ?? "")\n远端状态：\(diagnostic?.rawStatus ?? "")\nrequest_id：\(diagnostic?.requestID ?? "")\nlog_id：\(diagnostic?.logID ?? "")\n\(reason)", forType: .string)
                                }
                            }.padding(16).frame(width: 360)
                        }
                }
                if let diagnostic = node.generationDiagnostic,
                   case .idle = node.state, node.generationTask?.context.provider == .byteartist {
                    Text(diagnostic.message ?? diagnostic.stageLabel)
                        .font(.system(size: 10)).foregroundColor(TapSkin.chromeInkDim).lineLimit(2)
                }
                if let onRecover {
                    Button(localized: "取回结果", action: onRecover)
                        .buttonStyle(.plain).font(.system(size: 11))
                }
                if let onRestart {
                    Button(localized: "重新生成", action: onRestart)
                        .buttonStyle(.plain).font(.system(size: 11))
                        .localizedHelp("使用当前参数提交新任务")
                }
                if !cinemaTools.isEmpty {
                    CanvasCinemaGuideTrigger(expanded: cinemaGuideExpanded, action: onToggleCinemaGuide)
                }
            }
            CanvasPromptEditor(text: $draft, font: .systemFont(ofSize: 13),
                               onCommit: { onCommit(draft) },
                               onCancel: { draft = text; onCancel() },
                               onBlur: { onCommit(draft) },
                               autoFocus: editing,
                               placeholder: AppInterfaceStrings.text(node.kind == .text ? "描述画面想法，优化为生图提示词" : "描述任何你想要生成的内容", language: language),
                               onFocus: { if !editing { onBegin() } })
            .frame(height: 82)
            .tapCursor(.iBeam)
            controls()
        }
        .padding(16)
    }
}

extension CanvasWorkspaceView {
    var cinemaCameraPanelSize: CGSize {
        CGSize(width: min(1020, max(340, canvasContentViewport.width - 24)),
               height: min(720, max(400, viewSize.height - 58)))
    }

    private func isCinemaGuideExpanded(for node: CanvasNode) -> Bool {
        node.supportsCinemaGuidance && node.filmGuideCollapsed != true
    }

    func filmTools(for node: CanvasNode) -> [CanvasFilmTool] {
        let schema = node.modelProfileID.flatMap { id in
            ModelWorkspaceStore.shared.document.profiles.first(where: { $0.id == id })?.cliInputSchema
        }
        let supportsCamera = schema?.objectValue?["properties"]?.objectValue?["cameraControl"]?.boolValue == true
        return node.cinemaTools(imageCameraSupported: supportsCamera)
    }

    func videoInputSummary(_ node: CanvasNode, rendering: Bool = false) -> (title: String, detail: String)? {
        guard node.kind == .video else { return nil }
        let inputs = rendering ? renderPlan(for: node).edgeInputs : resolveEdgeInputs(for: node)
        let own = rendering ? renderImagePaths(for: node) : inputImagePaths(for: node)
        let model = modelCatalog.videoModels.first { $0.id == node.model }
        let frames = CanvasEdgeInputs.videoFrames(edgeInputs: inputs, slotImages: own, model: model)
        let used = Set([frames.first, frames.last].compactMap { $0 } + frames.references)
        let all = CanvasEdgeInputs.imageReferences(edgeInputs: inputs, slotImages: own)
        let excluded = all.filter { !used.contains($0) }.count
        let roles = [
            frames.first == nil ? nil : AppInterfaceStrings.text("首帧 1"),
            frames.last == nil ? nil : AppInterfaceStrings.text("尾帧 1"),
            frames.references.isEmpty ? nil : AppInterfaceStrings.format("参考 %ld", arguments: [frames.references.count])
        ].compactMap { $0 }.joined(separator: " · ")
        let title = (roles.isEmpty ? AppInterfaceStrings.text("无图片入参") : roles)
            + (excluded > 0 ? AppInterfaceStrings.format(" · %ld 图未使用", arguments: [excluded]) : "")
        let detail = (roles.isEmpty ? AppInterfaceStrings.text("无图片入参") : roles)
            + (excluded > 0 ? AppInterfaceStrings.format("。当前模型的互斥规则或数量限制排除了 %ld 张图片。", arguments: [excluded]) : AppInterfaceStrings.text("。"))
            + AppInterfaceStrings.text("点击连线可调整首帧、尾帧或参考图角色。")
            + (model == nil ? AppInterfaceStrings.text("模型目录尚未加载，暂保留全部图位。") : "")
        return (title, detail)
    }
    var canvasContentViewport: CGRect {
        CGRect(x: sidebarWidth + 12, y: 58,
               width: max(100, viewSize.width - sidebarWidth - 24),
               height: max(100, viewSize.height - (footerControlsStacked ? 176 : 124)))
    }

    var footerControlsStacked: Bool { viewSize.width - sidebarWidth < 540 }
    var navigationChromeFrame: CGRect {
        CGRect(x: sidebarWidth + 14, y: viewSize.height - 56, width: 241, height: 40)
    }
    var footerToolbarFrame: CGRect {
        let left = sidebarWidth
        let preferred = left + (viewSize.width - left) / 2
        let center = footerControlsStacked ? viewSize.width - 14 - 90
            : min(viewSize.width - 80 - 90, max(preferred, navigationChromeFrame.maxX + 12 + 90))
        let lift: CGFloat = footerControlsStacked
            ? (showMiniMap && viewSize.width - sidebarWidth < 434 ? CanvasReplicaGeometry.mapSize.height + 24 : 52)
            : 0
        return CGRect(x: center - 90, y: viewSize.height - 60 - lift,
                      width: 180, height: 44)
    }

    var visibleNodes: [CanvasNode] {
        let hidden = canvas.piledMemberIDs
        return canvas.nodes.filter {
            !hidden.contains($0.id) && (editingNodeId == $0.id || draggingIds.contains($0.id) ||
                pileLanding?.starts[$0.id] != nil ||
                CanvasInteractionGeometry.isVisible(screenFrame(of: $0),
                                                    viewport: CGRect(origin: .zero, size: viewSize)))
        }
    }

    var composerNode: CanvasNode? {
        if let selected = canvas.soleSelectedNode { return selected }
        guard let edge = canvas.edges.first(where: { $0.id == canvas.selectedEdgeId }),
              let source = canvas.node(id: edge.fromNodeId), let target = canvas.node(id: edge.toNodeId),
              CanvasEdgeGraph.acceptsTextPrompt(from: source, to: target, role: edge.role) else { return nil }
        return target
    }

    var composerFrame: CGRect? {
        guard let node = composerNode, !node.isMediaSource,
              !node.kind.isRetired, node.kind.cardForm != .tool || node.hasToolComposer,
              addMenu == nil, linkDrag == nil, draggingNodeId == nil, inputFilesNodeId == nil else { return nil }
        let audioReferences = node.hasToolComposer && (!canvas.incomingEdges(of: node.id).isEmpty || !node.inputAttachmentIds.isEmpty)
        let audioHeight = audioComposerExpanded ? min(600, max(218, canvasContentViewport.height * 0.88))
            : (audioReferences ? 244.0 : 218.0)
        let baseHeight = [.text, .slot].contains(node.kind) ? textComposerHeight
            : node.hasToolComposer ? audioHeight : 204
        let height = baseHeight + (isCinemaGuideExpanded(for: node) ? CanvasCinemaGuideRibbon.height : 0)
        let width = node.hasToolComposer ? (audioComposerExpanded ? 800.0 : 762.0)
            : max(640, min(900, screenFrame(of: node).width + 48))
        let size = CGSize(width: min(width, canvasContentViewport.width), height: height)
        return CGRect(origin: CanvasInteractionGeometry.panelOrigin(node: screenFrame(of: node),
                       panel: size, viewport: canvasContentViewport), size: size)
    }

    @ViewBuilder var composerOverlay: some View {
        let presentation = composerNode.flatMap { node in
            composerFrame.map { CanvasFloatingSnapshot(project: canvas.activeProjectId, node: node, frame: $0) }
        }
        CanvasFloatingRetainer(item: presentation, bottom: true) { snapshot in
            let node = snapshot.node, frame = snapshot.frame
            let usesTextComposer = [.text, .slot].contains(node.kind)
            let isComposing = usesTextComposer ? composingNodeId == node.id : editingNodeId == node.id
            let guideExpanded = isCinemaGuideExpanded(for: node)
            let tools = filmTools(for: node)
            let edges = canvas.incomingEdges(of: node.id).filter { $0.fromNodeId != node.generationSourceID }
            let references = edges.compactMap { canvas.node(id: $0.fromNodeId) }
            CanvasRenderBoundary(key: .init(
                node: node, selected: true, editing: isComposing,
                hovered: false, textVisible: true, slotRevision: 0,
                contentRevision: contentSnapshots.entry(node)?.revision ?? 0, currentGroup: store.currentSpecialSlotId,
                currentContentId: node.groupId == store.currentSpecialSlotId ? store.slots[node.slot]?.contentId : nil,
                path: videoInputSummary(node, rendering: true)?.detail ?? "",
                referenceNodes: references, referenceEdges: edges,
                referenceContentRevisions: references.map { contentSnapshots.entry($0)?.revision ?? 0 },
                cinemaGuideSize: node.supportsCinemaGuidance ? cinemaCameraPanelSize : nil,
                cinemaGuideExpanded: guideExpanded
            )) {
                // 沿用主卡片的媒体选择与缩略图缓存；上游身份变化才重读内容。
                let media = Dictionary(references.compactMap { reference in
                    reference.kind == .text ? nil : renderMedia(of: reference).map { (reference.id, $0) }
                }, uniquingKeysWith: { first, _ in first })
                if usesTextComposer {
                    CanvasTextComposer(document: store.canvasTextDocument(groupID: node.groupId, slot: node.slot,
                        renderContent: contentSnapshots.entry(node)?.content, rendering: true),
                        node: node, editing: isComposing,
                        maximumEditorHeight: max(112, min(280, canvasContentViewport.height - 160)),
                        onBegin: { editingNodeId = nil; composingNodeId = node.id },
                        onEnd: { composingNodeId = nil },
                        onPolish: {
                            inputRouter.anchorView?.window?.makeFirstResponder(nil)
                            startTextGeneration(node)
                        },
                        onStop: { canvas.stopGeneration(node) },
                        onHeightChange: { textComposerHeight = $0 },
                        onModelSelection: { id in
                            if node.kind == .slot {
                                canvas.updateNode(id: node.id) { $0.slotTextModelProfileID = id }
                            } else {
                                canvas.updateNode(id: node.id) { $0.modelProfileID = id }
                            }
                            canvas.flushSave()
                        })
                } else if node.hasToolComposer {
                    CanvasToolComposer(
                        session: CanvasToolWindows.shared.session(node: node, canvas: canvas, store: store,
                            attachments: renderAttachments(for: node)),
                        canvas: canvas, references: references, window: inputRouter.anchorView?.window,
                        onUpload: { addInputFiles(node) },
                        onPickReference: { beginAudioReferencePick(node) },
                        onShowInputs: { openInputFiles(node) },
                        height: frame.height,
                        pickingReference: audioReferenceTarget == node.id, expanded: $audioComposerExpanded)
                        .frame(height: frame.height)
                } else {
                let plan = renderPlan(for: node)
                let inputBindings = plan.effectiveBindings(targetNodeID: node.id)
                let slotCounts = inputBindings.reduce(into: [String: Int]()) { result, binding in
                    if binding.path != nil { result[binding.sourceNodeID, default: 0] += 1 }
                }
                CanvasNodeComposer(node: node, text: renderText(for: node),
                               editing: isComposing,
                               inputCount: CanvasEdgeInputs.imageReferences(edgeInputs: plan.edgeInputs,
                                                                           slotImages: renderImagePaths(for: node)).count,
                               inputSummary: videoInputSummary(node, rendering: true)?.title,
                               inputDetail: videoInputSummary(node, rendering: true)?.detail ?? "",
                               referenceNodes: references, referenceMedia: media,
                               inputAttachments: renderInputAttachments(for: node),
                               slotImageCounts: slotCounts,
                               upstreamPromptIDs: Set(plan.fragments.map(\.sourceNodeID)),
                               onReference: { reference in
                                   endInlineEditing()
                                   canvas.select(id: reference.id, additive: false)
                                   if !canvasContentViewport.intersects(screenFrame(of: reference)) { _ = handleKeyAction(.fitSelection) }
                               },
                               onInputPreview: { attachment in
                                   if attachment.canvasIsImageLike || attachment.canvasIsVideoLike {
                                       openFullscreen(node, attachment: attachment)
                                   } else { openInputFiles(node) }
                               },
                               onBegin: {
                                   if node.kind == .text {
                                       editingNodeId = nil
                                       composingNodeId = node.id
                                   } else { beginEdit(node) }
                               },
                               onCommit: {
                                   if node.kind == .text {
                                       canvas.setTextGenerationPrompt(id: node.id, text: $0)
                                       composingNodeId = nil
                                   } else { commitEdit(node, text: $0) }
                               },
                               onCancel: { editingNodeId = nil; composingNodeId = nil },
                               onInputs: { addInputFiles(node) },
                               onManageInputs: { openInputFiles(node) },
                               onRecover: node.needsGenerationRecovery ? { _ = recoverGeneration(node) } : nil,
                               onRestart: {
                                   inputRouter.anchorView?.window?.makeFirstResponder(nil)
                                   if let latest = canvas.node(id: node.id) { generateAdjacentResults(latest) }
                               },
                               cinemaGuideSize: cinemaCameraPanelSize,
                               cinemaGuideExpanded: guideExpanded,
                               cinemaTools: tools,
                               onToggleCinemaGuide: {
                                   canvas.setFilmGuideCollapsed(id: node.id, createdAt: node.createdAt,
                                                                collapsed: guideExpanded)
                               },
                               onApplyCinemaOptics: tools.contains(.camera) ? { settings in
                                   canvas.updateCinemaOptics(id: node.id, createdAt: node.createdAt, settings: settings)
                               } : nil,
                               onApplyFilmPreset: { tool, preset in
                                   canvas.setFilmPreset(id: node.id, createdAt: node.createdAt, tool: tool, preset: preset)
                               }
                ) {
                    nodeActions(node)
                }
                }
            }
            .equatable()
            .id("\(canvas.activeProjectId):\(node.id):\(node.createdAt)")
            .frame(width: frame.width)
            .fixedSize(horizontal: false, vertical: true)
            .canvasControlRegion("composer")
            .offset(x: frame.minX, y: frame.minY)
            // A generation panel owns its visible rectangle, including areas
            // overlapping media cards. Pointer/focus routing uses the same rule.
        }
        .id(canvas.activeProjectId)
        .zIndex(40)
    }

    func nodeActions(_ node: CanvasNode) -> some View {
        CanvasNodeActionBar(node: node, canvas: canvas, catalog: CrateModelCatalogStore.shared,
                            upstreamCount: canvas.incomingEdges(of: node.id).count,
                            onRun: {
                                inputRouter.anchorView?.window?.makeFirstResponder(nil)
                                if let latest = canvas.node(id: node.id) {
                                    if latest.needsGenerationRecovery { _ = recoverGeneration(latest) }
                                    else { generateAdjacentResults(latest) }
                                }
                            },
                            onSpawnDownstream: { spawnDownstream(from: node) },
                            onRevealAsset: { revealAsset($0) },
                            canArchive: canArchiveToLibrary(node),
                            onArchive: { archiveNodeToLibrary(node) },
                            onOpenFullscreen: renderMedia(of: node).map { media in
                                { openFullscreen(node, attachment: media) }
                            },
                            onCopyText: copyTextAction(for: node))
    }
}
