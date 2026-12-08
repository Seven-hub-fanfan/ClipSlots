import SwiftUI
import ClipSlotsKit
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import ImageIO

// v2.7.65: Attachment management UI for the node canvas.
//
// Design (confirmed): a 360×480 popover triggered by the 📎 icon on a slot node
// card. Three sections — header, scrollable attachment list, bottom "add" bar with
// five type buttons. All colors route through AppTheme / SlotConnectionColor so the
// component stays consistent with the canvas and adapts to dark / light mode.

// MARK: - Attachment Type Styling

extension SlotContent.AttachmentType {
    var displayName: String {
        switch self {
        case .image:     return "图片"
        case .file:      return "文件"
        case .text:      return "文本"
        case .url:       return "链接"
        case .reference: return "引用"
        }
    }

    var iconName: String {
        switch self {
        case .image:     return "photo"
        case .file:      return "doc.fill"
        case .text:      return "text.alignleft"
        case .url:       return "link"
        case .reference: return "arrow.triangle.branch"
        }
    }

    /// Attachment controls use the shared neutral palette in both appearances.
    var accentColor: Color {
        AppTheme.minimalControlInk
    }
}

// MARK: - Attachment Manager Popover

struct AttachmentManagerPopover: View {
    let slot: Int
    @ObservedObject var store: SlotStoreObservable
    /// 目标槽位所在的槽位组。`nil` = 当前组（编辑页的用法）。
    ///
    /// ★ v2.11.7 hotfix20：画布上的节点可以来自任意页 / 任意组，所以这里必须能指定组。
    /// 刻意用 `nil` 表示「当前组」而不是让调用方传 `store.currentSpecialSlotId` ——
    /// 编辑页的用法必须跟着"当前组"实时漂移（切组时面板里的数据要跟着换），把 id 在
    /// 构造时固化下来会让切组后面板继续读旧组。
    let groupId: String?
    /// 画布语境：把「附件」一律称作「入参文件」（用户口径，见 hotfix20 需求）。
    let isCanvasContext: Bool
    private let onWrite: (([SlotContent.SlotAttachment]) -> Bool)?
    @Environment(\.colorScheme) private var scheme

    // v2.8.0 (P1-5): the attachment list is derived live from the store instead of
    // an init-time snapshot, so external mutations (e.g. the red-x clear on the
    // node card, or another popover) are reflected immediately. All writes are
    // read-modify-write against the latest store state so they never clobber a
    // concurrent change made elsewhere.
    @State private var inlineEditor: InlineEditorKind?
    @State private var draftName: String = ""
    @State private var draftValue: String = ""
    // v2.8.2 (P2-2): inline validation message shown under the editor field.
    @State private var inlineError: String? = nil
    // v2.8.7: pure DragGesture reordering (no system drag ghost image).
    // draggingId marks the row under the finger, dragTranslation is the raw
    // vertical delta, and dragStartIndex pins the origin so the target index
    // can be derived from the fixed step height.
    @State private var draggingId: UUID? = nil
    @State private var dragTranslation: CGFloat = 0
    @State private var dragStartIndex: Int? = nil
    @State private var dragPreview: [SlotContent.SlotAttachment]?
    @State private var dragOriginalIDs: [UUID] = []
    // v2.9.17: drag-and-drop / click upload target highlight. True while a file
    // drag hovers the dropzone (empty state) or the compact bottom dropzone.
    @State private var isDropTargeted = false
    // Row height (56) + VStack spacing (8) == vertical distance between rows.
    private let rowStep: CGFloat = 64

    enum InlineEditorKind: Equatable { case text, url, reference }

    init(slot: Int,
         store: SlotStoreObservable,
         groupId: String? = nil,
         isCanvasContext: Bool = false,
         onWrite: (([SlotContent.SlotAttachment]) -> Bool)? = nil) {
        self.slot = slot
        self.store = store
        self.groupId = groupId
        self.isCanvasContext = isCanvasContext
        self.onWrite = onWrite
    }

    /// 本槽位附件的实时视图。`groupId` 为 nil 时读当前组。
    private var attachments: [SlotContent.SlotAttachment] {
        dragPreview ?? storedAttachments
    }

    private var storedAttachments: [SlotContent.SlotAttachment] {
        if let groupId {
            return store.canvasSlotAttachments(groupId: groupId, slot: slot)
        }
        return store.attachments(for: slot)
    }

    /// 统一写入口。所有改动都是「读最新 → 改 → 整份写回」，绝不基于构造时的快照，
    /// 否则别处（红叉清空 / 另一个面板 / CLI）的并发改动会被这里整份覆盖掉。
    private func writeAttachments(_ list: [SlotContent.SlotAttachment]) {
        // #region debug-point C:attachment-write
        #if DEBUG
        if ProcessInfo.processInfo.environment["CLIPSLOTS_OPTIMIZATION_PROBE"] == "1" { var r = URLRequest(url: URL(string: "http://127.0.0.1:7785/event")!); r.httpMethod = "POST"; r.httpBody = try? JSONSerialization.data(withJSONObject: ["sessionId": "optimization-repairs", "runId": ProcessInfo.processInfo.environment["CANVAS_DEBUG_RUN"] ?? "pre-fix", "hypothesisId": "C", "msg": "[DEBUG] attachment panel write", "data": ["canvas": isCanvasContext, "beforeCount": attachments.count, "afterCount": list.count]]); URLSession.shared.dataTask(with: r).resume() }
        #endif
        // #endregion
        let ok: Bool
        if let onWrite {
            ok = onWrite(list)
        } else if let groupId {
            ok = store.writeCanvasSlotAttachments(groupId: groupId, slot: slot, attachments: list)
        } else {
            store.setAttachments(list, for: slot)
            ok = true
        }
        if !ok { store.transientUI.showToast("入参保存失败，修改未应用，请重试") }
    }

