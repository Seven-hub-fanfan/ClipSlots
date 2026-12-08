import AppKit

public struct PasteboardItem: Codable {
    public let type: String
    public let data: Data

    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }
}

public struct SlotContent: Codable {
    // Transient identity distinguishes re-read or edited bodies even when an
    // external editor leaves the persisted contentId/updatedAt unchanged.
    private var previewCacheIdentity = UUID()
    var searchCacheIdentity: UUID { previewCacheIdentity }
    public var items: [[PasteboardItem]] = [] {
        didSet { previewCacheIdentity = UUID() }
    }
    public var timestamp: Date = Date()
    public var label: String? = nil
    public var htmlSource: String? = nil
    // v2.7.61: Slot attachments - only visible and editable in node canvas
    // Empty array = disabled, no change to existing behavior
    public var attachments: [SlotAttachment] = [] {
        didSet { previewCacheIdentity = UUID() }
    }

    // MARK: - Manual thumbnail (v2.11.0)

    /// v2.11.0「槽位缩略图手动上传」：用户为该槽位手动指定的封面图标识。
    ///
    /// 非空时，其字节以 `{slotDir}/attachments/{manualThumbnailId}.bin` 落盘（与附件同目录、
    /// 同 clonefile 摄取语义），内容是压缩后的 JPEG（最长边 1024 / quality 0.85）。
    /// 该字段随 `content.json`（`SlotContentMeta`）持久化，老版本数据缺字段时 `decodeIfPresent`
    /// 回落为 nil，行为与升级前完全一致。
    ///
    /// ⚠️ 缓存不变量：`thumbnailKey` 已把本字段编进 key 尾部（`::m{id}`）。**任何**修改本字段的
    /// 写入路径都必须同时刷新 `contentId` / `updatedAt`，否则 SlotCardView 的 Equatable 会判等
    /// 从而跳过重绘（v2.10.64/65「切组串图 / 不刷新」回归的同源坑）。
    public var manualThumbnailId: String? = nil

    /// v2.11.0：本次写入要落盘的手动缩略图字节（**瞬态**，不在 CodingKeys 里、不持久化）。
    ///
    /// 为什么需要它：`SlotStorage.writeSlotContent` 是「staging 目录整体原子 swap」，槽位目录会被
    /// 重建，未被显式搬进 staging 的文件在 swap 后即物理消失。因此新缩略图不能由调用方直接写进
    /// live 目录（会被下一次写入抹掉），而要随 content 一起交给存储层，在 staging 内落盘后原子生效。
    /// 为 nil 且 `manualThumbnailId` 非空时，存储层会把 live 目录里的旧 `.bin` clone 进 staging 保活。
    public var pendingManualThumbnailData: Data? = nil

    /// File bodies promoted from attachments travel with the slot directory.
    /// Keys are file-URL strings in `items`; values retain the original filename
    /// and byte source until SlotStorage stages them under body-files/.
    public var managedBodyFiles: [String: SlotAttachment]? = nil

    /// Register a file body for the same atomic, owned-copy ingestion used by
    /// uploads. This only prepares metadata; file validation and byte copying
    /// happen on the storage writer. Callers handle directory references first.
    public mutating func manageBodyFile(_ url: URL, originalName: String? = nil) {
        guard url.isFileURL else { return }
        let key = url.absoluteString
        guard managedBodyFiles?[key] == nil else { return }
        var files = managedBodyFiles ?? [:]
        let name = originalName.map { ($0 as NSString).lastPathComponent } ?? url.lastPathComponent
        files[key] = .init(name: name,
                          type: Self.imageFileExtensions.contains((name as NSString).pathExtension.lowercased()) ? .image : .file,
                          path: url.path)
        managedBodyFiles = files
    }

    /// 该槽位是否设置了手动缩略图。
    public var hasManualThumbnail: Bool {
        !(manualThumbnailId?.isEmpty ?? true)
    }

