import SwiftUI
import ClipSlotsKit

extension View {
    func filmDirectionSheet(
        tool: Binding<CanvasFilmTool?>, node: CanvasNode, size: CGSize,
        sourceImages: [SlotContent.SlotAttachment],
        applyOptics: @escaping (CanvasCinemaOptics) -> Void,
        applyPreset: @escaping (CanvasFilmTool, CanvasFilmPreset?) -> Bool
    ) -> some View {
        sheet(item: tool) { selected in
            if selected == .camera {
                let panel = CanvasCinemaLensPanel(settings: node.libTVCamera?.laperDraft ?? node.cinemaOptics ?? .laperDefaults,
                                      width: min(1020, size.width),
                                      maxHeight: min(660, size.height), onCancel: { tool.wrappedValue = nil }) {
                    applyOptics($0)
                    tool.wrappedValue = nil
                }
                // Let the sheet own the one outer mask. Clipping the content
                // independently exposes the system surface at all four corners.
                if #available(macOS 13.3, *) {
                    panel.presentationBackground { CanvasCinemaLensPanel.surface }
                        .presentationCornerRadius(22)
                } else {
                    panel
                }
            } else {
                CanvasFilmPicker(tool: selected, initial: node.filmDirection?[selected],
                                 size: size, sourceImages: sourceImages,
                                 cancel: { tool.wrappedValue = nil }) { preset in
                    guard applyPreset(selected, preset) else { return false }
                    tool.wrappedValue = nil
                    return true
                }
            }
        }
    }
}

struct CanvasFilmPicker: View {
    private enum Tab: String { case mine, official, recent }
    let tool: CanvasFilmTool
    let size: CGSize
    let sourceImages: [SlotContent.SlotAttachment]
    let cancel: () -> Void
    let apply: (CanvasFilmPreset) -> Bool
    @ObservedObject private var library = CanvasFilmPersonalLibrary.shared
    @AppStorage("canvas.film.view.grid") private var savedGrid = false
    @State private var fixtureGrid = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tab: Tab = .official
    @State private var query = ""
    @State private var selection: CanvasFilmPreset?
    @State private var detail: CanvasFilmPreset?
    @State private var edit: PaletteDraft?
    @State private var remove: CanvasFilmPreset?
    @State private var rename: CanvasFilmPreset?
    @State private var renameText = ""
    @State private var failed = false
    @GestureState private var slide: CGFloat = 0

    init(tool: CanvasFilmTool, initial: CanvasFilmPreset?, size: CGSize,
         sourceImages: [SlotContent.SlotAttachment], cancel: @escaping () -> Void,
         apply: @escaping (CanvasFilmPreset) -> Bool) {
        self.tool = tool; self.size = size
        self.sourceImages = sourceImages; self.cancel = cancel; self.apply = apply
        self._selection = State(initialValue: initial)
    }