    /// 语境相关的名词：画布上叫「入参文件」，编辑页叫「附件」。
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    private var language: AppInterfaceLanguage { AppInterfaceLanguage.resolve(languageRaw) }
    private var noun: String { AppInterfaceStrings.text(isCanvasContext ? "入参文件" : "附件", language: language) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            listArea
            // v2.9.17: keep the drag/click hot zone available once attachments
            // exist (empty state already IS a full dropzone).
            if !attachments.isEmpty {
                compactDropzone
            }
            Divider()
            addBar
        }
        .frame(width: 360, height: 480)
        .background(AppTheme.elevatedBackground(scheme))
        .onDrop(of: AttachmentTransfer.dropTypes, delegate: FileTransferDropDelegate(
            isTargeted: $isDropTargeted, receive: handleDrop))
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 14, weight: .semibold))
                    Text(noun)
                        .font(.system(size: 15, weight: .semibold))
                }
                AppLocalizedText(isCanvasContext
                     ? "生图时按此顺序作为入参；与槽位 %ld 的附件是同一份数据"
                     : "粘贴槽位 %ld 时会依次带出这些附件", slot)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            AppLocalizedText("%ld 项", attachments.count)
                // v2.9.18: 计数徽章由 11pt 提升到 12pt（保留 medium 字重），改善可读。
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.chipBackground(scheme)))
        }
        .padding(16)
    }

    // MARK: List

    private var listArea: some View {
        Group {
            if attachments.isEmpty && inlineEditor == nil {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        let items = attachments
                        ForEach(items, id: \.id) { att in
                            attachmentRow(for: att)
                        }

                        if let kind = inlineEditor {
                            inlineEditorView(kind)
                        }
                    }
                    .padding(12)
                }
                .coordinateSpace(name: "attachmentList")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // v2.8.7: offset applied to the row currently being dragged so it tracks the
    // finger. Because live reordering shifts the dragged row between slots, we
    // subtract the slots already crossed (cur - start) * step from the raw
    // translation, keeping the row visually glued to the pointer.
    private var liveDragOffset: CGFloat {
        guard let id = draggingId, let start = dragStartIndex,
              let cur = attachments.firstIndex(where: { $0.id == id }) else { return 0 }
        return dragTranslation - CGFloat(cur - start) * rowStep
    }

    @ViewBuilder
    private func attachmentRow(for att: SlotContent.SlotAttachment) -> some View {
        let isDragging = draggingId == att.id
        AttachmentRow(
            attachment: att,
            scheme: scheme,
            isDragging: isDragging,
            dragActive: draggingId != nil,
            dragOffset: isDragging ? liveDragOffset : 0,
            onDelete: { remove(att) },
            onOpen: { openInDefaultApp(att) },
            moveSource: { store.fileMoveSource(groupID: groupId ?? store.currentSpecialSlotId,
                slot: slot, attachment: att, rendered: SlotContent(attachments: storedAttachments)) },
            onDragChanged: { translation in handleDragChanged(att.id, translation) },
            onDragEnded: { handleDragEnded() }
        )
        .zIndex(isDragging ? 1 : 0)
    }

    // v2.9.17: empty state is now an interactive dropzone. Click anywhere to open
    // a multi-select file picker; drag files onto it to add them directly. The
    // dashed border + upload glyph make the hot zone obvious.
    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: isDropTargeted ? "square.and.arrow.down.fill" : "square.and.arrow.down")
                .font(.system(size: 34, weight: .regular))
                .foregroundColor(isDropTargeted ? .accentColor : .secondary.opacity(0.55))
            VStack(spacing: 4) {
                AppLocalizedText(isDropTargeted ? "松开以添加%@" : "拖拽文件到这里", noun)
                    .font(.callout.weight(.medium))
                    .foregroundColor(isDropTargeted ? .accentColor : .secondary)
                AppLocalizedText("⌘V 粘贴，或点击选择文件（可多选）")
                    .font(.caption)
                    .foregroundColor(.secondary.opacity(0.75))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .fill(isDropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : AppTheme.subtleBorder(scheme),
                    style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.5, dash: [7, 5])
                )
        )
        .padding(16)
        .onTapGesture { pickFilesForDropzone() }
        .animation(Anim.interactive, value: isDropTargeted)
    }

    // v2.9.17: compact dropzone shown above the add bar when attachments exist,
    // so the drag hot zone stays available without dominating the list. Clicking
    // it also opens the multi-select picker.
    private var compactDropzone: some View {
        HStack(spacing: 8) {
            Image(systemName: isDropTargeted ? "square.and.arrow.down.fill" : "square.and.arrow.down")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(isDropTargeted ? .accentColor : .secondary)
            AppLocalizedText(isDropTargeted ? "松开以添加%@" : "⌘V 粘贴，拖入文件，或点击选择", noun)
                .font(.caption)
                .foregroundColor(isDropTargeted ? .accentColor : .secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                .fill(isDropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : AppTheme.subtleBorder(scheme),
                    style: StrokeStyle(lineWidth: 1, dash: [6, 4])
                )
        )
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .onTapGesture { pickFilesForDropzone() }
        .animation(Anim.interactive, value: isDropTargeted)
    }

    // MARK: Inline editor (text / url / reference)

    private func inlineEditorView(_ kind: InlineEditorKind) -> some View {
        let accent: Color = {
            switch kind {
            case .text: return SlotContent.AttachmentType.text.accentColor
            case .url: return SlotContent.AttachmentType.url.accentColor
            case .reference: return SlotContent.AttachmentType.reference.accentColor
            }
        }()
        return VStack(alignment: .leading, spacing: 8) {
            TextField(AppInterfaceStrings.text("名称（可选）", language: language), text: $draftName)
                .textFieldStyle(.plain)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.searchFieldBackground(scheme)))
            TextField(AppInterfaceStrings.text(placeholder(for: kind), language: language), text: $draftValue)
                .textFieldStyle(.plain)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.searchFieldBackground(scheme)))
            if let inlineError {
                Text(inlineError)
                    .font(.caption2)
                    .foregroundColor(.red)
            }
            HStack {
                Spacer()
                Button(localized: "取消") { cancelInline() }
                    .buttonStyle(.borderless)
                Button(localized: "添加") { commitInline(kind) }
                    .buttonStyle(AppControlButtonStyle(role: .primary))
                    .tint(accent)
                    .disabled(draftValue.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius).fill(AppTheme.cardBackground(scheme)))
        .overlay(RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius).stroke(accent.opacity(0.5), lineWidth: 1))
    }

    private func placeholder(for kind: InlineEditorKind) -> String {
        switch kind {
        case .text: return "输入文本内容"
        case .url: return "https://…"
        case .reference: return "引用的槽位序号（1-10）"
        }
    }

    // MARK: Add bar

    private var addBar: some View {
        HStack(spacing: 8) {
            addButton(.image) { pickFile(imagesOnly: true) }
            addButton(.file) { pickFile(imagesOnly: false) }
            addButton(.text) { openInline(.text) }
            addButton(.url) { openInline(.url) }
            addButton(.reference) { openInline(.reference) }
        }
        .padding(12)
    }

    private func addButton(_ type: SlotContent.AttachmentType, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: type.iconName)
                    .font(.system(size: 15, weight: .medium))
                AppLocalizedText(type.displayName)
                    .font(.system(size: 10))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.softButtonBackground(scheme)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundColor(.primary)
        .localizedHelp("添加%@%@", AppInterfaceStrings.text(type.displayName, language: language), noun)
    }

    // MARK: Actions

    private func openInline(_ kind: InlineEditorKind) {
        draftName = ""
        draftValue = ""
        inlineError = nil
        withAnimation(Anim.transition) {
            inlineEditor = kind
        }
    }

    private func cancelInline() {
        inlineError = nil
        withAnimation(Anim.transition) {
            inlineEditor = nil
        }
    }

    private func commitInline(_ kind: InlineEditorKind) {
        let value = draftValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let name = draftName.trimmingCharacters(in: .whitespaces)
        var att: SlotContent.SlotAttachment
        switch kind {
        case .text:
            att = SlotContent.SlotAttachment(name: name.isEmpty ? String(value.prefix(20)) : name,
                                             type: .text, data: value.data(using: .utf8))
        case .url:
            att = SlotContent.SlotAttachment(name: name.isEmpty ? value : name, type: .url, url: value)
        case .reference:
            // v2.8.2 (P2-2): validate the referenced slot index is an integer in
            // 1...10 instead of silently accepting arbitrary text that would later
            // resolve to an empty payload at paste time.
            guard let index = Int(value), (1...10).contains(index) else {
                inlineError = "请输入 1-10 之间的槽位序号"
                return
            }
            att = SlotContent.SlotAttachment(name: name.isEmpty ? "引用槽位 \(index)" : name,
                                             type: .reference, path: String(index))
        }
        inlineError = nil
        guard appendManually([att]) else { return }
        withAnimation(Anim.transition) {
            inlineEditor = nil
        }
    }

    /// A modal can allow another editor/CLI to write. Merge additions with the
    /// newest state AFTER the reminder returns, never a pre-alert list snapshot.
    @discardableResult
    private func appendManually(_ additions: [SlotContent.SlotAttachment]) -> Bool {
        guard !additions.isEmpty else { return false }
        let destinationGroup = groupId ?? store.currentSpecialSlotId
        let threshold = store.config.attachmentWarningCount
        let count = storedAttachments.count + additions.count
        if threshold > 0, count > threshold {
            let alert = NSAlert()
            alert.messageText = AppInterfaceStrings.format("%@将达到 %ld 项", language: language, arguments: [noun, count])
            alert.informativeText = AppInterfaceStrings.text("较多附件可能增加打开和预览时的负担。仍可继续添加；也可以分到其他槽位。", language: language)
            alert.addButton(withTitle: AppInterfaceStrings.text("继续添加", language: language))
            alert.addButton(withTitle: AppInterfaceStrings.text("取消", language: language))
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
        guard destinationGroup == (groupId ?? store.currentSpecialSlotId),
              store.canvasStorage(groupId: destinationGroup).getOrUnknown(slot, in: destinationGroup) != nil else {
            store.transientUI.showToast("槽位正在更新，请稍后重新添加")
            return false
        }
        writeAttachments(storedAttachments + additions)
        return true
    }

    private func pickFile(imagesOnly: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if imagesOnly, #available(macOS 12.0, *) {
            panel.allowedContentTypes = [.image]
        }
        guard panel.runModal() == .OK else { return }
        let additions = panel.urls.map { url in
            let type: SlotContent.AttachmentType = imagesOnly ? .image : .file
            return SlotContent.SlotAttachment(
                name: url.lastPathComponent,
                type: type,
                path: url.path
            )
        }
        appendManually(additions)
    }

    // v2.9.17: multi-select picker used by the dropzone (empty state + compact).
    // Unlike the type-specific 图片/文件 buttons, it accepts anything and
    // classifies each file as image-or-file automatically via `addFileURLs`.
    private func pickFilesForDropzone() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "添加"
        panel.message = "选择要添加的文件（可多选）"
        guard panel.runModal() == .OK else { return }
        addFileURLs(panel.urls)
    }

    // v2.9.17: shared file-adding core for drag-drop and the dropzone picker.
    // Reuses the exact SlotAttachment shape as `pickFile`, classifying each URL
    // as an image or a generic file so image thumbnails/previews still work.
    private func addFileURLs(_ urls: [URL]) {
        let fileURLs = urls.filter { $0.isFileURL }
        guard !fileURLs.isEmpty else { return }
        let additions = fileURLs.map { url in
            SlotContent.SlotAttachment(name: url.lastPathComponent,
                type: attachmentType(for: url), path: url.path)
        }
        appendManually(additions)
    }

    private func attachmentType(for url: URL) -> SlotContent.AttachmentType {
        if #available(macOS 11.0, *),
           let type = UTType(filenameExtension: url.pathExtension),
           type.conforms(to: .image) {
            return .image
        }
        return .file
    }

    func pasteAttachments(from pasteboard: NSPasteboard = .general) {
        appendTransfer(AttachmentTransfer.clipboard(pasteboard), destinationGroup: groupId ?? store.currentSpecialSlotId)
    }

    private func appendTransfer(_ additions: [SlotContent.SlotAttachment], destinationGroup: String) {
        if onWrite != nil {
            // Canvas owns its undo bookkeeping through onWrite.
            guard destinationGroup == (groupId ?? store.currentSpecialSlotId) else { return }
            _ = appendManually(additions)
        } else {
            Task { @MainActor in
                _ = await store.appendTransferredAttachmentsAsync(additions, groupID: destinationGroup, slot: slot)
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let targetGroup = groupId ?? store.currentSpecialSlotId
        return AttachmentTransfer.receive(providers) { loaded in
            if case .additions(let additions) = loaded {
                appendTransfer(additions, destinationGroup: targetGroup)
            } else {
                store.acceptTransferInBackground(loaded, groupID: targetGroup, slot: slot)
            }
        }
    }

    /// 用系统默认程序打开这个附件（★ v2.11.8 三轮，用户要求「点击具体文件用
    /// `NSWorkspace.shared.open(url)` 系统默认程序打开」）。
    ///
    /// 三条路，按"最不失真"排序：
    ///   1. 有可用磁盘路径 → 直接开原文件（用户在 Finder 里改了它，下次打开看到的还是同一个文件）；
    ///   2. 链接类附件 → 开浏览器；
    ///   3. 只有内嵌字节（本 App 把字节外置存在槽位目录里，`path` 可能早已被清理）→ 先落到临时
    ///      目录再开。不落盘就没有 URL 可交给 `NSWorkspace`，音频 / 文档这类点了会毫无反应。
    ///
    /// 文本类附件不落临时文件，直接进本地预览窗 —— 给 `.txt` 拉起一个外部编辑器是过度反应。
    private func openInDefaultApp(_ att: SlotContent.SlotAttachment) {
        if att.type == .url, let raw = att.url, let url = URL(string: raw) {
            NSWorkspace.shared.open(url)
            return
        }
        if att.type == .text {
            AttachmentPreviewWindowController.shared.hide()
            if let text = att.resolveTextString() {
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("clipslots-\(UUID().uuidString.prefix(8)).txt")
                if (try? text.write(to: tmp, atomically: true, encoding: .utf8)) != nil {
                    NSWorkspace.shared.open(tmp)
                }
            }
            return
        }
        if let path = att.path, !path.isEmpty,
           FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            return
        }
        guard let data = att.resolveData(), !data.isEmpty else { return }
        let name = att.name.isEmpty ? "attachment" : att.name
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipslots-open-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dst = dir.appendingPathComponent(name)
            try data.write(to: dst)
            NSWorkspace.shared.open(dst)
        } catch {
            // 打开失败不弹错：这是一个"顺手"操作，面板里已有悬停预览作为看内容的主路径。
        }
    }

    private func remove(_ att: SlotContent.SlotAttachment) {
        withAnimation(Anim.transition) {
            var current = attachments
            current.removeAll { $0.id == att.id }
            writeAttachments(current)
        }
    }

    // v2.8.7: pure DragGesture reordering. Display order == paste order == add
    // order, so rearranging rows directly rewrites the stored array. The gesture
    // lives on the handle only; the rest of the row keeps hover/preview.
    private func handleDragChanged(_ id: UUID, _ translation: CGFloat) {
        if draggingId != id {
            draggingId = id
            dragStartIndex = attachments.firstIndex(where: { $0.id == id })
            dragOriginalIDs = storedAttachments.map(\.id)
            dragPreview = storedAttachments
        }
        dragTranslation = translation
        guard let start = dragStartIndex else { return }
        var current = attachments
        guard let cur = current.firstIndex(where: { $0.id == id }) else { return }
        // Target index derived from the fixed origin plus whole steps crossed.
        let steps = Int((translation / rowStep).rounded())
        let target = max(0, min(current.count - 1, start + steps))
        if target != cur {
            let moved = current.remove(at: cur)
            current.insert(moved, at: target)
            withAnimation(Anim.transition) {
                dragPreview = current
            }
        }
    }

    private func handleDragEnded() {
        let proposed = dragPreview
        let unchanged = storedAttachments.map(\.id) == dragOriginalIDs
        dragPreview = nil
        if let proposed, unchanged {
            writeAttachments(proposed)
        } else if proposed != nil {
            store.transientUI.showToast("附件已在其它位置变化，请重新排序")
        }
        withAnimation(Anim.transition) {
            draggingId = nil
            dragTranslation = 0
            dragStartIndex = nil
        }
    }
}

