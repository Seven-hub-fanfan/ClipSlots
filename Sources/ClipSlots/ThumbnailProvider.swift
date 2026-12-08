import AppKit
import ClipSlotsKit
import QuickLookThumbnailing
import SwiftUI

/// 缩略图渲染状态。`.loaded` 直接携带已解码的 NSImage。
/// v2.10.73 (方案③): 从 SlotThumbnailView 移到此处，作为 ThumbnailProvider 状态查询的返回类型。
enum ThumbnailState {
    case idle
    case loading
    case loaded(NSImage)
    case failed
}

/// v2.10.73（方案③：缩略图渲染解耦）：ThumbnailProvider 升级为「以 key 为维度的共享可观察缓存」，
/// 成为缩略图状态的**单一数据源**。SlotThumbnailView 不再各自持有 @StateObject 解码态，而是
/// `@ObservedObject` 观察本单例、按 `currentKey` 纯函数式渲染。
///
/// 为什么这样能根治历史回归「切到含主体图片的组，缩略图卡旧图、需切走切回才刷新」：
/// - 旧实现把解码结果放在每个 SlotThumbnailView 自己的 @StateObject 里；卡壳复用（.id(slot)）时
///   该 @StateObject 不销毁，而切组是「两段跳」（先 specialSlotId 变、slots 仍旧内容 → 再异步提交
///   新内容），SwiftUI 常只发一次 onAppear，第二跳 reload 漏触发 → 卡旧图。
/// - 新实现里缓存以 `key`（specialSlotId::slot::contentId::updatedAt / ::empty）为维度、外置于视图。
///   视图渲染只是 `state(for: currentKey)` 的纯函数：currentKey 一变即读新 key，命中秒出、未命中
///   loading 后异步填充。**late 的旧 key 解码结果只写到它自己的 key，不会污染当前视图**，因此无需
///   per-view token 守卫。
final class ThumbnailProvider: ObservableObject {
    static let shared = ThumbnailProvider()

    private let lock = NSLock()
    private let cache = ResourceCache<NSImage>(category: .mainThumb, countLimit: 200)
    // Visible views own their current images separately from the rebuildable cache.
    // Cache pressure must never turn an already visible preview into a placeholder.
    private var visibleCounts: [String: Int] = [:]
    private var visibleImages: [String: NSImage] = [:]
    private var decodeTasks: [String: Task<Void, Never>] = [:]
    private var decodeTokens: [String: UUID] = [:]
    func retainVisible(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        visibleCounts[key, default: 0] += 1
        if let image = cache.object(forKey: key) { visibleImages[key] = image }
    }
    func releaseVisible(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        let count = max(0, visibleCounts[key, default: 0] - 1)
        if count == 0 {
            visibleCounts.removeValue(forKey: key); visibleImages.removeValue(forKey: key)
            decodeTasks.removeValue(forKey: key)?.cancel()
            decodeTokens.removeValue(forKey: key)
            inFlight.remove(key)
        }
        else { visibleCounts[key] = count }
    }

    // v2.10.73 (方案③): 以 key 为维度的「进行中 / 失败」态。
    // - loaded：`cache[key] != nil`（命中即已解码）。
    // - loading：`inFlight.contains(key)`（正在后台解码；同一 key 不重复解码 = in-flight 去重）。
    // - failed：`failedKeys.contains(key)`（解码失败/不支持，记录以避免无限重试）。
    // - idle：三者都不命中（尚未触发过解码）。
    // 读写均在既有 lock（NSLock）保护下进行，保持与 cache/accessOrder 一致。
    private var inFlight: Set<String> = []
    private var failedKeys: Set<String> = []