    private var panelWidth: CGFloat { min(1020, size.width) }
    private var panelHeight: CGFloat { min(720, size.height) }
    private var canUseGallery: Bool { (tool == .style || tool == .rhythm) && tab == .official }
    private var isFixture: Bool { ProcessInfo.processInfo.environment["CLIPSLOTS_CANVAS_REGRESSION"] == "1" }
    private var preferGrid: Bool { isFixture ? fixtureGrid : savedGrid }
    private var gallery: Bool { canUseGallery && !preferGrid }
    private var tabs: [Tab] {
        tool == .style ? [.mine, .official, .recent] : [.mine, .official]
    }
    private var items: [CanvasFilmPreset] {
        let original: [CanvasFilmPreset]
        switch tab {
        case .official: original = CanvasFilmArtwork.official.filter { $0.tool == tool }
        case .mine: original = library.personal(tool)
        case .recent: original = library.recent(tool)
        }
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? original : original.filter {
            $0.name.localizedCaseInsensitiveContains(words) || $0.direction.localizedCaseInsensitiveContains(words)
        }
    }
    private var current: Int {
        items.firstIndex(where: { $0.id == selection?.id }) ?? 0
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                header
                filters
                if items.isEmpty { empty }
                else if gallery { carousel }
                else { grid }
                footer
            }
            .accessibilityHidden(edit != nil || detail != nil)
            .allowsHitTesting(edit == nil && detail == nil)
            if let detail {
                Color.black.opacity(0.38).ignoresSafeArea().onTapGesture { self.detail = nil }
                detailPanel(detail).background(CanvasSkin.tone(0xffffff, 0x1d1d1d), in: RoundedRectangle(cornerRadius: 24))
            } else if let edit {
                Color.black.opacity(0.38).ignoresSafeArea().onTapGesture { self.edit = nil }
                CanvasFilmPaletteEditor(draft: edit, sourceImages: sourceImages,
                                        bounds: .init(width: panelWidth, height: panelHeight)) { created in
                    library.save(created)
                    query = ""
                    tab = .mine
                    selection = created
                    self.edit = nil
                } cancel: { self.edit = nil }
                .id(edit.id)
                .clipShape(RoundedRectangle(cornerRadius: 24))
            }
        }
        .frame(width: panelWidth, height: panelHeight)
        .foregroundStyle(CanvasSkin.chromeInk)
        .background(CanvasSkin.tone(0xffffff, 0x1c1c1c))
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("canvas-film-picker-\(tool.rawValue)")
        .onAppear(perform: selectGalleryDefault)
        .onChange(of: items.map(\.id)) { _ in selectGalleryDefault() }
        .onChange(of: gallery) { _ in selectGalleryDefault() }
        .alert("确认删除", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } })) {
            Button("取消", role: .cancel) { remove = nil }
            Button("删除", role: .destructive) {
                if let preset = remove {
                    library.remove(preset)
                    if selection?.id == preset.id { selection = nil }
                }
                remove = nil
            }
        }
        .alert("重命名配色", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } })) {
            TextField("名称", text: $renameText)
            Button("取消", role: .cancel) { rename = nil }
            Button("保存") {
                if var preset = rename {
                    preset.name = String(renameText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
                    if preset.isValid { library.save(preset); if selection?.id == preset.id { selection = preset } }
                }
                rename = nil
            }
        }
        .alert("无法保存影视指导", isPresented: $failed) { Button("确定", role: .cancel) {} }
    }

    private var header: some View {
        HStack {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(tabs, id: \.self) { item in
                        Button { tab = item } label: {
                            AppLocalizedText { tabName(item, language: $0) }
                                .font(.system(size: 14, weight: item == tab ? .semibold : .regular))
                                .foregroundStyle(item == tab ? CanvasSkin.chromeInk : CanvasSkin.chromeInkDim)
                                .frame(height: 36).fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(item == tab ? .isSelected : [])
                        .accessibilityIdentifier("canvas-film-tab-\(item.rawValue)")
                    }
                }
            }
            closeButton(cancel).accessibilityIdentifier("canvas-film-cancel")
        }
        .frame(height: 56).padding(.horizontal, 16)
    }

    private var filters: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 13))
                TextField("搜索\(tool.title)", text: $query).textFieldStyle(.plain)
                    .accessibilityIdentifier("canvas-film-search")
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                }
            }
            .font(.system(size: 13)).foregroundStyle(CanvasSkin.chromeInkDim)
            .padding(.horizontal, 9).frame(maxWidth: 240).frame(height: 32)
            .background(CanvasSkin.subtleFill, in: RoundedRectangle(cornerRadius: 10))
            Spacer(minLength: 3)
            if tool == .palette {
                Button { edit = .init() } label: {
                    Label("创建配色", systemImage: "plus").font(.system(size: 13))
                        .padding(.horizontal, 9).frame(height: 32)
                        .background(CanvasSkin.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain).accessibilityIdentifier("canvas-film-create-palette")
            }
            if canUseGallery {
                Menu {
                    Button("画廊") { setGrid(false) }
                    Button("宫格") { setGrid(true) }
                } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 30, height: 30)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize().accessibilityLabel("视图")
                .accessibilityIdentifier("canvas-film-view")
            }
        }.padding(.horizontal, 16).frame(height: 38)
    }

    private var grid: some View {
        let count = panelWidth < 610 ? 2 : 4
        return ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: count), spacing: 17) {
                ForEach(items) { preset in card(preset) }
            }
            .padding(.horizontal, 16).padding(.vertical, 15)
        }.accessibilityIdentifier("canvas-film-grid")
    }

    private func card(_ preset: CanvasFilmPreset) -> some View {
        CanvasFilmGridCard(preset: preset, selected: selection?.id == preset.id, starred: library.starred(preset),
                           choose: { selection = selection?.id == preset.id ? nil : preset },
                           favorite: { library.toggle(preset) }, detail: { detail = preset }) {
            Button("确定") { confirm(preset) }
            if tool == .style || tool == .rhythm {
                Button("查看\(tool.title)") { detail = preset }
            }
            if tool == .palette {
                Button("编辑配色") { edit = PaletteDraft(preset: preset) }
                if preset.isCustom == true {
                    Button("重命名") { renameText = preset.name; rename = preset }
                    Button("删除", role: .destructive) { remove = preset }
                }
            }
            Button(library.starred(preset) ? "取消收藏" : "收藏") { library.toggle(preset) }
        }
    }

    private var carousel: some View {
        GeometryReader { proxy in
            let presets = items
            let index = current
            let wide = tool == .rhythm
            let width = max(1, min(wide ? 569 : 439, proxy.size.width * (wide ? 0.58 : 0.49),
                                  (proxy.size.height - 84) * (wide ? 1.78 : 1.31)))
            let height = width / (wide ? 569.0 / 320.0 : 439.0 / 335.0)
            ZStack {
                ForEach(presets.indices.filter { abs($0 - index) <= 2 }, id: \.self) { itemIndex in
                    let distance = itemIndex - index
                    let ratio = distance == 0 ? 1.0 : abs(distance) == 1 ? 0.82 : 0.70
                    let spacing = width + min(55, proxy.size.width * 0.056)
                    Button { select(presets[itemIndex]) } label: {
                        galleryFrame(presets[itemIndex], width: width, height: height,
                                     active: distance == 0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: presets[itemIndex].name))
                    .accessibilityIdentifier("canvas-film-gallery-\(presets[itemIndex].id)")
                    .scaleEffect(ratio).opacity(distance == 0 ? 1 : 0.8)
                    .offset(x: CGFloat(distance) * spacing + slide)
                    .zIndex(Double(3 - abs(distance)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, 48)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 9)
                .updating($slide) { sample, value, _ in value = max(-200, min(200, sample.translation.width)) }
                .onEnded { sample in
                    if abs(sample.predictedEndTranslation.width) > 55 {
                        step(sample.predictedEndTranslation.width < 0 ? 1 : -1)
                    }
                })
            .overlay {
                HStack {
                    arrow(-1, enabled: index > 0)
                    Spacer()
                    arrow(1, enabled: index < presets.count - 1)
                }.padding(.horizontal, 20).padding(.bottom, 48)
            }
            .overlay(alignment: .bottom) {
                if presets.indices.contains(index) {
                    let preset = presets[index]
                    HStack(spacing: 8) {
                        Button { detail = preset } label: {
                            Text(verbatim: preset.name).font(.system(size: 15, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        favoriteButton(preset)
                    }.frame(height: 36).padding(.bottom, 16)
                }
            }
            .clipped()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("canvas-film-carousel")
    }

    private func galleryFrame(_ preset: CanvasFilmPreset, width: CGFloat, height: CGFloat, active: Bool) -> some View {
        let radius = height * (tool == .rhythm ? 0.16 : 0.23)
        return ZStack {
            CanvasFilmPreview(preset: preset, motion: active && tool == .rhythm)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.88), lineWidth: max(4, height * 0.028)))
            if tool == .rhythm, let image = CanvasFilmArtwork.load("RhythmFrame.webp") {
                Image(nsImage: image).resizable().allowsHitTesting(false).accessibilityHidden(true)
            }
        }.frame(width: max(width, 1), height: max(height, 1))
    }

    private func arrow(_ shift: Int, enabled: Bool) -> some View {
        Button { step(shift) } label: {
            Image(systemName: shift < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 11, weight: .medium))
                .frame(width: 40, height: 40)
                .background(CanvasSkin.subtleFill, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.44)
        .accessibilityLabel(shift < 0 ? "上一个" : "下一个")
        .accessibilityIdentifier(shift < 0 ? "canvas-film-previous" : "canvas-film-next")
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: tab == .mine ? "star" : "rectangle.stack")
                .font(.system(size: 27)).foregroundStyle(CanvasSkin.chromeInkDim)
            Text(query.isEmpty ? "暂无\(tool.title)" : "未找到\(tool.title)").font(.system(size: 14))
            if query.isEmpty, tab == .mine {
                Button(localizedContent: { language in
                    language == .english ? "Browse \(tabName(.official, language: language))" : "浏览\(tabName(.official, language: language))"
                }) { tab = .official }
                .buttonStyle(.plain).foregroundStyle(CanvasSkin.chromeInkDim)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let selection {
                CanvasFilmPreview(preset: selection).frame(width: 75, height: 42)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            Spacer()
            Button("取消", action: cancel)
                .buttonStyle(CanvasFilmButtonStyle(primary: false))
                .keyboardShortcut(.cancelAction)
            Button("确定") { if let selection { confirm(selection) } }
                .buttonStyle(CanvasFilmButtonStyle(primary: true))
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil)
                .accessibilityIdentifier("canvas-film-confirm")
        }
        .padding(.horizontal, 16).frame(height: 62)
    }

    private func detailPanel(_ preset: CanvasFilmPreset) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: preset.name).font(.system(size: 17, weight: .semibold))
                Spacer()
                favoriteButton(preset)
                closeButton { detail = nil }
            }
            CanvasFilmPreview(preset: preset, motion: tool == .rhythm, guideLines: true)
                .aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 16))
            Text(verbatim: preset.direction).font(.system(size: 14)).foregroundStyle(CanvasSkin.chromeInkDim)
            HStack {
                Spacer()
                Button("确定") { confirm(preset) }.buttonStyle(CanvasFilmButtonStyle(primary: true))
            }
        }.padding(20).frame(width: min(panelWidth - 24, 744))
    }

    private func favoriteButton(_ preset: CanvasFilmPreset) -> some View {
        Button { library.toggle(preset) } label: {
            Image(systemName: library.starred(preset) ? "star.fill" : "star")
                .font(.system(size: 13)).frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(library.starred(preset) ? "取消收藏" : "收藏")
        .accessibilityIdentifier("canvas-film-favorite")
    }

    private func closeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 12))
                .foregroundStyle(CanvasSkin.chromeInkDim).frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("关闭")
    }

    private func tabName(_ tab: Tab, language: AppInterfaceLanguage) -> String {
        switch tab {
        case .mine:
            if tool == .style { return language == .english ? "My Styles" : "我的风格库" }
            return "我的\(tool.title)"
        case .official:
            if tool == .style { return language == .english ? "ClipFlow Styles" : "ClipFlow 风格库" }
            return "官方\(tool.title)"
        case .recent: return language == .english ? "Recent" : "最近使用"
        }
    }
    private func selectGalleryDefault() {
        if gallery, !items.contains(where: { $0.id == selection?.id }) { selection = items.first }
    }
    private func setGrid(_ value: Bool) {
        if isFixture { fixtureGrid = value }
        else { savedGrid = value }
    }
    private func select(_ preset: CanvasFilmPreset) {
        withAnimation(reduceMotion ? nil : .timingCurve(0.22, 0.61, 0.36, 1, duration: 0.42)) { selection = preset }
    }
    private func step(_ delta: Int) {
        let next = current + delta
        guard items.indices.contains(next) else { return }
        select(items[next])
    }
    private func confirm(_ preset: CanvasFilmPreset) {
        if apply(preset) { library.used(preset); detail = nil }
        else { failed = true }
    }
}