// MARK: - Attachment Row

struct AttachmentRow: View {
    let attachment: SlotContent.SlotAttachment
    let scheme: ColorScheme
    let isDragging: Bool
    // v2.8.7: true when any row in the list is being dragged, used to suppress
    // hover previews for every row during a reorder.
    let dragActive: Bool
    // v2.8.7: vertical offset so the dragged row follows the finger.
    let dragOffset: CGFloat
    let onDelete: () -> Void
    /// 单击行的「文件名 / 缩略图」区域 → 用系统默认程序打开（★ v2.11.8 三轮，用户点名要
    /// `NSWorkspace.shared.open(url)`）。删除按钮和拖拽手柄在右侧，各自有自己的命中区，
    /// 所以这个点击区**刻意只覆盖到 `Spacer` 之前**，不会跟它们抢事件。
    let onOpen: () -> Void
    var moveSource: (() -> SlotFileMove?)? = nil
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void

    @State private var isHovered = false
    @State private var deleteHovered = false
    // v2.7.86: hover preview now lives in a non-activating, mouse-transparent
    // floating panel (see AttachmentPreviewWindowController) instead of a nested
    // SwiftUI `.popover`. A nested transient popover installed a local mouseDown
    // monitor that dismissed itself on the next press and SWALLOWED that press,
    // so the first click on the × delete control / drag handle while the preview
    // was up did nothing (the residual "click/drag twice" bug). A panel that
    // ignores mouse events is not a popover and never participates in event
    // routing, so the first press always reaches the AppKit first-mouse overlays.
    @State private var hoverToken = 0
    // Backing NSView anchor so the preview panel can be positioned next to the row.
    @State private var anchor = AttachmentRowAnchor()
    // v2.10.37: 断链本地文件引用的判定含磁盘 fileExists，若在 SwiftUI body 里同步调用，遇到
    // 断连的网络卷会阻塞主线程。改为后台异步计算一次，结果驱动角标 / 缩略图淡出。
    @State private var isBrokenRef = false
    @State private var textSummary = ""
    @State private var transferThumbnail: NSImage?
    @State private var isTransferring = false