    // PERF-2 (v2.10.84): 变更通知合并，把一屏缩略图回填的数十次全网格重绘压成 1~2 次。
    //
    // v2.10.86 修复（切到一个组时全部槽位停在占位图、切走再切回才出图）：
    // 原实现只用一个 `notifyPending` 布尔量做「窗口内去重」，一个合并窗口只会发出**恰好一次**
    // `objectWillChange.send()`。而 SwiftUI 的失效通知并非「一定被下一帧看到」——当这唯一的一次
    // send 恰好落在切组自身的更新/过渡（slots 提交 + GroupSwitchDim 动画）进行中时，已经在本轮
    // 更新里求值过的那些卡片可能不会因它再次求值（这也是 SwiftUI「Publishing changes from within
    // view updates」告警描述的那类时序）。v2.10.83 之前之所以看不到这个问题，是因为当时每张图
    // 「开始加载 + 解码完成」各发一次、外加切组 onCommit 里 `invalidateSpecialSlot(oldId)` 还会在
    // 提交后的下一个 tick 再发一次 —— 一次 burst 里有约 20 次 send，总有一次落在安全时机。
    // PERF-2 把 20 次压到 1 次、PERF-1 又移走了那次 onCommit 通知，于是「唯一的一次 send 被吞掉」
    // 就变成了必现的「不加载」。
    //
    // 现在改为 epoch 计数 + 双保险投递：
    // 1. 每次状态变化 `changeEpoch += 1`；flush 时记录 `flushedEpoch`，因此「flush 之后又发生的
    //    变化」一定会被识别出来并再排一次 flush（不再依赖布尔量恰好覆盖）。
    // 2. 每次 flush 除了立即 send，还会在**下一个 runloop tick** 补发一次校验 send。它必然落在
    //    当前那轮 SwiftUI 更新之外，保证「解码完成」这件事最终一定被视图看到。
    //    代价是一次 burst 2 次全网格重绘（对比 v2.10.83 的约 20 次），PERF-2 的收益基本保留。
    private var changeEpoch: UInt64 = 0
    private var flushedEpoch: UInt64 = 0
    private var flushScheduled = false
    /// 合并窗口：一帧（约 16ms）。低于一帧、肉眼不可察，却能把一屏缩略图回填的数十次
    /// objectWillChange 压成 1~2 次。
    private static let notifyCoalesceWindow: TimeInterval = 1.0 / 60.0
    /// Callback queue for in-flight requests. Multiple callers waiting on the same
    /// key all get notified when the single QLThumbnailGenerator request completes.
    private var pendingCompletions: [String: [(NSImage?, String) -> Void]] = [:]

    // P2-7 (v2.10.16): 看门狗代次隔离。此前每个请求挂 10s 看门狗但未绑定该请求的代次，
    // 若某 key 被 LRU 逐出后 10s 内被再次请求，旧看门狗到点会取消「新的」挂起请求 → 缩略图空白。
    // 修复：为每次「新建」挂起请求分配单调递增 token 记录到 pendingGeneration[key]；看门狗闭包捕获
    // 其对应 token，回调时先比对「当前 key 的挂起 token 是否仍等于本看门狗 token」，相等才执行超时
    // 取消，否则说明已被新请求替换，直接忽略，绝不取消新请求。读写均在既有 lock（NSLock）保护下进行。
    private var pendingGeneration: [String: UInt64] = [:]
    private var generationCounter: UInt64 = 0

    // P2-14 (v2.10.9): NSScreen.main 是主线程 AppKit API，而 thumbnail(for:) 可能在后台线程
    // 被调用，直接在后台读 NSScreen.main 属于误用。改为在 init 时于主线程读取一次
    // backingScaleFactor 缓存到此属性，后台路径改用该缓存值。读写都在既有 lock 保护下进行。
    private var cachedScale: CGFloat = 2.0
    // P2 (v2.10.13): 标记 cachedScale 是否已从主线程真实 backingScaleFactor 解析过。
    // 若首个缩略图请求在 init 的主线程回调就绪前从后台发起，会用兜底 2.0；解析完成后
    // 后续请求即改用真实值。所有读写仍在既有 lock 保护下进行。
    private var scaleResolved = false