    // 向后兼容：旧模板没有 attachments 字段时自动填充空数组
    enum CodingKeys: String, CodingKey {
        case items, timestamp, label, htmlSource, attachments, contentId, updatedAt
        // v2.11.0: 手动缩略图标识。`pendingManualThumbnailData` 刻意不在此列——它是仅在
        // 「调用方 → 存储层」这一次写入中传递字节的瞬态载荷，绝不可编码进任何 JSON。
        case manualThumbnailId, managedBodyFiles
    }
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // v2.8.2 (P1-B): decode leniently so a corrupt / partial / legacy payload
        // (e.g. missing items or timestamp) still loads with sensible defaults
        // instead of throwing and dropping the whole slot.
        items = try container.decodeIfPresent([[PasteboardItem]].self, forKey: .items) ?? []
        timestamp = try container.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date()
        label = try container.decodeIfPresent(String.self, forKey: .label)
        htmlSource = try container.decodeIfPresent(String.self, forKey: .htmlSource)
        attachments = try container.decodeIfPresent([SlotAttachment].self, forKey: .attachments) ?? []
        // v2.8.1 (P1-1): older persisted payloads predate contentId/updatedAt.
        // Decode leniently with sensible defaults so legacy data still loads.
        contentId = try container.decodeIfPresent(String.self, forKey: .contentId) ?? UUID().uuidString
        updatedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? timestamp.timeIntervalSince1970
        // v2.11.0: 老版本 payload 没有 manualThumbnailId，decodeIfPresent 回落 nil（无手动缩略图）。
        // 空串按「未设置」处理，避免拼出 `attachments/.bin` 这种非法路径。
        let rawManualThumbnailId = try container.decodeIfPresent(String.self, forKey: .manualThumbnailId)
        manualThumbnailId = (rawManualThumbnailId?.isEmpty ?? true) ? nil : rawManualThumbnailId
        managedBodyFiles = try container.decodeIfPresent([String: SlotAttachment].self, forKey: .managedBodyFiles)
    }

    public init() {}

    public init(items: [[PasteboardItem]] = [], timestamp: Date = Date(), label: String? = nil, htmlSource: String? = nil, attachments: [SlotAttachment] = [], contentId: String = UUID().uuidString, updatedAt: TimeInterval = Date().timeIntervalSince1970, manualThumbnailId: String? = nil) {
        self.items = items
        self.timestamp = timestamp
        self.label = label
        self.htmlSource = htmlSource
        self.attachments = attachments
        self.contentId = contentId
        self.updatedAt = updatedAt
        self.manualThumbnailId = manualThumbnailId
    }

    // MARK: - Slot Attachment

    // v2.16.5：Equatable 用于画布撤销栈条目的附件编辑比较（全部字段本身 Equatable）。
    public struct SlotAttachment: Codable, Identifiable, Equatable {
        public var id: UUID = UUID()
        public var name: String
        public var type: AttachmentType
        public var path: String?
        public var url: String?
        public var data: Data?
        /// v2.10.37: 本地文件引用的「原始绝对路径」。仅对 image/file 类本地文件引用有意义：
        /// 记录该附件最初引用的本地源文件位置。用于 .clipslotspack 导入后——当包内未内嵌字节
        /// （只保留了路径引用）且 `path` 不可用时，据此做断链检测与提示，避免粘贴静默失败/破损缩略图。
        /// 可选字段，历史数据缺失即为 nil（Codable 向后兼容）。
        public var originalPath: String?
        /// v2.10.42（方案 B / 附件字节外置架构 Step 2）：外置字节文件的绝对路径，
        /// 指向 `{slotDir}/attachments/{id}.bin`。当附件字节已从 attachments.json 外置到
        /// 独立文件时，`data` 置 nil、本字段记录字节所在磁盘路径；`resolveData()` 在内存
        /// `data` 为空时据此懒加载。可选字段，历史数据缺失即为 nil（Codable 向后兼容）：
        ///   • 老数据（inline base64 `data`，无 storagePath）：首次读时懒迁移落盘并回填本字段。
        ///   • 纯路径引用 / url / reference 型附件：本字段始终为 nil（字节不由本机存储层管理）。
        public var storagePath: String?
        public var createdAt: Date = Date()

        public init(id: UUID = UUID(), name: String, type: AttachmentType, path: String? = nil, url: String? = nil, data: Data? = nil, originalPath: String? = nil, storagePath: String? = nil, createdAt: Date = Date()) {
            self.id = id
            self.name = name
            self.type = type
            self.path = path
            self.url = url
            self.data = data
            self.originalPath = originalPath
            self.storagePath = storagePath
            self.createdAt = createdAt
        }
    }

    public enum AttachmentType: String, Codable {
        case image
        case file
        case text
        case url
        case reference
    }

    /// Unique content identity. Regenerated on every save/overwrite. Used as the
    /// primary cache-breaker for thumbnails, SwiftUI View identity, and file paths.
    public var contentId: String = UUID().uuidString
    /// Monotonic timestamp updated on every save/overwrite. Combined with contentId
    /// to form the thumbnail cache key so that even same-contentId overwrites
    /// (impossible in practice but defensive) still miss the cache.
    public var updatedAt: TimeInterval = Date().timeIntervalSince1970

    /// v2.8.1 (P1-2): true when this snapshot was produced by `capture()` from an
    /// actually empty system pasteboard (vs. a default/never-captured value). Lets
    /// `restore()` know it should clear the pasteboard rather than no-op, so an
    /// injected paste payload is not left behind when the original clipboard was empty.
    /// Not persisted (absent from CodingKeys).
    public var capturedEmpty: Bool = false

    /// v2.9.3: unified empty-slot semantics. A slot is only empty when it has
    /// neither body items NOR attachments. Previously this was `items.isEmpty`,
    /// which made attachment-only slots (mode-C) look "empty" in GUI stats /
    /// thumbnails (ghost slots) and blocked CLI `paste`. Note `restore(_:)` still
    /// guards on `content.items.isEmpty` directly, so it is unaffected by this.
    public var isEmpty: Bool { items.isEmpty && attachments.isEmpty }

    /// Legacy hash — still available for diagnostics but no longer the primary
    /// cache key. The new key is `thumbnailKey(specialSlotId:slot:)`.
    public var contentHash: String {
        let totalBytes = items.reduce(0) { $0 + $1.reduce(0) { $0 + $1.data.count } }
        return "\(timestamp.timeIntervalSince1970)-\(totalBytes)"
    }

    /// Composite cache key that scopes a thumbnail by special-slot, slot number,
    /// content identity, and save timestamp. Changing any dimension invalidates
    /// the cached thumbnail.
    /// Canonical set of pasteboard types that denote image data. v2.10.33 (bug #2):
    /// this is the single source of truth shared by `preview` (Kit), `hasImage`,
    /// `imageTypes`, `decodedInlineImage`, `decodedInlineThumbnail` and
    /// `inlineImagePointSize` (all in the app's SlotContent+Thumbnail extension). It
    /// covers standard UTIs (public.png/jpeg/tiff/heic/heif/gif/webp/bmp/…) AND the
    /// bare file-extension strings ("png"/"jpeg"/"heic"/…) that some legacy or imported
    /// slots stored instead of a full UTI. Before this, `hasImage` matched a broad UTI
    /// list while the decode paths only matched png/tiff/jpeg + `contains("image")`, so
    /// a heic/gif/webp/bare-extension image took the image branch yet decoded to nil and
    /// fell back to a "[png]"/"[heic]" TEXT preview instead of a thumbnail.
    public static let imagePasteboardTypes: Set<String> = [
        // Standard UTIs
        "public.png", "public.jpeg", "public.jpeg-2000", "public.tiff",
        "public.heic", "public.heif", "public.heics", "public.avci",
        "public.camera-raw-image", "com.compuserve.gif", "com.apple.icns",
        "com.microsoft.bmp", "public.webp", "org.webmproject.webp",
        // Bare file extensions (legacy / imported slots)
        "png", "jpg", "jpeg", "jpeg2000", "jp2", "tif", "tiff", "gif",
        "heic", "heif", "webp", "bmp", "icns"
    ]

    /// True when `type` denotes image data. Matches any type containing the substring
    /// "image" (covers `public.image` and vendor image UTIs) or any member of
    /// `imagePasteboardTypes`. Case-insensitive. v2.10.33 (bug #2).
    public static func isImagePasteboardType(_ type: String) -> Bool {
        let lower = type.lowercased()
        if lower.contains("image") { return true }
        return imagePasteboardTypes.contains(lower)
    }

    /// v2.10.85（预览显示文件图标而非真实内容）: pasteboard types that carry a
    /// **file ICON** rather than the file's real pixels. Copying a file in Finder
    /// puts `public.file-url` + `com.apple.icns` (the 1024px generic document icon)
    /// on the pasteboard. `com.apple.icns` is legitimately an image type (a real
    /// `.icns` pasted as data must still render), so it stays in
    /// `imagePasteboardTypes` — but when it is the ONLY image item AND a file URL
    /// exists, rendering it shows a PNG/PDF document icon instead of the file the
    /// user actually stored. Call sites use `prefersFileContentOverInlineIcon`.
    public static let iconOnlyPasteboardTypes: Set<String> = [
        "com.apple.icns", "icns", "com.apple.iconfamily", "apple icns format"
    ]

    /// True when `type` only ever carries a file icon (see `iconOnlyPasteboardTypes`).
    public static func isIconOnlyPasteboardType(_ type: String) -> Bool {
        iconOnlyPasteboardTypes.contains(type.lowercased())
    }

    public func thumbnailKey(specialSlotId: String, slot: Int) -> String {
        // v2.10.28 (fix 空槽位附件面板打开即关闭): an empty slot has no persisted
        // content.json, so `readSlotContent` mints a BRAND-NEW random `contentId`
        // on every disk read (see SlotStorage.readSlotContent legacy branch). Because
        // `contentForSlot` never trusts the in-memory copy for empty slots and always
        // falls back to `storage.get()`, each grid body re-evaluation produced a
        // different `contentId` → a different `thumbnailKey` → a changed SlotCardView
        // `.id()`. SwiftUI then destroyed and recreated the card (and with it the
        // NodeAttachmentButton's backing anchor NSView), tearing the anchor out of the
        // window hierarchy. The .semitransient attachment NSPopover, anchored to that
        // view, immediately lost its anchor and auto-closed — the "打开即关闭" bug that
        // only ever hit empty slots. A non-empty slot persists a stable contentId, so
        // its key was stable and its popover stayed open.
        //
        // Empty content is visually identical no matter what the ephemeral contentId
        // is, so pin empty slots to a stable, identity-only key. This keeps the card
        // (and its anchor NSView) alive across re-renders, so the popover stays open.
        if isEmpty {
            // v2.11.0: 空槽位也可以被赋予手动缩略图（例如先占位再补内容），此时「视觉上完全相同」
            // 的前提不再成立——两个空槽可能挂着不同的封面图。故把手动缩略图身份编进空槽 key，
            // 保证换图/清图能失效缓存；未设置手动缩略图时 key 与升级前逐字节一致（`::empty`），
            // 上面 v2.10.28 修复的「空槽附件面板打开即关闭」不受任何影响。
            guard let manualThumbnailId, !manualThumbnailId.isEmpty else {
                return "\(specialSlotId)::\(slot)::empty"
            }
            return "\(specialSlotId)::\(slot)::empty::m\(manualThumbnailId)"
        }
        // v2.11.0: key 尾部追加手动缩略图身份 `::m{id}`（未设置为 `::m0`）。
        //
        // 为什么必须编进 key：ThumbnailProvider 是「以 key 为维度的共享缓存」，同一 key 命中即直出
        // 旧图。手动上传/清除缩略图会改写 contentId+updatedAt（见 manualThumbnailId 的注释），单靠
        // 那两者其实已足够失效；这里再显式编上 `::m{id}` 是**第二道保险**——万一将来有写入路径漏刷
        // 身份字段，缩略图仍会因 key 变化而重解码，不会退化成 v2.10.64/65 的「卡旧图」回归。
        return "\(specialSlotId)::\(slot)::\(contentId)::\(updatedAt)::m\(manualThumbnailId ?? "0")"
    }

    public var preview: String {
        let key = "\(contentId)::\(updatedAt)::\(previewCacheIdentity)::preview" as NSString
        if let cached = SlotContentPreviewCache.preview.object(forKey: key) {
            return cached as String
        }
        let result = computedPreview
        SlotContentPreviewCache.preview.setObject(result as NSString, forKey: key, cost: result.utf8.count * 2)
        return result
    }

    public func displayTextPreview(characters: Int) -> String? {
        for list in items {
            for item in list where item.type == "public.utf8-plain-text" || item.type == "NSStringPboardType" {
                return TextPreview.prefix(item.data, characters: characters)
            }
        }
        return nil
    }

    private var computedPreview: String {
        for itemList in items {
            for item in itemList {
                if item.type == "public.utf8-plain-text" || item.type == "NSStringPboardType" {
                    // v2.8.7 (B): legacy NSStringPboardType is often UTF-16, so fall
                    // back to utf16 when utf8 decode fails, otherwise preview is empty.
                    if let summary = TextPreview.prefix(item.data) { return summary }
                }
                if item.type == "public.rtf" { return "[RTF]" }
                if item.type == "public.html" {
                    // v2.8.6: show the real readable text (HTML tags stripped) so an
                    // HTML slot looks exactly like a plain-text slot, instead of the
                    // bare "[HTML]" placeholder. A plain-text item, when present, is
                    // matched earlier in this loop and takes priority.
                    if let summary = TextPreview.prefix(item.data, html: true), !summary.isEmpty { return summary }
                    return "[HTML]"
                }
                if item.type == "public.file-url" {
                    if let urlStr = String(data: item.data, encoding: .utf8), let url = URL(string: urlStr) {
                        return "[文件]" + url.lastPathComponent
                    }
                    return "[文件]"
                }
                // v2.10.33 (bug #2): use the canonical image predicate instead of the
                // old `hasPrefix("public.") && contains("image")` test. That test MISSED
                // every real image UTI — `public.png` / `public.jpeg` / `public.heic` /
                // `com.compuserve.gif` etc. do NOT contain the substring "image" — so an
                // image slot fell through to the "[<type>]" fallback below and the card
                // rendered a "[png]" text preview instead of the thumbnail. Centralizing
                // detection keeps preview, `hasImage` and the decode paths in lockstep.
                if SlotContent.isImagePasteboardType(item.type) {
                    return "[图片 \(item.data.count / 1024)KB]"
                }
            }
        }
        // Fallback: show first type name
        if let firstType = items.first?.first?.type {
            let short = firstType.replacingOccurrences(of: "public.", with: "")
            return "[\(short)]"
        }
        return "(空)"
    }

    public var plainText: String? {
        let key = "\(contentId)::\(updatedAt)::\(previewCacheIdentity)::plainText" as NSString
        if let cached = SlotContentPreviewCache.plainText.object(forKey: key) {
            return cached === SlotContentPreviewCache.missing ? nil : cached as String
        }
        let result = computedPlainText
        SlotContentPreviewCache.plainText.setObject((result as NSString?) ?? SlotContentPreviewCache.missing,
            forKey: key, cost: (result?.utf8.count ?? 0) * 2)
        return result
    }

    private var computedPlainText: String? {
        for itemList in items {
            for item in itemList {
                if item.type == "public.utf8-plain-text" || item.type == "NSStringPboardType" {
                    // v2.8.7 (B): legacy NSStringPboardType is often UTF-16.
                    return TextPreview.decode(item.data)
                }
            }
        }
        return nil
    }
}