    private var openOrDrag: FirstMouseClickHandle {
        FirstMouseClickHandle(action: onOpen, moveSource: moveSource,
            dragImage: { CompactFileDrag.image(thumbnail: transferThumbnail) },
            onDragStarted: {
                hoverToken += 1
                isTransferring = true
                AttachmentPreviewWindowController.shared.hide()
            }, onDragEnded: { isTransferring = false })
    }

    var body: some View {
        HStack(spacing: 10) {
            AttachmentThumbnail(attachment: attachment)
                .frame(width: 32, height: 32)
                // ★ v2.11.8 三轮：单击缩略图 / 文件名 = 用默认程序打开。
                //
                // 为什么不用 SwiftUI 的 `.onTapGesture`：这个面板挂在 NSPopover 里，popover 还不是
                // key window 时 SwiftUI 会把第一次 mouseDown 吞掉只为了激活窗口 —— 用户的体感就是
                // 「第一下点了没反应」，与 v2.8.9 修删除按钮时踩的是同一个坑（见下面那段注释）。
                // 所以复用同一个 acceptsFirstMouse 的 AppKit 命中层。
                .overlay(openOrDrag)
                // v2.10.37: 断链本地文件引用（源文件已移动/删除）——缩略图淡出，配合下方角标提示。
                .opacity(isBrokenRef ? 0.4 : 1)
                .task(id: attachment.id) {
                    // 断链判定含磁盘 fileExists，放后台线程算，避免主线程同步 stat 阻塞（网络卷）。
                    // P0 (v2.10.99): 判定口径收敛到 Kit 的 `isBrokenLocalFileRef` 单一真源，不再在这里
                    // 复算「只看 localFileReferencePath 是否存在」。
                    //
                    // 旧实现漏掉了「自有外置字节」这一维度：字节摄取修复（externalizeAttachments 情形 2.5）
                    // 落地后，附件字节存在 `{slotDir}/attachments/{id}.bin`，而 `path` 仍如实保留原始来源
                    // 路径用于溯源——源文件被清理是正常预期（典型如从 /tmp 或下载目录添加的文件）。此时
                    // 附件完好可粘贴，旧口径却因 `path` 不存在而给每一个都打上「⚠️ 文件不存在」角标，
                    // 等于把修复后的健康状态显示成故障。两处口径必须一致，否则角标与实际可粘贴性长期背离。
                    let att = attachment
                    let broken = await Task.detached(priority: .utility) {
                        att.isBrokenLocalFileRef
                    }.value
                    if broken != isBrokenRef { isBrokenRef = broken }
                }

            VStack(alignment: .leading, spacing: 2) {
                Text(attachment.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if isBrokenRef {
                    // v2.10.37: 断链附件在列表里加灰色「⚠️ 文件不存在」角标，而不是显示破损缩略图，
                    // 让用户一眼看出该附件已不可用（源文件被移动/删除，粘贴会被跳过）。
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                        AppLocalizedText("文件不存在")
                            .font(.system(size: 11))
                    }
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .localizedHelp("原始文件已移动或不存在，无法粘贴")
                } else {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
            .overlay(openOrDrag)

            Spacer(minLength: 4)
                // ★ 三轮：把 Spacer 也纳入「打开」的命中区，行的空白处点了也能开 ——
                // 否则文件名短的时候一行里有一大片死区，用户点了没反应。
                .overlay(openOrDrag)

            // v2.8.9: the delete affordance is a plain visual whose click is
            // driven by a first-mouse AppKit overlay. Inside an NSPopover that
            // is not yet the key window, a SwiftUI Button swallows its first
            // mouseDown just to make the window key, so users had to click the
            // red × several times. The overlay overrides acceptsFirstMouse so
            // the very first press deletes reliably.
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 13))
                .foregroundColor(deleteHovered ? Color(red: 1.0, green: 0.27, blue: 0.23) : .secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
                .onHover { deleteHovered = $0 }
                .localizedHelp("删除附件")
                .localizedAccessibilityLabel("删除附件")
                .overlay(FirstMouseClickHandle(action: onDelete))

            // v2.8.8: AppKit-backed drag handle. The manager lives inside an
            // NSPopover launched from a sheet; when that popover window is not
            // key yet, a SwiftUI DragGesture loses its first mouseDown (it is
            // consumed only to make the window key, because the backing
            // NSHostingView returns acceptsFirstMouse == false), so the first
            // drag "does nothing" and the user has to press again. This handle
            // overrides acceptsFirstMouse == true, so the very first press is
            // delivered regardless of key state; routing events through a
            // dedicated NSView also keeps the enclosing ScrollView from
            // stealing the drag. Only this handle starts a reorder, so the rest
            // of the row keeps its hover-preview behaviour, and no system drag
            // payload / ghost image is produced.
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 24, height: 36)
                .contentShape(Rectangle())
                .localizedHelp("拖动排序")
                .localizedAccessibilityLabel("拖动排序")
                .overlay(
                    FirstMouseDragHandle(
                        onChanged: { dy in
                            hoverToken += 1
                            AttachmentPreviewWindowController.shared.hide()
                            onDragChanged(dy)
                        },
                        onEnded: { onDragEnded() }
                    )
                )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(height: 56)
        .background(RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius).fill(AppTheme.cardBackground(scheme)))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius)
                .stroke(isHovered ? attachment.type.accentColor.opacity(0.5) : AppTheme.subtleBorder(scheme), lineWidth: 1)
        )
        .shadow(color: .black.opacity(isDragging ? 0.25 : 0), radius: isDragging ? 8 : 0, y: isDragging ? 4 : 0)
        .scaleEffect(isDragging ? 1.02 : 1)
        .offset(y: dragOffset)
        .contentShape(Rectangle())
        .background(WindowAnchorView(holder: anchor))
        .task(id: attachment.canvasSourceIdentity) {
            transferThumbnail = await CanvasAttachmentThumbnails.load(attachment, maxPixel: 144)
        }
        .task(id: attachment.canvasSourceIdentity) {
            guard attachment.type == .text else { return }
            let att = attachment
            let summary = await Task.detached(priority: .utility) { att.textSummary() }.value
            guard !Task.isCancelled else { return }
            textSummary = summary
        }
        .onHover { hovering in
            isHovered = hovering
            if hovering && !dragActive && !isTransferring {
                hoverToken += 1
                let token = hoverToken
                // UX (v2.10.46): 悬停预览延迟 0.4s → 0.18s，扫视附件更跟手。
                // 预览窗已开时后续切换即时响应（延迟 0），避免边扫边等的「钝」感。
                let delay = AttachmentPreviewWindowController.shared.isVisible ? 0 : 0.18
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard isHovered, token == hoverToken, !dragActive, !isTransferring,
                          let rect = anchor.screenRect() else { return }
                    AttachmentPreviewWindowController.shared.show(
                        attachment: attachment, scheme: scheme, anchor: rect
                    )
                }
            } else {
                hoverToken += 1
                AttachmentPreviewWindowController.shared.hide(for: attachment.id)
            }
        }
        // Hide the floating preview if the row/popover goes away while shown.
        .onDisappear {
            hoverToken += 1
            AttachmentPreviewWindowController.shared.hide(for: attachment.id)
        }
    }

    private var subtitle: String {
        switch attachment.type {
        case .image, .file:
            return attachment.path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "本地文件"
        case .url:
            return attachment.url ?? ""
        case .text:
            return textSummary
        case .reference:
            return attachment.path.map { "→ 槽位 \($0)" } ?? "引用"
        }
    }
}

