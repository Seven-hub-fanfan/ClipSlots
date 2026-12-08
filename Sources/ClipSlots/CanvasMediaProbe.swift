import AppKit
import AVFoundation
import ImageIO
import ClipSlotsKit

/// 附件的**本地可读 URL**（v2.15.0）。
///
/// 画布上的媒体有三种落盘形态，全都得能被统一拿到一个 `URL`：
///   - `path` 指向用户原始文件（拖进来的图 / 视频）；
///   - `storageFileURL` 指向槽位目录里的外置字节（`{slotDir}/attachments/{id}.bin`，生成产物走这条）；
///   - 只有内嵌 `data`（小文件，直接躺在 json 里）。
///
/// 前两种直接返回；第三种**不返回 URL** —— 而不是悄悄写一个临时文件。理由：全屏预览与
/// 「在访达中显示」是两条会把这个 URL 交给系统的路径，给它一个 `/tmp` 下随时会被清掉的路径，
/// 表现是"刚才能看、过一会儿打不开"，比一开始就说"这份内容没有独立文件"糟糕得多。
/// 图片的内嵌形态另有 `resolveData()` 可以直接解码，不依赖 URL。
extension SlotContent.SlotAttachment {

    /// 磁盘上真实存在的文件 URL；只有内嵌字节时返回 nil。
    var canvasLocalURL: URL? {
        let fm = FileManager.default
        if let url = storageFileURL, fm.fileExists(atPath: url.path) { return url }
        if let path, !path.isEmpty, fm.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    /// 无 IO 的附件身份用于 SwiftUI task；磁盘版本只在后台加载时计算。
    var canvasSourceIdentity: String {
        "\(id)|\(type.rawValue)|\(name)|\(storagePath ?? "")|\(path ?? "")|\(data?.hashValue ?? 0)"
    }

    var canvasSourceVersion: String {
        let paths = [storageFileURL?.path, path].compactMap { $0 }.filter { !$0.isEmpty }
        return canvasSourceIdentity + paths.map { path in
            let attrs = (try? FileManager.default.attributesOfItem(atPath: path)) ?? [:]
            let modified = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "|\(path):\(modified):\(attrs[.size] ?? 0):\(attrs[.systemFileNumber] ?? 0)"
        }.joined()
    }

    /// 在画布上是否按「视频」呈现。
    ///
    /// 与 `canvasIsImageLike` 同构：不能只看 `type`，视频在这个项目里基本都是以 `.file` 落库的。
    var canvasIsVideoLike: Bool {
        let name = (path?.isEmpty == false ? path! : self.name)
        return CanvasAttachmentKind.from(fileName: name) == .video
    }
}

/// 媒体节点角标要显示的**客观事实**（v2.15.0）。
///
/// 刻意只装"量出来的数"，不装任何显示文案：怎么写成字是 `CanvasMediaInfo` 的事（Kit 层纯函数、
/// 有 smoke 盯着），这里只负责"量到了什么"。两件事分开的收益是显示口径改动不需要碰 IO 代码。
struct CanvasMediaFacts: Equatable {
    /// 像素尺寸。视频取轨道 `naturalSize`（已应用旋转矩阵），图片读文件头。
    var pixelSize: CGSize?
    /// 文件字节数。内嵌字节形态下取 `data.count`。
    var byteCount: Int64?
    /// 时长（秒），仅视频。
    var duration: Double?
    /// 格式（`PNG` / `MP4`）。
    var format: String?

    /// 一个都没量到 —— 调用方据此整体隐藏角标（画一个空角标等于画一道无意义的深色条）。
    var isEmpty: Bool {
        pixelSize == nil && byteCount == nil && duration == nil && format == nil
    }
}

/// 媒体元信息探测（v2.15.0）。
///
/// UI 通过 load 在后台读取文件版本、轨道和文件头。512 项 LRU 按真实来源共享，
/// 外部覆盖文件后仅失效对应项，负结果同样有界缓存。
enum CanvasMediaProbe {

    private struct CacheKey: Hashable {
        let source: String
        let modified: TimeInterval
        let size: Int64
        let fileNumber: UInt64
    }

    private static var cache: [CacheKey: CanvasMediaFacts] = [:]
    private static var accesses: [CacheKey: UInt64] = [:]
    private static var clock: UInt64 = 0
    private static let maxCachedItems = 512
    private static let lock = NSLock()
    private static let queue = DispatchQueue(label: "com.clipslots.media.facts", qos: .utility)
    private final class RequestCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    }