private enum SlotContentPreviewCache {
    static let preview = ResourceCache<NSString>(category: .previewText, countLimit: 4096)
    static let plainText = ResourceCache<NSString>(category: .plainText, countLimit: 500)
    static let missing = NSString(string: "\u{0}")
}

public final class ClipboardManager {
    public static let shared = ClipboardManager()
    private let pasteboard = NSPasteboard.general

    public init() {}

    public func capture() -> SlotContent {
        // v2.10.3 (P2): NSPasteboard is not thread-safe; force pasteboard access onto
        // the main thread. Only hop when off-main to avoid a same-thread sync deadlock.
        if !Thread.isMainThread {
            return DispatchQueue.main.sync { self.capture() }
        }
        var content = SlotContent()
        content.timestamp = Date()

        guard let pbItems = pasteboard.pasteboardItems, !pbItems.isEmpty else {
            content.capturedEmpty = true
            return content
        }

        var allItems: [[PasteboardItem]] = []
        for pbItem in pbItems {
            var items: [PasteboardItem] = []
            for type in pbItem.types {
                if let data = pbItem.data(forType: type) {
                    items.append(PasteboardItem(type: type.rawValue, data: data))
                }
            }
            if !items.isEmpty { allItems.append(items) }
        }
        content.items = allItems
        NSLog("[ClipSlots] CLIPBOARD capture: changeCount=\(pasteboard.changeCount) items=\(pbItems.count)")
        return content
    }