// MARK: - Thumbnail
/// v2.8.5: real thumbnail for the left leading cell. Images render their pixels,
/// videos render the first frame, other files render the Finder icon, and
/// text/url/reference fall back to the semantic accent icon. All heavy work runs
/// off the main thread and degrades gracefully to the icon on any failure.
private struct AttachmentThumbnail: View {
    let attachment: SlotContent.SlotAttachment
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(attachment.type.accentColor.opacity(0.15))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: attachment.type.iconName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(attachment.type.accentColor)
            }
        }
        .frame(width: 32, height: 32)
        .task(id: attachment.canvasSourceIdentity) {
            image = nil
            var previousVersion: String?
            while !Task.isCancelled {
                let version = await Task.detached(priority: .utility) { attachment.canvasSourceVersion }.value
                guard !Task.isCancelled else { return }
                if version != previousVersion {
                    let loaded = await CanvasAttachmentThumbnails.load(attachment, maxPixel: 64)
                    guard !Task.isCancelled else { return }
                    image = loaded
                    previousVersion = version
                }
                try? await Task.sleep(for: .seconds(ResourceBudget.shared.refreshInterval))
            }
        }
    }
}

enum AttachmentThumbnailProvider {
    /// Returns a small NSImage suitable as a leading cell, or nil to fall back to
    /// the semantic icon. `maxPixel` bounds the longest edge for memory safety.
    static func thumbnail(for att: SlotContent.SlotAttachment, maxPixel: CGFloat) -> NSImage? {
        if att.type == .image || att.type == .file, let image = mediaPreview(for: att, maxPixel: maxPixel) {
            return image
        }
        guard att.type == .file, !att.canvasIsImageLike, !att.canvasIsVideoLike,
              let path = att.canvasLocalURL?.path else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: maxPixel, height: maxPixel)
        return icon
    }

    // C-5 (v2.10.31): 用 ImageIO 直接从文件/数据解码出缩略图，避免全尺寸解码。
    // kCGImageSourceThumbnailMaxPixelSize 限制缩略图最长边，
    // kCGImageSourceCreateThumbnailFromImageAlways 保证即使源文件无内嵌缩略图也会
    // 从主图生成（但仍由 ImageIO 增量解码，不会把原图整张解进内存）。
    private static func downsampledThumbnail(source: CGImageSource, maxPixel: CGFloat) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixel.rounded()))
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private static func downsampledThumbnail(path: String, maxPixel: CGFloat) -> NSImage? {
        let url = URL(fileURLWithPath: path) as CFURL
        guard let source = CGImageSourceCreateWithURL(url, nil) else { return nil }
        return downsampledThumbnail(source: source, maxPixel: maxPixel)
    }

    private static func downsampledThumbnail(data: Data, maxPixel: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return downsampledThumbnail(source: source, maxPixel: maxPixel)
    }

    static func fullImage(for att: SlotContent.SlotAttachment) -> NSImage? {
        guard att.type == .image || att.type == .file else { return nil }
        return mediaPreview(for: att, maxPixel: 4096)
    }

    // ATT-3 (v2.10.32): the hover preview panel is only ~340-640pt, but `fullImage`
    // above decoded the attachment at FULL resolution (an 8K image ≈ 135MB) just to
    // shrink it into that panel. Worse, scrubbing quickly down the list stacked
    // several of those full-size buffers because `NSImage(contentsOfFile:)` cannot be
    // cancelled mid-decode. `previewImage` decodes a downsampled image bounded by
    // `maxPixel` via ImageIO instead, so each hover costs a small, fixed amount of
    // memory and finishes quickly. Falls back to nil (→ card fallback) on failure —
    // never a full-resolution decode.
    static func previewImage(for att: SlotContent.SlotAttachment, maxPixel: CGFloat) -> NSImage? {
        guard att.type == .image || att.type == .file else { return nil }
        return mediaPreview(for: att, maxPixel: maxPixel)
    }

    static func isImage(_ url: URL) -> Bool {
        if let type = UTType(filenameExtension: url.pathExtension) {
            return type.conforms(to: .image)
        }
        return false
    }

    private static func mediaPreview(for att: SlotContent.SlotAttachment, maxPixel: CGFloat) -> NSImage? {
        let candidates = [att.storageFileURL, att.path.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }].compactMap { $0 }
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if att.canvasIsVideoLike {
                if let frame = VideoThumbnailProvider.thumbnail(forFile: url.path, fileName: att.name,
                                                                maxPixel: maxPixel) { return frame }
            } else if let image = downsampledThumbnail(path: url.path, maxPixel: maxPixel) {
                return image
            }
        }
        if !att.canvasIsVideoLike, let data = att.data {
            return downsampledThumbnail(data: data, maxPixel: maxPixel)
        }
        return nil
    }

    static func isVideo(_ url: URL) -> Bool {
        if let type = UTType(filenameExtension: url.pathExtension) {
            return type.conforms(to: .movie) || type.conforms(to: .video)
        }
        return false
    }

    static func videoFrame(url: URL, maxPixel: CGFloat) -> NSImage? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        let time = CMTime(seconds: 0.1, preferredTimescale: 600)
        guard let cg = try? generator.copyCGImage(at: time, actualTime: nil) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private static func resized(_ image: NSImage, maxPixel: CGFloat) -> NSImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let scale = min(maxPixel / size.width, maxPixel / size.height, 1)
        let target = NSSize(width: size.width * scale, height: size.height * scale)
        let out = NSImage(size: target)
        out.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: target),
                   from: NSRect(origin: .zero, size: size),
                   operation: .copy, fraction: 1)
        out.unlockFocus()
        return out
    }
}