    private init() {
        _ = ResourceRuntime.shared
        let apply: () -> Void = { [weak self] in
            guard let self = self else { return }
            let scale = NSScreen.main?.backingScaleFactor ?? 2.0
            self.lock.lock(); self.cachedScale = scale; self.scaleResolved = true; self.lock.unlock()
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    // P2 (v2.10.13): 读取当前缩放因子。若尚未解析到真实 backingScaleFactor：在主线程可
    // 立即解析并缓存；在后台线程则触发一次主线程刷新（本次先用兜底 2.0，后续请求即用真实值）。
    // bootstrap 兜底仍为 2.0，但一旦真实值可用即被纠正。线程安全在既有 lock 下保证。
    private func currentScale() -> CGFloat {
        lock.lock()
        let resolved = scaleResolved
        let scale = cachedScale
        lock.unlock()
        if resolved { return scale }
        if Thread.isMainThread {
            let real = NSScreen.main?.backingScaleFactor ?? 2.0
            lock.lock(); cachedScale = real; scaleResolved = true; lock.unlock()
            return real
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                let real = NSScreen.main?.backingScaleFactor ?? 2.0
                self.lock.lock(); self.cachedScale = real; self.scaleResolved = true; self.lock.unlock()
            }
            return scale
        }
    }

    /// Generate (or return cached) thumbnail for the given URL.
    ///
    /// - Parameters:
    ///   - url: The file URL to thumbnail.
    ///   - cacheKey: Composite key (`specialSlotId::slot::contentId::updatedAt`) that
    ///     uniquely identifies this slot version. The same key is returned in the
    ///     completion so callers can discard stale results.
    ///   - size: Target thumbnail size (points).
    ///   - completion: Called on the main queue with `(image?, returnedKey)`.
    func thumbnail(
        for url: URL,
        cacheKey: String,
        size: CGSize = CGSize(width: 240, height: 160),
        completion: @escaping (NSImage?, _ returnedKey: String) -> Void
    ) {
        // Fast path: cache hit
        lock.lock()
        if let cached = cache.object(forKey: cacheKey) {
            lock.unlock()
            DispatchQueue.main.async { completion(cached, cacheKey) }
            return
        }

        // Already loading — queue this caller instead of silently dropping.
        if pendingCompletions[cacheKey] != nil {
            pendingCompletions[cacheKey]?.append(completion)
            lock.unlock()
            return
        }

        pendingCompletions[cacheKey] = [completion]
        // P2-7 (v2.10.16): 为本次「新建」挂起请求分配代次 token 并记录，供看门狗回调比对。
        generationCounter &+= 1
        let requestToken = generationCounter
        pendingGeneration[cacheKey] = requestToken
        lock.unlock()

        // P2-1: QuickLook can hang and never call back; force-fire nil after 10s so waiters
        // are released and captured views aren't leaked. If the normal path already
        // removed the key, this is a safe no-op.
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            // P2-7 (v2.10.16): 仅当当前 key 的挂起 token 仍等于本看门狗捕获的 token 时才超时取消。
            // 若不相等（或已无记录），说明原请求已完成/被逐出并被新请求替换，本看门狗必须忽略，
            // 绝不能取消新请求，否则会造成新缩略图空白。
            guard self.pendingGeneration[cacheKey] == requestToken else {
                self.lock.unlock()
                return
            }
            self.pendingGeneration.removeValue(forKey: cacheKey)  // P2-7 (v2.10.16): 本次超时，清理代次记录
            let pending = self.pendingCompletions.removeValue(forKey: cacheKey)
            self.lock.unlock()
            // P1 (v2.10.13): completion 的契约是「在主队列回调」。此前 10s 超时兜底直接在
            // 后台队列触发 completion，回调里常有 UI 更新（更新 @State / NSImage 显示），
            // 违反主线程契约、可能崩溃或渲染异常。统一切回主队列触发。
            if let pending = pending {
                DispatchQueue.main.async {
                    pending.forEach { $0(nil, cacheKey) }
                }
            }
        }

        // P2-14 (v2.10.9): 使用 init 时在主线程缓存的 scale，避免在后台线程读 NSScreen.main。
        // P2 (v2.10.13): 经 currentScale() 读取——若真实 scale 尚未解析则触发刷新，后续请求用真实值。
        let scale = currentScale()
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: scale,
            representationTypes: .thumbnail
        )

        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] thumbnail, error in
            guard let self = self else { return }

            if let error = error {
                NSLog("[ClipSlots] ThumbnailProvider failed: \(ApplicationDiagnostics.error(error))")
            }

            let image = thumbnail?.nsImage

            self.lock.lock()
            if let image = image {
                self.cache.setObject(image, forKey: cacheKey, cost: ClipSlotsImageIO.pixelCost(of: image))
            }
            let completions = self.pendingCompletions.removeValue(forKey: cacheKey) ?? []
            self.pendingGeneration.removeValue(forKey: cacheKey)  // P2-7 (v2.10.16): 正常完成，清理本次代次记录
            self.lock.unlock()

            // Fire all queued completions so no caller is left hanging.
            for completion in completions {
                DispatchQueue.main.async {
                    completion(image, cacheKey)
                }
            }
        }
    }

    // MARK: - v2.10.73 (方案③) keyed observable API

    /// 同步查询：命中缓存返回已解码图片，否则 nil。供视图 body 直接读取（主线程）。
    func image(for key: String) -> NSImage? {
        lock.lock(); defer { lock.unlock() }
        if let img = visibleImages[key] ?? cache.object(forKey: key) {
            return img
        }
        return nil
    }

    /// 同步查询该 key 的渲染状态：loaded(命中缓存) / loading(解码中) / failed(失败) / idle(未触发)。
    func state(for key: String) -> ThumbnailState {
        lock.lock(); defer { lock.unlock() }
        if let img = visibleImages[key] ?? cache.object(forKey: key) {
            return .loaded(img)
        }
        if inFlight.contains(key) { return .loading }
        if failedKeys.contains(key) { return .failed }
        return .idle
    }

    /// 触发（或跳过）某 key 的解码。
    /// - in-flight 去重：若该 key 已在缓存 / 已在解码中 / 已知失败，则直接返回，绝不重复解码。
    /// - 否则标记 inFlight（状态转为 .loading 并通知），在后台按内容类型解码，完成后回主线程
    ///   写入缓存并 `objectWillChange.send()`。因为缓存以 key 为维度，late 的旧 key 结果只写到它
    ///   自己的 key，不会污染当前视图，故无需 per-view token 守卫。
    func load(key: String, content: SlotContent, specialSlotId: String, slot: Int) {
        lock.lock()
        if visibleImages[key] != nil || cache.object(forKey: key) != nil || inFlight.contains(key) || failedKeys.contains(key) {
            lock.unlock()
            return
        }
        inFlight.insert(key)
        lock.unlock()
        notifyChangeOnMain()  // 状态转为 .loading

        // v2.11.0「槽位缩略图手动上传」：手动缩略图**优先级最高**，压过下面所有自动生成分支。
        //
        // 放在这里（而不是在视图层做 if/else 二选一）的三个理由：
        // 1. 手动图与自动图共用同一套 key/缓存/驱逐/in-flight 去重协议，不引入第二条状态机。
        //    key 尾部已编入 `::m{id}`（见 SlotContent.thumbnailKey），换图/清图自然失效。
        // 2. 空槽守卫在其后 —— 空槽也能有手动封面图，不会被 `content.isEmpty` 提前短路掉。
        // 3. 磁盘字节缺失时不 return，而是**继续往下走自动逻辑**，等价于优雅降级而非白屏。
        // v2.14.0：手动缩略图的字节按**组 id 选库**取。画布私有组的内容住在
        // `canvas/private_slots`，写死 `.shared` 会让画布私有节点的手动封面图永远取不到文件，
        // 静默降级成自动缩略图 —— 一个只在画布里出现、且看起来像"图没设上"的 bug。
        if let manualId = content.manualThumbnailId, !manualId.isEmpty,
           let manualURL = SpecialSlotStorage.storage(forGroupId: specialSlotId)
               .manualThumbnailURL(slot, in: specialSlotId) {
            startDecode(key: key, onMissing: {
                self.loadAutomatic(key: key, content: content, specialSlotId: specialSlotId, slot: slot)
            }) { () -> NSImage? in
                let decoded = await ThumbnailDecodeLimiter.shared.run {
                    await Task.detached(priority: .userInitiated) { () -> NSImage? in
                        // 与内联图片同样的 512px 降采样档位：卡片主预览区最大也就这个量级，
                        // 且手动缩略图入库时已压到最长边 1024，这里几乎不做实质缩放。
                        ClipSlotsImageIO.downsampledImage(url: manualURL, maxPixel: 512)
                    }.value
                }
                guard !Task.isCancelled else { return nil }
                if decoded == nil {
                    // 极少数情况：文件存在但解不出（写入中断 / 被外部替换成损坏字节）。
                    // 不静默留白，落回自动缩略图逻辑，用户至少还能看到内容本身的预览。
                    NSLog("[ClipSlots] ThumbnailProvider: manual thumbnail \(manualId) failed to decode for "
                        + "\(specialSlotId)#\(slot); falling back to the automatic thumbnail")
                }
                return decoded
            }
            return
        }

        loadAutomatic(key: key, content: content, specialSlotId: specialSlotId, slot: slot)
    }

    /// 原有的「按内容类型自动生成缩略图」逻辑。v2.11.0 从 `load` 中原样抽出，
    /// 以便手动缩略图解码失败时能干净地回退到这条路径（避免复制粘贴两份分支）。
    /// 注意：调用方已完成 in-flight 标记，本方法只负责产出并 `finish`。
    private func loadAutomatic(key: String, content: SlotContent, specialSlotId: String, slot: Int) {
        // 空槽（理论上网格用 EmptySlotThumbnailView 兜住，此处为防御）：无缩略图。
        guard !content.isEmpty else {
            finish(key: key, image: nil)
            return
        }

        let htmlFile = content.htmlFilePreviewURL

        // 内联图片：走全局 ThumbnailDecodeLimiter 限流 + Task.detached 后台降采样解码，
        // 避免一屏图片卡同时触发数百次全分辨率 ImageIO 解码而卡主线程（沿用原 SlotThumbnailView 逻辑）。
        if htmlFile == nil, content.hasRenderableInlineImage {
            let snapshot = content
            startDecode(key: key) {
                let decoded = await ThumbnailDecodeLimiter.shared.run {
                    await Task.detached(priority: .userInitiated) { () -> NSImage? in
                        snapshot.decodedInlineThumbnail(maxPixel: 512)
                    }.value
                }
                return decoded
            }
            return
        }

        // A real HTML file uses the same asynchronous Quick Look rendering as
        // the asset library. A captured HTML snippet still follows text preview.
        if htmlFile == nil, content.isHTMLDocument {
            finish(key: key, image: nil)
            return
        }

        // 文件（图片文件 / 其它文件如 PDF/压缩包）：复用既有 QuickLook 路径（含 scale 缓存、
        // 10s 看门狗、代次隔离），完成/超时后回调到 finish。
        guard let url = htmlFile ?? content.primaryFileURL else {
            finish(key: key, image: nil)
            return
        }
        thumbnail(for: url, cacheKey: key) { [weak self] image, _ in
            self?.finish(key: key, image: image)
        }
    }

    private func startDecode(key: String, onMissing: (() -> Void)? = nil,
                             operation: @escaping @Sendable () async -> NSImage?) {
        let token = UUID()
        lock.lock()
        decodeTokens[key] = token
        let task = Task {
            let image = await operation()
            self.lock.lock()
            let isCurrent = self.decodeTokens[key] == token
            if isCurrent {
                self.decodeTasks.removeValue(forKey: key)
                self.decodeTokens.removeValue(forKey: key)
            }
            self.lock.unlock()
            guard isCurrent, !Task.isCancelled else { return }
            if image == nil, let onMissing { onMissing(); return }
            self.finish(key: key, image: image)
        }
        decodeTasks[key]?.cancel()
        decodeTasks[key] = task
        lock.unlock()
    }

    /// 解码收尾：清 in-flight，写入缓存（成功）或记录失败态，然后发出合并后的变更通知。
    ///
    /// PERF-2 (v2.10.84): 此前本方法整体（含缓存写入）被 hop 到主线程执行，并在每次完成时无条件
    /// `objectWillChange.send()`。因为 `ThumbnailProvider` 是**单例**、所有 SlotThumbnailView 都以
    /// `@ObservedObject` 观察它，每一次 send 都会让整个槽位网格重新求值。一屏 10 张图 = 10 次
    /// 「开始加载」+ 10 次「完成」通知，且这些回调分散在不同 runloop tick（SwiftUI 只合并同一 tick 内
    /// 的多次变更），于是切组瞬间产生约 20 次全网格重绘 —— 这是切组/滚动掉帧的直接来源。
    ///
    /// 现在：
    /// 1. 缓存写入不再 hop 主线程。它本就由 `lock` 保护，在解码线程直接落盘更快，且能让随后的 body
    ///    求值立刻读到结果（少一次「先 loading 再 loaded」的中间态重绘）。
    /// 2. 通知走 `scheduleCoalescedChangeNotification()`，把一个合并窗口内的多次变更压成 1 次 send。
    private func finish(key: String, image: NSImage?) {
        lock.lock()
        inFlight.remove(key)
        if let image = image {
            cache.setObject(image, forKey: key, cost: ClipSlotsImageIO.pixelCost(of: image))
            if visibleCounts[key, default: 0] > 0 { visibleImages[key] = image }
            failedKeys.remove(key)
        } else {
            failedKeys.insert(key)   // 记录失败，避免无限重试
        }
        lock.unlock()
        scheduleCoalescedChangeNotification()
    }

    /// 在主线程发出**合并后**的 objectWillChange（ObservableObject 通知须在主线程）。
    ///
    /// PERF-2 (v2.10.84): 合并窗口 = 一帧（约 16ms）。窗口内到达的任意多次变更只触发一次 flush，
    /// 从而把「一屏缩略图逐张回填」造成的数十次全网格重绘压到 1~2 次。
    ///
    /// v2.10.86: 记录 `changeEpoch`，使「flush 之后才发生的变更」必然被下一次 flush 覆盖；
    /// 单纯的布尔量去重做不到这一点，且一个 burst 只发一次 send 时那一次若被 SwiftUI 的更新时序
    /// 吞掉就再无补救（表现为切组后整组缩略图停在占位图）。详见属性声明处的长注释。
    private func scheduleCoalescedChangeNotification() {
        lock.lock()
        changeEpoch &+= 1
        if flushScheduled {
            lock.unlock()
            return  // 已有一次 flush 在途；它会读到更新后的 epoch，本次变更必被覆盖
        }
        flushScheduled = true
        lock.unlock()

        DispatchQueue.main.asyncAfter(deadline: .now() + Self.notifyCoalesceWindow) { [weak self] in
            self?.flushChangeNotification()
        }
    }

    /// 主线程执行一次合并通知的投递。
    ///
    /// v2.10.86: 两道保险——
    /// 1. **补发校验 send**：立即 send 之后再于下一个 runloop tick 补发一次。这一次必然落在当前
    ///    SwiftUI 更新轮次之外，因此即使第一次 send 撞上切组的更新/动画窗口被吞掉，缩略图也一定
    ///    会在下一帧被画出来。这是本次回归（「切组不出图，切走再回来才出」）的直接修复点。
    /// 2. **epoch 追平**：若 flush 期间又有新的解码完成（changeEpoch 前进），立刻再排一次 flush，
    ///    绝不会出现「最后一次变更没人通知」的尾部丢失。
    private func flushChangeNotification() {
        lock.lock()
        flushScheduled = false
        let epoch = changeEpoch
        let hasPendingChange = epoch != flushedEpoch
        flushedEpoch = epoch
        lock.unlock()

        guard hasPendingChange else { return }

        objectWillChange.send()

        // 保险 1：下一个 tick 补发。不改变「画什么」（渲染始终是 state(for: currentKey) 的纯函数），
        // 只保证「何时被看到」不再依赖单次 send 的运气。
        DispatchQueue.main.async { [weak self] in
            self?.objectWillChange.send()
        }

        // 保险 2：flush 期间到达的新变更立即安排下一次 flush。
        lock.lock()
        let needsAnotherFlush = changeEpoch != flushedEpoch && !flushScheduled
        if needsAnotherFlush { flushScheduled = true }
        lock.unlock()
        if needsAnotherFlush {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.notifyCoalesceWindow) { [weak self] in
                self?.flushChangeNotification()
            }
        }
    }

    /// 兼容旧调用点的别名（.loading 过渡 / 失效后重渲染），行为统一为「合并通知」。
    private func notifyChangeOnMain() {
        scheduleCoalescedChangeNotification()
    }

    // MARK: - Invalidation

    /// v2.10.86: 切组/切页「新数据已提交」后的收尾刷新。**不动缓存**，因此完整保留 PERF-1
    /// （跨组常驻缓存、A→B→A 秒回）的收益，只做两件低成本、且都不可能造成串图的事：
    ///
    /// 1. 清掉进入组的 `failedKeys`。失败态原本是为了「不无限重试」，但它是永久的：一旦某次解码
    ///    因偶发原因（QuickLook 抖动、10s 看门狗兜底、请求被取消）返回 nil，该 key 就再也不会被
    ///    重试，槽位永久停在占位图。v2.10.83 之前每次切组都会 `invalidateSpecialSlot(oldId)`，
    ///    顺带清掉了离开组的失败态，于是「切走再切回」总能自愈；PERF-1 移除后这条自愈路径也没了。
    ///    这里改为在**进入**某组时给它一次干净的重试机会——只清失败态，不丢任何已解码图片。
    /// 2. 在提交后的这个 tick 触发一次变更通知，让刚提交的新 slots 与缓存状态对齐重渲染
    ///    （即 v2.10.83 之前由 onCommit 的 invalidate 顺带完成、PERF-1 之后缺失的那次通知）。
    ///
    /// 不变量安全性：失败态里从不含图片，清空它只可能导致「重新解码一次」，绝不可能让任何槽位
    /// 显示到别的内容；缓存键仍为 `specialSlotId::slot::contentId::updatedAt`，内容一变键必变。
    func refreshAfterGroupSwitch(specialSlotId: String) {
        let prefix = "\(specialSlotId)::"
        lock.lock()
        let clearedFailures = failedKeys.contains { $0.hasPrefix(prefix) }
        if clearedFailures {
            failedKeys = failedKeys.filter { !$0.hasPrefix(prefix) }
        }
        lock.unlock()
        scheduleCoalescedChangeNotification()
        if clearedFailures {
            NSLog("[ClipSlots] ThumbnailProvider cleared failed keys for prefix=\(prefix) (retry on group switch)")
        }
    }

    /// Invalidate all cached thumbnails and in-flight requests for a specific slot.
    func invalidateSlot(specialSlotId: String, slot: Int) {
        let prefix = "\(specialSlotId)::\(slot)::"
        lock.lock()
        cache.remove { ($0.base as? String)?.hasPrefix(prefix) == true }
        visibleImages = visibleImages.filter { !$0.key.hasPrefix(prefix) }
        for key in Array(decodeTasks.keys) where key.hasPrefix(prefix) {
            decodeTasks.removeValue(forKey: key)?.cancel(); decodeTokens.removeValue(forKey: key)
        }
        // v2.10.3 (P1 fix): fire (not drop) queued completions for invalidated keys,
        // otherwise callers awaiting a thumbnail hang forever (leaking spinners/tasks).
        let dropped = pendingCompletions.filter { $0.key.hasPrefix(prefix) }
        pendingCompletions = pendingCompletions.filter { !$0.key.hasPrefix(prefix) }
        pendingGeneration = pendingGeneration.filter { !$0.key.hasPrefix(prefix) }  // P2-7 (v2.10.16): 同步剔除代次记录
        inFlight = inFlight.filter { !$0.hasPrefix(prefix) }     // v2.10.73 (方案③): 同步剔除进行中标记
        failedKeys = failedKeys.filter { !$0.hasPrefix(prefix) } // v2.10.73 (方案③): 同步剔除失败态，允许重新解码
        lock.unlock()
        notifyCancelled(dropped)
        notifyChangeOnMain()  // v2.10.73 (方案③): 通知观察者按新 key 重渲染
        NSLog("[ClipSlots] ThumbnailProvider invalidateSlot prefix=\(prefix)")
    }

    /// Invalidate all cached thumbnails and in-flight requests for an entire special slot.
    func invalidateSpecialSlot(specialSlotId: String) {
        let prefix = "\(specialSlotId)::"
        lock.lock()
        cache.remove { ($0.base as? String)?.hasPrefix(prefix) == true }
        visibleImages = visibleImages.filter { !$0.key.hasPrefix(prefix) }
        for key in Array(decodeTasks.keys) where key.hasPrefix(prefix) {
            decodeTasks.removeValue(forKey: key)?.cancel(); decodeTokens.removeValue(forKey: key)
        }
        let dropped = pendingCompletions.filter { $0.key.hasPrefix(prefix) }
        pendingCompletions = pendingCompletions.filter { !$0.key.hasPrefix(prefix) }
        pendingGeneration = pendingGeneration.filter { !$0.key.hasPrefix(prefix) }  // P2-7 (v2.10.16): 同步剔除代次记录
        inFlight = inFlight.filter { !$0.hasPrefix(prefix) }     // v2.10.73 (方案③): 同步剔除进行中标记
        failedKeys = failedKeys.filter { !$0.hasPrefix(prefix) } // v2.10.73 (方案③): 同步剔除失败态，允许重新解码
        lock.unlock()
        notifyCancelled(dropped)
        notifyChangeOnMain()  // v2.10.73 (方案③): 通知观察者按新 key 重渲染
        NSLog("[ClipSlots] ThumbnailProvider invalidateSpecialSlot prefix=\(prefix)")
    }

    func clearCache() {
        lock.lock()
        cache.removeAll()
        // OS pressure also invokes this legacy hook. Keep images still owned by
        // visible views; they're released as soon as those views disappear.
        for key in Array(decodeTasks.keys) where visibleCounts[key, default: 0] == 0 {
            decodeTasks.removeValue(forKey: key)?.cancel(); decodeTokens.removeValue(forKey: key)
        }
        let dropped = pendingCompletions.filter { visibleCounts[$0.key, default: 0] == 0 }
        pendingCompletions = pendingCompletions.filter { visibleCounts[$0.key, default: 0] > 0 }
        pendingGeneration = pendingGeneration.filter { visibleCounts[$0.key, default: 0] > 0 }
        inFlight = inFlight.filter { visibleCounts[$0, default: 0] > 0 }
        failedKeys.removeAll()   // v2.10.73 (方案③): 一并清空失败态
        lock.unlock()
        notifyCancelled(dropped)
        notifyChangeOnMain()  // v2.10.73 (方案③): 通知观察者重渲染
    }

    /// Fire dropped/queued completions with a nil image so no caller is left hanging
    /// when its in-flight request is invalidated before QuickLook returns.
    private func notifyCancelled(_ dropped: [String: [(NSImage?, String) -> Void]]) {
        for (key, completions) in dropped {
            for completion in completions {
                DispatchQueue.main.async { completion(nil, key) }
            }
        }
    }
}