    public func restore(_ content: SlotContent) -> Bool {
        // v2.10.3 (P2): keep NSPasteboard mutation on the main thread.
        if !Thread.isMainThread {
            return DispatchQueue.main.sync { self.restore(content) }
        }
        guard !content.items.isEmpty else {
            // v2.8.1 (P1-2): the original clipboard was genuinely empty — clear the
            // pasteboard so an injected paste payload isn't left behind. A non-empty
            // capturedEmpty=false snapshot means "never captured / unknown", so we
            // leave the pasteboard untouched to avoid wiping real user content.
            if content.capturedEmpty {
                pasteboard.clearContents()
                NSLog("[ClipSlots] CLIPBOARD restore: original was empty, cleared pasteboard")
                return true
            }
            return false
        }
        pasteboard.clearContents()
        var pbItems: [NSPasteboardItem] = []
        for itemList in content.items {
            let pbItem = NSPasteboardItem()
            for item in itemList {
                let type = NSPasteboard.PasteboardType(item.type)
                let ok = pbItem.setData(item.data, forType: type)
                if !ok {
                    NSLog("[ClipSlots] WARNING: clipboard setData failed bytes=\(item.data.count)")
                }
            }
            pbItems.append(pbItem)
        }
        guard !pbItems.isEmpty else { return false }
        let result = pasteboard.writeObjects(pbItems)
        NSLog("[ClipSlots] CLIPBOARD restore: groups=\(content.items.count) result=\(result)")
        return result
    }