// MARK: - Hover Preview Content

/// v2.8.5: rich hover preview. Mirrors the visual language of RadialPreviewPanel
/// (large image, video first-frame card, adaptive text/file cards) but is a
/// standalone lightweight view so it never depends on the radial menu internals.
private struct AttachmentPreviewContent: View {
    let attachment: SlotContent.SlotAttachment
    let scheme: ColorScheme

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(14)
        .background(AppTheme.elevatedBackground(scheme))
    }

    @ViewBuilder
    private var content: some View {
        switch attachment.type {
        case .image:
            imageOrFallback
        case .file:
            fileContent
        case .text:
            textCard(bodyText)
        case .url:
            textCard(attachment.url ?? attachment.name)
        case .reference:
            referenceCard
        }
    }

    // Image / file first-frame preview
    @ViewBuilder
    private var imageOrFallback: some View {
        AsyncPreviewImage(attachment: attachment) {
            fileCard(icon: "photo", title: "图片缺失")
        }
    }

    @ViewBuilder
    private var fileContent: some View {
        if attachment.canvasIsVideoLike {
            AsyncPreviewImage(attachment: attachment) {
                fileCard(icon: "play.rectangle.fill", title: "视频")
            }
        } else if attachment.canvasIsImageLike {
            AsyncPreviewImage(attachment: attachment) {
                fileCard(icon: "photo", title: "图片")
            }
        } else {
            fileCard(icon: "doc.fill", title: "文件")
        }
    }

    private var bodyText: String {
        attachment.resolveTextString() ?? attachment.name
    }

    private func textCard(_ text: String) -> some View {
        ScrollView {
            Text(verbatim: text.isEmpty ? AppInterfaceStrings.text("空内容") : text)
                .font(.system(size: 13))
                .foregroundColor(Color(NSColor.labelColor))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .background(Color(NSColor.textBackgroundColor))
        .cornerRadius(10)
    }

    private var referenceCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 40, weight: .semibold))
                .foregroundColor(SlotContent.AttachmentType.reference.accentColor)
            AppLocalizedText("引用槽位")
                .font(.system(size: 13, weight: .semibold))
            Group {
                if let path = attachment.path {
                    AppLocalizedText("→ 槽位 %@", path)
                } else {
                    Text(attachment.name)
                }
            }
            .font(.callout)
            .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.textBackgroundColor))
        .cornerRadius(10)
    }

    private func fileCard(icon: String, title: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 40, weight: .semibold))
                .foregroundColor(AppTheme.minimalControlInk)
            AppLocalizedText(title)
                .font(.system(size: 13, weight: .semibold))
            Text(attachment.path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? attachment.name)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
            if let path = attachment.path, !path.isEmpty {
                Text(URL(fileURLWithPath: path).deletingLastPathComponent().path)
                    .font(.caption2)
                    .foregroundColor(.secondary.opacity(0.75))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .truncationMode(.middle)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.textBackgroundColor))
        .cornerRadius(10)
    }
}

/// Loads a large preview image (or video first frame) asynchronously, showing a
/// spinner while loading and the provided fallback on failure.
private struct AsyncPreviewImage<Fallback: View>: View {
    let attachment: SlotContent.SlotAttachment
    @ViewBuilder let fallback: () -> Fallback

    @State private var image: NSImage?
    @State private var loaded = false

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if loaded {
                fallback()
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: attachment.id) {
            let att = attachment
            // ATT-3 (v2.10.32): bail out immediately if this hover was already
            // superseded, and decode a downsampled panel-sized image (≤ 640px) off the
            // main thread instead of the full-resolution bitmap. This bounds per-hover
            // memory and keeps fast scrubbing from stacking multiple full-size buffers.
            if Task.isCancelled { return }
            let img = await ThumbnailDecodeLimiter.shared.run {
                await Task.detached(priority: .userInitiated) {
                    AttachmentThumbnailProvider.previewImage(for: att, maxPixel: 640)
                }.value
            }
            if !Task.isCancelled {
                image = img
                loaded = true
            }
        }
    }
}