struct CanvasFilmButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    let primary: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14))
            .foregroundStyle(primary && enabled ? CanvasSkin.tone(0xffffff, 0x191919) : CanvasSkin.chromeInk)
            .padding(.horizontal, 11).frame(minWidth: 80, minHeight: 36)
            .background(primary && enabled ? CanvasSkin.tone(0x1c1c1c, 0xf3f3f3) : CanvasSkin.subtleFill,
                        in: RoundedRectangle(cornerRadius: 10))
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.72 : 1)
    }
}

private struct CanvasFilmGridCard<Actions: View>: View {
    let preset: CanvasFilmPreset
    let selected: Bool
    let starred: Bool
    let choose: () -> Void
    let favorite: () -> Void
    let detail: () -> Void
    @ViewBuilder let actions: () -> Actions
    @State private var hovered = false

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 7) {
                CanvasFilmPreview(preset: preset, motion: hovered && preset.tool == .rhythm, guideLines: true)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(selected ? CanvasSkin.chromeInk : CanvasSkin.border.opacity(0.35),
                                      lineWidth: selected ? 1.5 : 1))
                Text(verbatim: preset.name).lineLimit(1).font(.system(size: 13)).padding(.horizontal, 4)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("canvas-film-preset-\(preset.id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovered = $0 }
        .overlay(alignment: .topLeading) {
            if hovered || starred {
                Button(action: favorite) {
                    Image(systemName: starred ? "star.fill" : "star")
                        .foregroundStyle(starred ? Color.yellow : .white).font(.system(size: 11))
                        .frame(width: 24, height: 24).background(.black.opacity(0.4), in: Circle())
                }
                .buttonStyle(.plain).padding(7).accessibilityLabel(starred ? "取消收藏" : "收藏")
            }
        }
        .overlay(alignment: .topTrailing) {
            if hovered {
                Menu(content: actions) {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 24, height: 24)
                        .background(.black.opacity(0.4), in: Circle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().padding(7)
                .accessibilityLabel("更多")
            }
        }
        .contextMenu { actions() }
        .onTapGesture(count: 2) { if preset.tool == .style || preset.tool == .rhythm { detail() } }
    }
}