    public func restorePlainText(_ content: SlotContent) -> Bool {
        if let text = content.plainText {
            pasteboard.clearContents()
            return pasteboard.setString(text, forType: .string)
        }
        return restore(content)
    }

    /// Poll pasteboard changeCount to detect when the target app has consumed content after Cmd+V.
    /// Calls completion after consumption or timeout (5s).
    public func waitForPasteCompletion(timeout: TimeInterval = 5.0, completion: @escaping () -> Void) {
        let startCount = pasteboard.changeCount
        let deadline = DispatchTime.now() + timeout
        let checkInterval: TimeInterval = 0.05

        func check() {
            guard DispatchTime.now() < deadline else {
                NSLog("[ClipSlots] Paste completion timed out after \(timeout)s")
                completion()
                return
            }
            if pasteboard.changeCount != startCount {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { completion() }
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + checkInterval) { check() }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { check() }
    }

    public var changeCount: Int { pasteboard.changeCount }
}

// MARK: - v2.7.33 SlotContent Convenience Init

extension SlotContent {
    public init(text: String) {
        let data = text.data(using: .utf8) ?? Data()
        let item = PasteboardItem(type: "public.utf8-plain-text", data: data)
        self.items = [[item]]
        self.timestamp = Date()
    }

    /// v2.17.107（空槽保存计划 P2）：用户显式创建的「空白文本」——一个零字节纯文本正文条目。
    /// 它有正文条目，因此 `isEmpty == false`：GUI、CLI `--if-empty`、MCP、Skill、自动存储
    /// 空槽查找均视为**已占用**，不会被当作可覆盖空槽。只有用户「清空」才回到未占用状态。
    /// 刻意不改 `isEmpty` 定义（items.isEmpty && attachments.isEmpty）——它本来就把空白文本算作占用。
    public static func blankText() -> SlotContent { SlotContent(text: "") }