// v2.8.9: transparent first-mouse click overlay. Overrides acceptsFirstMouse
// so a single tap fires even while the enclosing NSPopover window is not yet
// key (otherwise SwiftUI's Button eats the first click just to make the window
// key). Fires `action` on mouseUp when released inside bounds, and shows the
// pointing-hand cursor. Scoped to the control it overlays only.
struct FirstMouseClickHandle: NSViewRepresentable {
    let action: () -> Void
    var moveSource: (() -> SlotFileMove?)? = nil
    var dragImage: (() -> NSImage)? = nil
    var onDragStarted: (() -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil

    func makeNSView(context: Context) -> ClickHandleNSView {
        let view = ClickHandleNSView()
        view.action = action
        configure(view)
        return view
    }

    func updateNSView(_ nsView: ClickHandleNSView, context: Context) {
        nsView.action = action
        configure(nsView)
    }
    private func configure(_ view: ClickHandleNSView) {
        view.moveSource = moveSource
        view.dragImage = dragImage
        view.onDragStarted = onDragStarted
        view.onDragEnded = onDragEnded
    }
}

final class ClickHandleNSView: NSView, NSDraggingSource {
    var action: (() -> Void)?
    var moveSource: (() -> SlotFileMove?)?
    var dragImage: (() -> NSImage)?
    var onDragStarted: (() -> Void)?
    var onDragEnded: (() -> Void)?
    private var startPoint: NSPoint?
    private var didDrag = false
    private var nativeMoveToken: UUID?

    override func mouseDown(with event: NSEvent) {
        startPoint = convert(event.locationInWindow, from: nil)
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didDrag, let startPoint,
              hypot(event.locationInWindow.x - convert(startPoint, to: nil).x,
                    event.locationInWindow.y - convert(startPoint, to: nil).y) >= 4,
              let source = moveSource?() else { return }
        didDrag = true
        let token = AttachmentTransfer.retainNativeMove(source)
        nativeMoveToken = token
        let point = convert(event.locationInWindow, from: nil)
        let frame = NSRect(x: point.x + 8, y: point.y - CompactFileDrag.size.height - 8,
                           width: CompactFileDrag.size.width, height: CompactFileDrag.size.height)
        let items = AttachmentTransfer.draggingWriters(move: source, token: token).enumerated().map { index, writer in
            let dragging = NSDraggingItem(pasteboardWriter: writer)
            dragging.setDraggingFrame(frame, contents: index == 0
                ? dragImage?() ?? CompactFileDrag.image(thumbnail: nil) : nil)
            return dragging
        }
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = .none
        onDragStarted?()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : .copy
    }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        startPoint = nil
        if let token = nativeMoveToken { AttachmentTransfer.finishNativeMove(token) }
        nativeMoveToken = nil
        onDragEnded?()
    }

    // #region debug-point C:native-hit
    #if DEBUG
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if ProcessInfo.processInfo.environment["CLIPSLOTS_OPTIMIZATION_PROBE"] == "1", bounds.width == 22 { var r = URLRequest(url: URL(string: "http://127.0.0.1:7785/event")!); r.httpMethod = "POST"; r.httpBody = try? JSONSerialization.data(withJSONObject: ["sessionId": "optimization-repairs", "runId": ProcessInfo.processInfo.environment["CANVAS_DEBUG_RUN"] ?? "pre-fix", "hypothesisId": "C", "msg": "[DEBUG] native delete hit", "data": ["point": NSStringFromPoint(point), "frame": NSStringFromRect(frame), "hit": hit != nil]]); URLSession.shared.dataTask(with: r).resume() }
        return hit
    }
    #endif
    // #endregion
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !didDrag, bounds.contains(point) {
            action?()
        }
        startPoint = nil
    }
}

// v2.8.8: AppKit-backed drag handle that accepts the first mouse.
//
// SwiftUI's DragGesture relies on the backing NSHostingView receiving the
// initial mouseDown. Inside an NSPopover that is not yet the key window (this
// manager is presented from a sheet / the main window), the first click is
// swallowed just to make the window key, so a SwiftUI gesture never starts and
// the user has to press twice. This transparent overlay view overrides
// acceptsFirstMouse -> true and drives the reorder callbacks directly from the
// AppKit mouse events, so the very first press works and the enclosing
// ScrollView cannot steal the drag. It is scoped to the handle only and never
// touches the host window or focus.
private struct FirstMouseDragHandle: NSViewRepresentable {
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    func makeNSView(context: Context) -> DragHandleNSView {
        let view = DragHandleNSView()
        view.onChanged = onChanged
        view.onEnded = onEnded
        return view
    }

    func updateNSView(_ nsView: DragHandleNSView, context: Context) {
        nsView.onChanged = onChanged
        nsView.onEnded = onEnded
    }
}

final class DragHandleNSView: NSView {
    var onChanged: ((CGFloat) -> Void)?
    var onEnded: (() -> Void)?

    // AT-5 (v2.10.30): drag state tracked across separate mouseDown/Dragged/Up
    // callbacks (see below) instead of a single blocking event-tracking loop.
    private var dragStartY: CGFloat?
    private var didPushCursor = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    // AT-5 (v2.10.30): the previous implementation ran the entire drag inside
    // mouseDown by pumping `window.nextEvent(matching:)` in a `while` loop. That
    // seized the RunLoop for the whole gesture; if the window closed or entered an
    // abnormal state mid-drag, `nextEvent` could stall and hang the app.
    //
    // This version uses the standard AppKit mouse-event callbacks instead. AppKit
    // routes mouseDragged / mouseUp to the view that received the initial mouseDown
    // (the window's "mouse-down view") for the whole gesture, and the dragged row's
    // ForEach identity (\.id) is stable, so the backing NSView is reused rather than
    // recreated during the live reorder — the event stream stays intact without a
    // manual loop. The drag semantics are preserved exactly: onChanged(0) at start,
    // onChanged(dy) with dy = startY - currentY (positive downward, matching the
    // SwiftUI top-left translation convention the reorder math expects), the
    // closed-hand cursor for the gesture duration, and onEnded() on release.
    override func mouseDown(with event: NSEvent) {
        dragStartY = event.locationInWindow.y
        // Switch to the closed-hand "grabbing" cursor for the drag duration.
        NSCursor.closedHand.push()
        didPushCursor = true
        onChanged?(0)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startY = dragStartY else { return }
        // NSEvent window coordinates are bottom-left origin (positive upward), so
        // downward pointer motion == startY - y (positive), matching SwiftUI's
        // top-left-origin translation.height used by the reorder math.
        let dy = startY - event.locationInWindow.y
        onChanged?(dy)
    }

