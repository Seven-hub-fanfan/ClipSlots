import SwiftUI
import AppKit
import ClipSlotsKit

/// 画布右侧属性面板（v2.11.7 hotfix19）。
///
/// ## 为什么现在才有它
///
/// 用户反馈「无法保存字体」。在此之前画布**根本没有字体入口** —— 节点正文写死
/// `.font(.system(size: 10))`。所以这个 bug 的修复是两件事叠在一起：给模型加可持久化的
/// `fontName / fontSize`（`CanvasNode`），再给一个真正写回 store 的面板（本文件）。
///
/// ## 只在单选时出现
///
/// 多选时改字体只有两种可能：只改一个（用户会以为没生效），或者全改（等于偷偷批量改）。
/// 两种都比「面板不出现」更糟，所以由 `CanvasStore.soleSelectedNode` 把关。
///
/// ## 写回路径
///
/// 一律走 `canvas.updateNodeStyle`（内部 `commit`，进撤销栈），**不碰 `updateNode`** ——
/// 后者只落盘不记历史，用它改字体的症状是「改完 Cmd+Z 撤不掉」。
struct CanvasInspectorPanel: View {
    private typealias TapSkin = CanvasSkin
    private typealias AppTheme = CanvasTheme
    @ObservedObject var canvas: CanvasStore
    let node: CanvasNode
    var cinemaGuideSize: CGSize = .init(width: 760, height: 650)
    var cinemaTools: [CanvasFilmTool] = []
    var maximumHeight: CGFloat = 640

    /// 模型目录。进程级共享（理由见 `CrateModelCatalogStore` 的类型注释：面板随选中节点重建，
    /// 状态放这里才不会每点一个节点就重跑一次 `crate model list`）。
    @ObservedObject private var catalog = CrateModelCatalogStore.shared
    @State private var showingModels = false
    @State private var showingRatios = false
    @State private var filmTool: CanvasFilmTool?