    /// 是否为「空白文本」占用态：恰好一个正文组、全部为纯文本类型且字节为 0、没有附件。
    public var isBlankText: Bool {
        guard attachments.isEmpty, items.count == 1, let group = items.first, !group.isEmpty else { return false }
        return group.allSatisfy {
            ($0.type == "public.utf8-plain-text" || $0.type == "NSStringPboardType") && $0.data.isEmpty
        }
    }
}

// MARK: - v2.7.32 HTML Detection

extension SlotContent {
    public var isHTMLFileURL: Bool {
        guard let url = primaryFileURL else { return false }
        return ["html", "htm"].contains(url.pathExtension.lowercased())
    }

    /// v2.8.6: HTML captured to a slot is now presented as plain text everywhere
    /// (see `preview`), so we no longer surface the raw `public.html` bytes as a
    /// render source. Only genuine rich-paste (`htmlSource`) or `.html` files are
    /// treated as HTML documents.
    public var isHTMLDocument: Bool {
        if isHTMLFileURL { return true }
        if let htmlSource, !htmlSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return false
    }

    public var htmlDocumentSource: String? {
        if let url = primaryFileURL, isHTMLFileURL {
            if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
            if let text = try? String(contentsOf: url) { return text }
        }
        if let htmlSource, !htmlSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return htmlSource }
        return nil
    }
}

// MARK: - SlotAttachment 断链检测 (v2.10.37)
//
// 背景：`.clipslotspack` 导入后，「本地文件」类附件若在包内未内嵌字节（只保留了路径引用），
// 换机器或源文件被移动/删除后引用即失效。此前粘贴路径直接 `URL(fileURLWithPath:)` 不做存在性
// 校验，导致粘贴静默失败；附件面板则渲染出破损缩略图。这里提供统一的断链判定入口，供粘贴前
// 跳过 + UI 提示，以及附件面板断链角标共用（此前解析逻辑散落多处、无统一入口）。
extension SlotContent.SlotAttachment {
    /// 该附件是否携带可直接使用的内联字节（无需依赖磁盘源文件即可粘贴/渲染，如内存图片）。
    public var hasUsableInlineData: Bool {
        if let d = data, !d.isEmpty { return true }
        return false
    }

    /// 统一的附件字节懒加载入口（方案 B / 附件字节外置架构）。
    ///
    /// 设计目标：把散落各处「直接读 `att.data`」的代码统一收敛到这一个函数，
    /// 使后续两步能安全落地——
    ///   • Step 1（v2.10.41，当前）：字节仍内联在 JSON 里，本函数直接返回 `self.data`，
    ///     行为与旧代码逐字节一致，纯重构、零行为变化。
    ///   • Step 2（v2.10.42，后续）：写盘时把字节外置到独立文件，本函数将扩展为
    ///     「先看内联 `self.data`，为空则按内容寻址从磁盘懒加载字节」，同时对老数据懒迁移。
    ///   • Step 3（v2.10.43，后续）：pack 导入/导出与 CLI 适配外置字节。
    ///
    /// 因此所有需要「拿到附件原始字节」的读取路径都应调用 `resolveData()`，
    /// 而不再直接访问 `self.data`；这样 Step 2 落地时无需再逐处修改调用点。
    ///
    /// 返回 nil 表示该附件没有可用字节（例如纯路径引用 / url / reference 型）。
    public func resolveData() -> Data? {
        // Step 2（v2.10.42）：字节懒加载入口。
        // 1) 内联字节优先——覆盖两种情形：
        //    • 新写入尚未落盘前的内存态附件（setAttachments 拿到的 in-memory data）；
        //    • 老数据尚未触发懒迁移时（attachments.json 里仍内联着 base64 data）。
        if let d = self.data { return d }
        // 2) 外置字节——内存无 data 时，按 storagePath 从磁盘懒加载 `{slotDir}/attachments/{id}.bin`。
        //    读失败 / 文件缺失（断链）返回 nil，与旧「无字节」语义一致，调用方据此回退。
        guard let sp = self.storagePath, !sp.isEmpty else { return nil }
        let url = URL(fileURLWithPath: sp)
        // P2-F (v2.10.44): 读 .bin 不持 StorageLock，与另一进程（CLI / 自动存储）的 `replaceItemAt`
        // 整槽目录原子 swap 可能交叠——`fileExists` 通过后文件恰被换走 → 偶发瞬时 nil（把真有字节的
        // 附件误判为断链，缩略图/粘贴瞬时失败）。swap 是原子的，加一次轻量重试即可越过换盘瞬间读到
        // swap 后的新文件（内容一致）。仍失败才当断链返回 nil，不改变最终语义。
        for attempt in 0..<2 {
            if let d = try? Data(contentsOf: url) { return d }
            if attempt == 0 && FileManager.default.fileExists(atPath: sp) == false {
                // 换盘瞬间：极短退避后重试一次。
                // P2-02 (v2.10.45): 仅在【非主线程】做 sleep 退避重试。resolveData 被大量 SwiftUI 主线程
                // 计算属性调用（缩略图回退、文本预览、粘贴构造等）。对真断链外置附件（storagePath 有、文件
                // 确实缺失），旧实现每次都在主线程 Thread.sleep(15ms)，快速滑过含断链附件的列表时主线程掉帧
                // 会累加。主线程直接判 nil 回退（TOCTOU 重试仅是锦上添花、非正确性所需），把退避重试留给后台。
                if Thread.isMainThread { break }
                Thread.sleep(forTimeInterval: 0.015)
            } else if attempt == 0 {
                // 文件在但读失败（同样可能是 swap 中途）：立即重试一次（无 sleep，主线程亦廉价）。
                continue
            } else {
                break
            }
        }
        return nil
    }