    static func load(for att: SlotContent.SlotAttachment) async -> (facts: CanvasMediaFacts, version: String) {
        let cancellation = RequestCancellation()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                queue.async {
                    guard !cancellation.isCancelled else {
                        continuation.resume(returning: (CanvasMediaFacts(), ""))
                        return
                    }
                    let version = att.canvasSourceVersion
                    continuation.resume(returning: (facts(for: att), version))
                }
            }
        }, onCancel: { cancellation.cancel() })
    }

    /// 探测。失败返回 `isEmpty == true` 的空事实而不是 nil：调用方只需判断 `isEmpty`，
    /// 不必再区分"量不到"和"没量"。
    static func facts(for att: SlotContent.SlotAttachment) -> CanvasMediaFacts {
        let url = att.canvasLocalURL
        let key = makeKey(att, url: url)
        lock.lock()
        defer { lock.unlock() }
        clock &+= 1
        accesses[key] = clock
        if let hit = cache[key] { return hit }

        var facts = CanvasMediaFacts()
        facts.format = CanvasMediaInfo.formatLabel(fileName: displayFileName(att))

        if let url {
            facts.byteCount = fileSize(url)
            if att.canvasIsVideoLike {
                facts.duration = VideoThumbnailProvider.duration(forFile: url.path, fileName: att.name)
                facts.pixelSize = videoPixelSize(CanvasVideoAsset.shared.url(for: url, fileName: att.name))
            } else {
                facts.pixelSize = ClipSlotsImageIO.pixelSize(url: url)
            }
        } else if let data = att.resolveData() {
            // 内嵌字节：视频量不到（没有 URL 给 AVFoundation），图片能从数据头读尺寸。
            facts.byteCount = Int64(data.count)
            if !att.canvasIsVideoLike {
                facts.pixelSize = ClipSlotsImageIO.pixelSize(data: data)
            }
        }

        if cache.count >= maxCachedItems, let oldest = cache.keys.min(by: { accesses[$0, default: 0] < accesses[$1, default: 0] }) {
            cache.removeValue(forKey: oldest)
            accesses.removeValue(forKey: oldest)
        }
        cache[key] = facts
        return facts
    }

    /// 角标整行文案。空事实返回空串。
    ///
    /// 顺序是 `尺寸 · 比例 · 时长 · 体积`：从"这是什么形状"到"这有多大"，越靠前的越常被用来
    /// 一眼区分两个节点。格式（PNG/MP4）刻意**不进角标** —— 它在文件名里已经有了，
    /// 而角标的横向空间在 280pt 宽的卡片上非常紧。
    static func badgeLine(for att: SlotContent.SlotAttachment) -> String {
        badgeLine(facts: facts(for: att))
    }

    static func badgeLine(facts f: CanvasMediaFacts) -> String {
        guard !f.isEmpty else { return "" }
        return CanvasMediaInfo.badgeLine([
            f.pixelSize.flatMap { CanvasMediaInfo.sizeLabel($0) },
            f.pixelSize.flatMap { CanvasMediaInfo.ratioLabel($0) },
            f.duration.flatMap { CanvasMediaInfo.durationLabel($0) },
            f.byteCount.flatMap { CanvasMediaInfo.byteLabel($0) },
        ])
    }

    // MARK: - 内部

    private static func displayFileName(_ att: SlotContent.SlotAttachment) -> String {
        if let path = att.path, !path.isEmpty { return (path as NSString).lastPathComponent }
        return att.name
    }

    private static func makeKey(_ att: SlotContent.SlotAttachment, url: URL?) -> CacheKey {
        guard let url,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return CacheKey(source: att.canvasSourceIdentity, modified: 0, size: Int64(att.data?.count ?? 0), fileNumber: 0)
        }
        let modified = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return CacheKey(source: "\(url.standardizedFileURL.path)|\(att.canvasIsVideoLike)|\(displayFileName(att))",
                        modified: modified, size: size,
                        fileNumber: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0)
    }

    private static func fileSize(_ url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0 else { return nil }
        return size
    }

    /// 视频像素尺寸。
    ///
    /// 必须过一遍 `preferredTransform`：竖屏视频（9:16）的轨道 `naturalSize` 往往是横的
    /// `1920×1080` + 一个 90° 旋转矩阵。直接用 naturalSize 会把一条竖视频的角标写成 `16:9`，
    /// 而它在卡片上明明是竖的 —— 这种"角标和眼睛不一致"比没有角标更让人不信任。
    private static func videoPixelSize(_ url: URL) -> CGSize? {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first else { return nil }
        let natural = track.naturalSize
        guard natural.width > 0, natural.height > 0 else { return nil }
        let transformed = natural.applying(track.preferredTransform)
        let w = abs(transformed.width)
        let h = abs(transformed.height)
        guard w > 0, h > 0 else { return natural }
        return CGSize(width: w.rounded(), height: h.rounded())
    }
}

/// 「这个节点该展示 / 该全屏哪一份媒体」的唯一答案（v2.15.0）。
///
/// 抽成一处是因为它有**两个消费者**：卡片上画的那张图（`CanvasMediaNodeCard`）和全屏预览打开的
/// 那份文件（`CanvasWorkspaceView.openFullscreen`）。两边各写一遍挑选规则，迟早出现"卡片上是
/// 产物图、点全屏弹出来的是参考图"——而这两张图在同一个节点上共存是常态。
enum CanvasMediaPick {

    /// 素材节点显示匹配类型的文件；生成节点只显示产物。通用槽位仍可展示全部媒体。
    static func primary(node: CanvasNode,
                        attachments: [SlotContent.SlotAttachment]) -> SlotContent.SlotAttachment? {
        let matches: (SlotContent.SlotAttachment) -> Bool = {
            node.kind == .video ? $0.canvasIsVideoLike : $0.canvasIsImageLike
        }
        if node.isMediaSource {
            // 兼容 217802 曾误标为入参的素材；迁移不删除历史附件。
            if let source = attachments.first(where: matches) { return source }
            // 旧版粘贴曾把视频放进 image 节点；既有布局同步会把此类素材修正为 video。
            return node.kind == .image ? attachments.first(where: \.canvasIsVideoLike) : nil
        }
        let outputs = Set(node.outputAttachmentIds)
        if let produced = attachments.last(where: {
            outputs.contains($0.id.uuidString) && (!node.kind.isMediaNode || matches($0))
        }) {
            return produced
        }
        if node.kind.isMediaNode {
            // 最早期已成功任务可能没有 outputAttachmentIds，仅允许其明确的产物路径。
            if case .succeeded(let path) = node.state, !path.isEmpty {
                return attachments.last {
                    matches($0) && [$0.storagePath, $0.path].contains(path)
                        && !node.inputAttachmentIds.contains($0.id.uuidString)
                }
            }
            return node.retainsImportedMediaPreview == true ? attachments.first(where: matches) : nil
        }
        return attachments.first(where: \.canvasIsImageLike)
            ?? attachments.first(where: \.canvasIsVideoLike)
    }
}