    override func mouseUp(with event: NSEvent) {
        finishDrag()
    }

    // AT-5 (v2.10.30): safety net — if this view is pulled out of its window while
    // a drag is in flight (the abnormal case that could hang the old loop), end the
    // gesture cleanly so the cursor is restored and the reorder is committed.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, dragStartY != nil {
            finishDrag()
        }
    }

    private func finishDrag() {
        guard dragStartY != nil else { return }
        dragStartY = nil
        if didPushCursor {
            NSCursor.pop()
            didPushCursor = false
        }
        onEnded?()
    }
}

// MARK: - Hover Preview Floating Panel (v2.7.86)
//
// Why this exists — the residual "click/drag twice" root cause:
// The hover preview used to be a nested SwiftUI `.popover`, i.e. an NSPopover
// with `.transient` behaviour. A transient popover installs a local mouseDown
// monitor; the next press ANYWHERE outside its content closes it and CONSUMES
// that press. Because the × delete control and the drag handle sit on the very
// row that anchored the preview, the pointer was over them while the preview
// was up, so the first press was eaten by the dismissal and the user had to act
// twice. The AppKit acceptsFirstMouse overlays (v2.7.84/85) could not help —
// the event never reached them, it was swallowed at the window/monitor level.
// Rendering the preview in a non-activating, mouse-transparent floating panel
// removes it from event routing entirely, so the first press always lands.

/// Weak holder for a row's backing NSView so the preview panel can be anchored
/// to the row's on-screen rect.
final class AttachmentRowAnchor {
    weak var view: NSView?

    /// Row rect in screen coordinates (bottom-left origin), or nil if detached.
    func screenRect() -> NSRect? {
        guard let view, let window = view.window else { return nil }
        let inWindow = view.convert(view.bounds, to: nil)
        return window.convertToScreen(inWindow)
    }
}

/// Transparent, zero-cost background view that records the row's backing NSView.
private struct WindowAnchorView: NSViewRepresentable {
    let holder: AttachmentRowAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        holder.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        holder.view = nsView
    }
}

/// Panel that can never become key/main so it never steals focus from the
/// attachment-manager popover or the main window.
private final class AttachmentPreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// C-4 (v2.10.31): 精确命中测试的承载视图。上一轮为「防穿透」把整个预览面板设成
/// `ignoresMouseEvents = true`，导致预览面板彻底不可交互（里面的按钮/内容点不动）。
/// 这里改为只让**透明/空白区域**（圆角面板四角的透明像素）穿透，圆角矩形内部的
/// 真实内容照常命中，从而恢复内容可交互，同时保留「点空白不吞事件」的原意。
private final class PassthroughHostingView: NSHostingView<AnyView> {
    /// 与 rootView 的 `RoundedRectangle(cornerRadius: 12)` 保持一致。
    var cornerRadius: CGFloat = 12

    override func hitTest(_ point: NSPoint) -> NSView? {
        // point 为父视图坐标；转换到本视图坐标后判断是否落在圆角矩形内。
        let local = convert(point, from: superview)
        let path = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
        // 落在圆角外的透明区域 → 返回 nil，事件穿透到下层（如附件行）。
        guard path.contains(local) else { return nil }
        // 圆角内的真实内容 → 正常命中，按钮/内容可交互。
        return super.hitTest(point)
    }
}

/// Shows the attachment hover preview in a floating, mouse-transparent panel.
/// Because the panel ignores mouse events and is not a popover, it never
/// consumes clicks aimed at the row's delete / drag controls, so a single
/// click / drag always works even while the preview is visible.
final class AttachmentPreviewWindowController {
    static let shared = AttachmentPreviewWindowController()

    private var panel: AttachmentPreviewPanel?
    // AT-4 (v2.10.30): reuse a single hosting view across hovers and only swap its
    // rootView, instead of allocating a new NSHostingView (and a whole SwiftUI
    // render tree) on every hover show. Rapid row hovering previously left the old
    // render trees to be torn down implicitly when `contentView` was replaced.
    private var hostingView: PassthroughHostingView?
    private var currentID: UUID?
    private let previewSize = NSSize(width: 340, height: 300)

    /// UX (v2.10.46): 预览窗当前是否已显示。用于让「已开预览时切换到相邻附件」即时响应，
    /// 而非每次都重新等待悬停延迟。
    var isVisible: Bool { currentID != nil && (panel?.isVisible ?? false) }

    private init() {}

    func show(attachment: SlotContent.SlotAttachment, scheme: ColorScheme, anchor: NSRect) {
        // AT-4 (v2.10.30): type-erase to AnyView so a single concrete
        // NSHostingView<AnyView> can be reused and only have its rootView updated.
        let rootView = AnyView(
            AttachmentPreviewContent(attachment: attachment, scheme: scheme)
                .frame(width: previewSize.width, height: previewSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
                .environment(\.colorScheme, scheme)
        )

        let panel = self.panel ?? makePanel()
        // AT-4 (v2.10.30): update the existing hosting view's rootView when present;
        // only create (and attach) a new one the first time.
        if let hosting = hostingView {
            hosting.rootView = rootView
        } else {
            let hosting = PassthroughHostingView(rootView: rootView)
            panel.contentView = hosting
            hostingView = hosting
        }
        panel.setContentSize(previewSize)
        position(panel, anchor: anchor)
        panel.orderFrontRegardless()

        self.panel = panel
        self.currentID = attachment.id
    }

    /// Hide only if the given row still owns the visible preview. Prevents a
    /// delayed hover-out from row A from closing a freshly-shown preview for row B.
    func hide(for id: UUID) {
        guard currentID == id else { return }
        hide()
    }

    func hide() {
        currentID = nil
        panel?.orderOut(nil)
    }

    private func makePanel() -> AttachmentPreviewPanel {
        let panel = AttachmentPreviewPanel(
            contentRect: NSRect(origin: .zero, size: previewSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu           // above the attachment-manager popover
        // C-4 (v2.10.31): 移除整窗 `ignoresMouseEvents = true`（上一轮防穿透副作用，
        // 会让预览面板彻底不可交互）。改由 PassthroughHostingView.hitTest 精确处理：
        // 圆角外透明区域穿透、圆角内内容可交互。
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        return panel
    }

    /// Prefer the trailing side of the row; fall back to the leading side, then
    /// clamp inside the screen's visible frame.
    private func position(_ panel: NSPanel, anchor: NSRect) {
        let size = previewSize
        let gap: CGFloat = 10
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? anchor

        var x = anchor.maxX + gap
        if x + size.width > visible.maxX {
            x = anchor.minX - gap - size.width
        }
        x = min(max(x, visible.minX + 4), visible.maxX - size.width - 4)

        var y = anchor.midY - size.height / 2
        y = min(max(y, visible.minY + 4), visible.maxY - size.height - 4)

        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