    /// P2-D / P2-F (v2.10.44): 外置字节文件的磁盘 URL（若存在）。`resolveData()` 会把整份字节读进
    /// 内存；对「图片缩略图 / 大图下采样」等只需按 URL 流式读取的场景，优先用本 URL 交给 ImageIO
    /// （`CGImageSourceCreateWithURL`）按需下采样，避免先整图 materialize 到内存再解码。纯内联 /
    /// 纯路径引用 / url / reference 型附件返回 nil（无外置字节文件）。
    public var storageFileURL: URL? {
        guard let sp = storagePath, !sp.isEmpty,
              FileManager.default.fileExists(atPath: sp) else { return nil }
        return URL(fileURLWithPath: sp)
    }

    /// P2-E (v2.10.44): 文本附件的解码字符串，带进程内缓存。文本附件的预览（附件面板 subtitle /
    /// 正文卡片）是 SwiftUI 计算属性，每次重绘都会调 `resolveData()` 同步读盘 + UTF-8 解码；外置后
    /// 这条路径变成主线程磁盘 I/O。这里按「id + storagePath」缓存解码结果（外置 `.bin` 一经写入内容
    /// 不变，缓存安全），重绘命中缓存不再读盘。仅对 `.text` 类型有意义；解不出 UTF-8 返回 nil。
    public func resolveTextString() -> String? {
        guard type == .text else {
            return resolveData().flatMap { String(data: $0, encoding: .utf8) }
        }
        let key = id.uuidString + "|" + (storagePath ?? "")
        if let cached = AttachmentTextCache.shared.string(forKey: key) { return cached }
        guard let s = resolveData().flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        AttachmentTextCache.shared.set(s, forKey: key)
        return s
    }


    /// 本地文件引用实际应指向的磁盘路径：优先 `path`，其次导入时保留的 `originalPath`。
    /// 仅对 image/file 类型有意义；其余类型返回 nil。
    public var localFileReferencePath: String? {
        guard type == .image || type == .file else { return nil }
        if let p = path, !p.isEmpty { return p }
        if let op = originalPath, !op.isEmpty { return op }
        return nil
    }

    /// 是否为「断链的本地文件引用」——期望指向本地文件、但源文件已被移动/删除，且没有可回退的
    /// 内联字节。用于粘贴前跳过并给出明确提示、以及附件面板断链角标；避免静默失败/破损缩略图。
    public var isBrokenLocalFileRef: Bool {
        guard type == .image || type == .file else { return false }
        // 图片等有内联字节仍可粘贴/渲染，不算断链。
        if hasUsableInlineData { return false }
        // P0 (v2.10.99): 有自有外置字节 → 绝不算断链，哪怕 `path` 指向的原始源文件早已消失。
        //
        // 摄取机制（externalizeAttachments 情形 2.5）落地后，引用型附件在首次落盘时字节就被拷进
        // `{slotDir}/attachments/{id}.bin`，而 `path` / `originalPath` 仍如实保留【来源】路径以供溯源。
        // 此时源文件被删是完全正常且预期的（典型场景：从 /tmp 或下载目录加进来的文件，源目录随后被清理），
        // 附件本身依然完好可粘贴。若仍只按 `path` 存在性判定，就会把这些健康附件全部误报成「文件不存在」——
        // 相当于把修复后的正常状态显示成故障。故这里先看自有字节，有则直接放行。
        if storageFileURL != nil { return false }
        if let raw = url, let remote = URL(string: raw),
           ["http", "https"].contains(remote.scheme?.lowercased() ?? "") { return false }
        // A pathless image/file with no bytes is unavailable too.
        guard let p = localFileReferencePath else { return true }
        return !FileManager.default.fileExists(atPath: p)
    }