    /// 数据里存着、但本机没装的字体。单独列出来是为了给它一个 tag ——
    /// 否则 Picker 找不到匹配 selection 的 tag 会**显示空白**，看起来正好像「设置没保存」。
    private var missingCurrentFamily: String? {
        guard let current = node.fontName, !current.isEmpty,
              !CanvasFontCatalog.isAvailable(current) else { return nil }
        return current
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.6)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if node.canGenerate {
                        generationSection
                        Divider().opacity(0.4)
                    }
                    if !cinemaTools.isEmpty {
                        cinemaSection
                        Divider().opacity(0.4)
                    }
                    fontSection
                    Divider().opacity(0.4)
                    infoSection
                }
                .padding(10)
            }
        }
        .frame(width: 208)
        .frame(maxHeight: maximumHeight)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppTheme.canvasChromeSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.subtleBorder, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(color: AppTheme.cardShadow(isEmpty: false), radius: 12, x: 0, y: 4)
        .filmDirectionSheet(tool: $filmTool, node: node, size: cinemaGuideSize, sourceImages: [],
                            applyOptics: { canvas.updateCinemaOptics(id: node.id, createdAt: node.createdAt, settings: $0) },
                            applyPreset: { canvas.setFilmPreset(id: node.id, createdAt: node.createdAt, tool: $0, preset: $1) })
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(AppTheme.chromeAccentInk)
            AppLocalizedText("节点属性")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(AppTheme.canvasChromeInk)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var cinemaSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            sectionTitle("影视指导")
            ForEach(cinemaTools) { category in
                Button {
                    filmTool = category
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: category.icon).frame(width: 14)
                        AppLocalizedText(category.title).fontWeight(.semibold)
                        Spacer(minLength: 4)
                        if category == .camera, let rig = node.libTVCamera {
                            Text(verbatim: rig.title).lineLimit(1)
                        } else if category == .camera, let settings = node.cinemaOptics {
                            let exposure = [settings.focalLength?.title, settings.aperture?.title]
                                .compactMap { $0 }.joined(separator: " · ")
                            if !exposure.isEmpty {
                                Text(verbatim: exposure).lineLimit(1)
                            } else if let body = settings.body {
                                Text(verbatim: body.title).lineLimit(1)
                            } else if let lens = settings.lens {
                                AppLocalizedText(lens.title).lineLimit(1)
                            }
                        } else if let preset = node.filmDirection?[category] {
                            Text(verbatim: preset.name).lineLimit(1)
                        } else {
                            AppLocalizedText("自动")
                        }
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(TapSkin.chromeInk)
                    .padding(.horizontal, 7)
                    .frame(height: 27)
                    .background(TapSkin.subtleFill, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(TapSkin.border)
                        .allowsHitTesting(false))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .localizedAccessibilityLabel(category.title)
                .accessibilityIdentifier("canvas-cinema-inspector-\(category.controlID)")
            }
        }
    }

    // MARK: 出图参数（v2.11.18）
    //
    // 在此之前模型写死 seedream45、比例写死 1:1，参数栏是只读的两行字 —— 也就是"能生图，但只能
    // 生一种图"。这一段把它们变成选择器，选项**全部来自 CLI 现问的模型目录**，理由见
    // `CrateModelCatalog`（各模型的比例选项互不相同，还有一类模型压根不吃 ratio）。

    private var generationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("生成来源")
            CanvasGenerationSourceControls(node: node, canvas: canvas, crateCatalog: catalog, compact: true)
            if node.generationSourceLane == .crate { crateGenerationSection }
            else {
                Picker(localized: "生成次数", selection: Binding(get: { node.count },
                    set: { canvas.updateNodeGeneration(id: node.id, count: $0) })) {
                    ForEach(1...4, id: \.self) { AppLocalizedText("%@ 次", String($0)).tag($0) }
                }.pickerStyle(.segmented)
            }
        }
    }

    private var crateGenerationSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                sectionTitle(isVideoNode ? "视频模型" : "出图模型")
                Spacer(minLength: 0)
                if catalog.isLoading {
                    CreativeLoadingMark().frame(width: 20, height: 20)
                } else {
                    // 手动刷新的用途很具体：用户刚在终端 `crate auth login` 完，或者刚上线了新模型。
                    // 没有它，只能等 10 分钟软过期或重启 App。
                    Button { catalog.reload() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(AppTheme.chromeAccentInk)
                    }
                    .buttonStyle(.plain)
                    .localizedHelp("重新读取模型列表")
                }
            }

            Button { showingRatios = false; showingModels.toggle() } label: {
                HStack {
                    Text(currentModel?.displayName ?? node.model).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 8))
                }.font(.system(size: 11)).padding(8)
                    .background(TapSkin.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showingModels) {
                CreativeModelPicker(options: availableModels.map(CreativeModelOption.init),
                                    selected: node.model, loading: catalog.isLoading) { id in
                    modelBinding.wrappedValue = id
                    showingModels = false
                }
            }

            if let note = modelNote {
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 9))
                    .foregroundColor(.orange.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }

            sectionTitle(isVideoNode ? "画面比例" : "尺寸")
            Picker(localized: "生成次数", selection: Binding(
                get: { min(4, max(1, node.count)) },
                set: { canvas.updateNodeGeneration(id: node.id, count: $0) })) {
                ForEach(1...4, id: \.self) { AppLocalizedText("%@ 次", String($0)).tag($0) }
            }
            .pickerStyle(.segmented)

            Button { showingModels = false; showingRatios.toggle() } label: {
                HStack {
                    CanvasAspectGlyph(ratio: node.ratio)
                    Text(splitImageSize ? "\(imageSelection.ratio) · \(imageSelection.quality)"
                         : (node.ratio.isEmpty ? "模型默认" : node.ratio)).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 8))
                }.font(.system(size: 11)).padding(8)
                    .background(TapSkin.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!splitImageSize && ratioOptions.isEmpty)
            .accessibilityIdentifier("canvas-inspector-size")
            .canvasParameterPopover(isPresented: $showingRatios) {
                if splitImageSize {
                    CanvasImageSizePicker(selection: imageSelection, model: currentModel) { ratio, quality in
                        CanvasGenerationParamEdits.applyImageSize(ratio: ratio, quality: quality, node: node, canvas: canvas)
                    }
                } else {
                    CanvasAspectPicker(options: ratioOptions, selected: node.ratio) { value in
                        ratioBinding.wrappedValue = value
                    }
                }
            }

            if let note = ratioNote {
                Text(note)
                    .font(.system(size: 9))
                    .foregroundColor(AppTheme.canvasChromeTertiaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if isVideoNode || (!splitImageSize && currentModel?.supportsResolution == true) {
                videoSection
            }
        }
        .onAppear { catalog.loadIfNeeded() }
    }

    // MARK: 视频参数（v2.11.19）
    //
    // 三项都**按模型声明条件出现**，不是"灰掉"：传模型没声明的参数会被 CLI 当场拒收
    // （实测给 seedancePro1 传 generate_audio 直接报 `does not publish parameter`），
    // 一个永远点不动的开关只会让人反复怀疑自己哪里没配对。

    private var videoSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let model = currentModel, model.supportsResolution {
                sectionTitle("分辨率")
                Picker("", selection: resolutionBinding) {
                    if model.resolutionOptions.isEmpty {
                        Text(node.resolution.isEmpty ? "模型默认" : node.resolution).tag(node.resolution)
                    } else {
                        if unlistedResolution {
                            AppLocalizedText("%@（当前）", localizedArguments: { language in [String(describing: (node.resolution))] }).tag(node.resolution)
                        }
                        ForEach(model.resolutionOptions) { opt in
                            Text(opt.label).tag(opt.value)
                        }
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .disabled(model.resolutionOptions.isEmpty)
            }

            if isVideoNode, let model = currentModel, model.supportsDuration, let spec = model.durationSpec {
                sectionTitle("时长")
                Picker("", selection: durationBinding) {
                    // `-1`（交给服务端定）与"不传"是两件事，但对用户是同一个意思："我不指定"。
                    // 所以 UI 只给一个「模型默认」档，值用 0 当哨兵，binding 里翻译成 nil。
                    Text(durationDefaultLabel(model)).tag(0)
                    ForEach(spec.selectableValues, id: \.self) { sec in
                        AppLocalizedText("%@ 秒", localizedArguments: { language in [String(describing: (sec))] }).tag(sec)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)

                if let hint = durationHint(model) {
                    Text(hint)
                        .font(.system(size: 9))
                        .foregroundColor(AppTheme.canvasChromeTertiaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if isVideoNode, let model = currentModel, model.supportsAudio {
                Toggle(isOn: audioBinding) {
                    AppLocalizedText("生成配音 / 音效")
                        .font(.system(size: 10))
                        .foregroundColor(AppTheme.canvasChromeSecondaryInk)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
            }

            // 输入图的语义必须写出来：同一个槽位里的图，第 1 张是首帧、第 2 张是尾帧，
            // 这个顺序约定在界面上看不出来（槽位里只是"几张图"）。
            if isVideoNode, let model = currentModel, model.acceptsVideoImageInput {
                Text(frameHint(model))
                    .font(.system(size: 9))
                    .foregroundColor(AppTheme.canvasChromeTertiaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isVideoNode && currentModel != nil {
                AppLocalizedText("该模型只做文生视频，槽位里的图会被忽略")
                    .font(.system(size: 9))
                    .foregroundColor(AppTheme.canvasChromeTertiaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let model = currentModel, model.requiresImageInput {
                Label(localized: "该模型必须有输入图，空槽位会直接报错", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 9))
                    .foregroundColor(.orange.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var isVideoNode: Bool { node.kind == .video }
    private var splitImageSize: Bool { !isVideoNode && CanvasImageConfiguration.supportsSplit(currentModel) }
    private var imageSelection: CanvasImageConfiguration.Selection {
        CanvasImageConfiguration.selection(ratio: node.ratio, resolution: node.resolution)
    }

    private func durationDefaultLabel(_ model: CrateModelCatalog.ModelInfo) -> String {
        guard let def = model.durationDefault, def > 0 else { return "模型默认" }
        return "模型默认（\(def) 秒）"
    }

    private func durationHint(_ model: CrateModelCatalog.ModelInfo) -> String? {
        guard case .range(_, _, _, let special) = model.durationSpec, special.contains(-1) else { return nil }
        return "该模型支持自动时长，选「模型默认」即交给服务端决定"
    }

    private func frameHint(_ model: CrateModelCatalog.ModelInfo) -> String {
        var parts = ["槽位第 1 张图 = 首帧"]
        if model.supportsLastFrame { parts.append("第 2 张 = 尾帧") }
        // 互斥模型（实测 5/7）不能同时给首尾帧和参考图，多出来的图会被丢掉。
        // 这一句必须写出来：否则用户挂了 5 张图、只生效两张，会以为是 bug。
        if model.framesExcludeReferences {
            parts.append("其余会被忽略（该模型首尾帧与参考图不能共用）")
        } else if model.referenceImageMaxCount > 0 {
            parts.append("其余作参考图（最多 \(model.referenceImageMaxCount) 张）")
        }
        return parts.joined(separator: "，")
    }

    private var unlistedResolution: Bool {
        guard let model = currentModel else { return false }
        return !node.resolution.isEmpty && !model.resolutionOptions.contains { $0.value == node.resolution }
    }

    private var resolutionBinding: Binding<String> {
        Binding(
            get: { node.resolution },
            set: { canvas.updateNodeGeneration(id: node.id, resolution: $0) }
        )
    }

    /// 时长绑定。`0` 是"模型默认"的哨兵值（见 picker 里的注释）—— 不用 `Optional<Int>` 当
    /// selection 是刻意的：SwiftUI 对可选选中值的 tag 匹配要求类型完全一致，`Int?` 的 tag
    /// 写成 `Int` 会静默显示空白，那个症状看起来正好像"设置没保存"（与字体那段同一个坑）。
    private var durationBinding: Binding<Int> {
        Binding(
            get: { node.duration ?? 0 },
            set: { canvas.updateNodeGeneration(id: node.id, duration: .some($0 <= 0 ? nil : $0)) }
        )
    }

    /// 配音开关。默认值取模型自己的倾向（seedance2.5 默认开），所以 nil 时显示成"开"要看模型 ——
    /// 但一旦用户碰过，就写成显式 true/false，不再随模型漂移。
    private var audioBinding: Binding<Bool> {
        Binding(
            get: { node.generateAudio ?? true },
            set: { canvas.updateNodeGeneration(id: node.id, generateAudio: .some($0)) }
        )
    }

    private var availableModels: [CrateModelCatalog.ModelInfo] {
        isVideoNode ? catalog.videoModels : catalog.imageModels
    }

    /// 当前模型在目录里的条目。`nil` = 目录没加载出来，或这个模型已经不在目录里了。
    ///
    /// **限定在本节点这一类里查**（视频节点只认视频模型）：`catalog.model(id:)` 两类都查，
    /// 用它会让视频节点把一个图像模型认成"当前模型"，进而按图像模型的参数表渲染选择器。
    private var currentModel: CrateModelCatalog.ModelInfo? {
        availableModels.first { $0.id == node.model }
    }

    private var ratioOptions: [CrateModelCatalog.RatioOption] { currentModel?.ratioOptions ?? [] }

    /// 当前比例不在选项里（老画布 / 换了模型但值还没落定）。
    private var unlistedRatio: Bool {
        !node.ratio.isEmpty && !ratioOptions.contains { $0.value == node.ratio }
    }

    private var modelNote: String? {
        switch catalog.state {
        case .failed(let reason): return "模型列表读取失败：\(reason)"
        case .loaded where currentModel == nil: return "「\(node.model)」不在当前可用模型里，建议换一个"
        default: return nil
        }
    }

    private var ratioNote: String? {
        if ratioOptions.isEmpty {
            guard let model = currentModel else { return "模型列表未加载，暂时沿用当前尺寸" }
            return model.supportsRatio ? "该模型未提供预设比例" : "该模型按宽高出图，不接受比例预设"
        }
        if unlistedRatio { return "当前值不在该模型的预设里，生成时可能被忽略" }
        return nil
    }

    private var modelBinding: Binding<String> {
        Binding(
            get: { node.model },
            set: { picked in
                CanvasGenerationParamEdits.applyModel(picked, node: node, canvas: canvas, catalog: catalog)
            }
        )
    }

    private var ratioBinding: Binding<String> {
        Binding(
            get: { node.ratio },
            set: { canvas.updateNodeGeneration(id: node.id, ratio: $0) }
        )
    }

    // MARK: 字体

    private var fontSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("正文字体")

            Picker("", selection: fontFamilyBinding) {
                // 「跟随系统」用空串当哨兵值而不是 nil：SwiftUI 的 `Picker` 对 `Optional` 选中值
                // 的 tag 匹配非常容易写错（tag 类型必须与 selection 完全一致，`String?` 与
                // `String` 不匹配时 Picker 会静默显示空白）。空串在 binding 里被归一成 nil。
                AppLocalizedText("跟随系统").tag("")

                if let missing = missingCurrentFamily {
                    Text(CanvasFontCatalog.displayName(missing)).tag(missing)
                }

                // 常用分组只列**本机真的装了的**（`commonFamilies` 已按可用性过滤）——
                // 列一堆装不上的字体、用户选了却没效果，等于把刚修掉的 bug 又造回去。
                Section("常用") {
                    ForEach(CanvasFontCatalog.commonFamilies, id: \.self) { family in
                        Text(family).tag(family)
                    }
                }
                Section("全部字体") {
                    ForEach(CanvasFontCatalog.otherFamilies, id: \.self) { family in
                        Text(family).tag(family)
                    }
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)

            if missingCurrentFamily != nil {
                Label(localized: "本机未安装，暂以系统字体显示", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 9))
                    .foregroundColor(.orange.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                sectionTitle("字号")
                Spacer(minLength: 0)
                Text("\(Int(node.resolvedBodyFontSize))")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(AppTheme.canvasChromeInk)
                    .frame(width: 20, alignment: .trailing)
                Stepper("") {
                    canvas.updateNodeStyle(id: node.id, fontSize: .some(node.resolvedBodyFontSize + 1))
                } onDecrement: {
                    canvas.updateNodeStyle(id: node.id, fontSize: .some(node.resolvedBodyFontSize - 1))
                }
                .labelsHidden()
                .controlSize(.small)
            }

            // 实时预览。字体解析失败会静默回落系统字体（`Font.custom` 的老坑），有了这一行
            // 用户能立刻看出「到底换了没有」，不必去画布上比对 10pt 的小字。
            AppLocalizedText("永远相信美好的事情即将发生 Aa 123")
                .font(CanvasFontCatalog.font(family: node.fontName,
                                            size: max(11, node.resolvedBodyFontSize)))
                .foregroundColor(AppTheme.canvasChromeSecondaryInk)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(AppTheme.chipBackground)
                )

            if node.hasCustomFont {
                Button {
                    canvas.updateNodeStyle(id: node.id, fontName: .some(nil), fontSize: .some(nil))
                } label: {
                    AppLocalizedText("恢复默认")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(AppTheme.chromeAccentInk)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Picker 的双向绑定。空串 ⇄ nil 的归一在这里做，store 只接受「已归一」的值。
    private var fontFamilyBinding: Binding<String> {
        Binding(
            get: { node.fontName ?? "" },
            set: { canvas.updateNodeStyle(id: node.id, fontName: .some($0.isEmpty ? nil : $0)) }
        )
    }

    // MARK: 只读信息

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            infoRow("类型", node.displayName)
            if node.isMediaSource { infoRow("比例", node.ratio) }
            // 模型 / 比例不再列在只读区 —— 它们上面已经是选择器了，同一个值在一个面板里出现两次
            // 只会让人怀疑哪个才算数。
            // ★ hotfix20：节点 = 槽位，「未绑定」这一档在数据结构层面就不存在了
            // （`CanvasNode` 的 groupId/slot 是非可选的）。名字当场问槽位，见 `CanvasStore.nodeTitle`。
            infoRow("槽位", slotDescription)
        }
    }

    private var slotDescription: String {
        let fallback = "槽位 \(node.slot)"
        let name = canvas.nodeTitle(node)
        return name == fallback ? fallback : "\(name)（\(node.slot)）"
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 9))
                .foregroundColor(AppTheme.canvasChromeTertiaryInk)
            Spacer(minLength: 0)
            Text(value)
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(AppTheme.canvasChromeSecondaryInk)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundColor(AppTheme.canvasChromeTertiaryInk)
    }
}