    /// P0 (v2.10.99): 解析出一个「可直接放进剪贴板 / 交给其他 App」的磁盘文件 URL，且**保持原始文件名**。
    ///
    /// 为什么需要它：附件字节外置后存成内容寻址的 `{id}.bin`，文件名是一串 UUID、扩展名恒为 `.bin`。
    /// 直接把该 URL 写进剪贴板，用户粘贴出来会得到 `A1B2C3….bin` 这种既看不出是什么、又丢了扩展名
    /// （目标 App 无法识别类型、预览失效）的文件。因此粘贴路径不能直接用 `storageFileURL`。
    ///
    /// 解析优先级：
    ///   1) 原始源文件仍在原位 → 直接返回它。零拷贝，且文件名/扩展名天然正确，与旧行为完全一致。
    ///   2) 源文件已消失但自有外置字节在 → 在临时目录里按 `{id}/{原始文件名}` materialize 一份
    ///      （clonefile，APFS 上 O(1)），返回该 URL。这正是修复后最常见的情形——源文件早被清理，
    ///      但附件完好，粘贴必须照常可用。
    ///   3) 都没有（真断链 / 非文件型） → nil，调用方跳过并提示，不把不存在的路径写进剪贴板。
    ///
    /// 缓存与幂等：materialize 目标路径由 `id` + 文件名确定，`.bin` 内容不可变，故已存在同名文件即
    /// 直接复用，同一附件重复粘贴不会反复拷贝。落在系统临时目录下，由 macOS 按常规回收。
    public func materializedFileURL() -> URL? {
        guard type == .image || type == .file else { return nil }
        let fm = FileManager.default
        // 1) 源文件仍在原位——原样使用，文件名正确且零成本。
        if let p = localFileReferencePath, fm.fileExists(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        // 2) 回退到自有外置字节，按原始文件名 materialize。
        guard let binURL = storageFileURL else { return nil }
        // 文件名兜底：name 可能为空或含路径分隔符（历史数据），清洗后再用；仍拿不到就退回 UUID + 原扩展名。
        var fileName = name.replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if fileName.isEmpty || fileName == "." || fileName == ".." {
            let ext = URL(fileURLWithPath: localFileReferencePath ?? "").pathExtension
            fileName = ext.isEmpty ? id.uuidString : "\(id.uuidString).\(ext)"
        }
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("ClipSlotsAttachments", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        let dest = dir.appendingPathComponent(fileName)
        // 已 materialize 过（内容不可变）→ 直接复用，避免重复粘贴反复拷贝。
        if fm.fileExists(atPath: dest.path) { return dest }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            NSLog("[ClipSlots] materializedFileURL mkdir FAIL att=\(id): \(ApplicationDiagnostics.error(error))")
            return nil
        }
        let crc = binURL.path.withCString { s in dest.path.withCString { d in clonefile(s, d, 0) } }
        if crc == 0 { return dest }
        do {
            try fm.copyItem(at: binURL, to: dest)
            return dest
        } catch {
            NSLog("[ClipSlots] materializedFileURL copy FAIL att=\(id): \(ApplicationDiagnostics.error(error))")
            return nil
        }
    }
}

/// P2-E (v2.10.44): 进程内的文本附件解码缓存。文本附件外置后，附件面板的文本预览计算属性会在
/// 每次 SwiftUI 重绘时同步读盘 + UTF-8 解码；本缓存按「id + storagePath」键缓存解码字符串，重绘直接
/// 命中内存。外置 `.bin` 一经写入其内容不再变化（内容变更会生成新附件 / 新路径），故缓存无失效风险。
/// 用 `NSCache` 承载（自动内存压力回收 + 容量上限），线程安全。
final class AttachmentTextCache {
    static let shared = AttachmentTextCache()
    private let cache = ResourceCache<NSString>(category: .attachmentText, countLimit: 512)

    func string(forKey key: String) -> String? {
        cache.object(forKey: key as NSString) as String?
    }

    func set(_ value: String, forKey key: String) {
        cache.setObject(value as NSString, forKey: key as NSString, cost: value.utf8.count * 2)
    }
}
