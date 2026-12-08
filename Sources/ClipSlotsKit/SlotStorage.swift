import Foundation

/// A-2 / A-5 (v2.10.31): snapshot a directory tree using APFS copy-on-write `clonefile(2)`
/// when possible (sub-millisecond, constant-time, leaves the source in place), falling back
/// to a physical `copyItem` on non-APFS / cross-volume filesystems where the clone fails.
/// Used to take `.trash` snapshots INSIDE the cross-process storage lock without blocking
/// every other process for the whole duration of a multi-hundred-MB physical copy.
@discardableResult
func cloneOrCopyItem(at src: URL, to dst: URL) -> Bool {
    let rc = src.path.withCString { s in dst.path.withCString { d in clonefile(s, d, 0) } }
    if rc == 0 { return true }
    do {
        try FileManager.default.copyItem(at: src, to: dst)
        return true
    } catch {
        NSLog("[ClipSlots] cloneOrCopyItem FAIL: \(ApplicationDiagnostics.error(error))")
        return false
    }
}

/// P0 (v2.10.62): single-file variant used when staging an EXISTING externalized `.bin`
/// (immutable, content-addressed by attachment UUID) inside the cross-process storage lock.
/// The previous path used `cloneOrCopyItem`, whose non-APFS/cross-volume fallback is a
/// physical `copyItem` — for a GB-scale attachment that holds the lock for tens of seconds
/// and freezes every other GUI/CLI write. Tiered strategy avoids the byte copy whenever
/// possible:
///   1) `clonefile(2)` — APFS copy-on-write, sub-millisecond, constant time.
///   2) `link(2)` hardlink — same-volume O(1) metadata op (covers HFS+/ExFAT-on-same-volume).
///      Safe because `.bin` files are never mutated in place (edits always go staging→atomic
///      swap), so transiently sharing an inode between the live slot dir and staging is correct;
///      after `replaceItemAt` deletes the old slot dir the link count simply drops back to 1.
///   3) physical `copyItem` — only genuinely cross-volume sources, where a copy is unavoidable.
@discardableResult
func cloneLinkOrCopyFile(at src: URL, to dst: URL) -> Bool {
    let crc = src.path.withCString { s in dst.path.withCString { d in clonefile(s, d, 0) } }
    if crc == 0 { return true }
    let lrc = src.path.withCString { s in dst.path.withCString { d in link(s, d) } }
    if lrc == 0 { return true }
    do {
        try FileManager.default.copyItem(at: src, to: dst)
        return true
    } catch {
        NSLog("[ClipSlots] cloneLinkOrCopyFile FAIL: \(ApplicationDiagnostics.error(error))")
        return false
    }
}

/// P0 (v2.10.99): 把【外部源文件】的字节摄取（ingest）进槽位自有的 `attachments/` 目录。
///
/// 与 `cloneLinkOrCopyFile` 的关键区别：**绝不使用 `link(2)` 硬链接**。硬链接会让我们的
/// `.bin` 与用户源文件共享 inode——用户之后原位编辑（或某些编辑器的截断写）会顺带改坏我们
/// 这份「快照」，违背 `.bin` 一经写入内容不变的架构假设（`AttachmentTextCache` 等据此永不失效）。
/// 源文件是外部世界、不受我们控制，故只用两级：
///   1) `clonefile(2)` —— APFS copy-on-write，亚毫秒、恒定时间，写时才分裂，语义上就是快照。
///   2) 物理 `copyItem` —— 非 APFS / 跨卷时不可避免地真拷字节。
@discardableResult
func ingestExternalFile(at src: URL, to dst: URL) -> Bool {
    guard src.isFileURL,
          (try? src.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return false }
    let crc = src.path.withCString { s in dst.path.withCString { d in clonefile(s, d, 0) } }
    if crc == 0 { return true }
    do {
        try FileManager.default.copyItem(at: src, to: dst)
        return true
    } catch {
        NSLog("[ClipSlots] ingestExternalFile FAIL: \(ApplicationDiagnostics.error(error))")
        return false
    }
}

/// P1-A (v2.10.44): errors surfaced by the slot write path so the caller can abort an
/// atomic swap (and roll back) instead of silently persisting a lossy payload.
enum SlotStorageError: Error {
    /// externalizeAttachments 情形 2（把本已外置的 `.bin` 克隆进 staging）失败。抛出后
    /// writeSlotContent 的 catch 会清理 staging 并保留原槽目录（含现存字节），本次写入整体回滚，
    /// 宁可失败也不把「storagePath=nil」的 attachments.json 连同原子 swap 写出去 —— 后者会让旧
    /// `.bin` 随整槽目录被替换而永久丢失。
    case attachmentExternalizeFailed(slot: Int, attachment: UUID, source: String)

    /// P0 (v2.10.99): externalizeAttachments 情形 2.5（把外部源文件的字节摄取进槽位自有
    /// `attachments/` 目录）失败。同样抛出以回滚整槽写入——绝不退化成「静默写入一条纯路径引用」，
    /// 那会让用户误以为附件已安全存档，而实际上源文件一旦被清理（尤其 /tmp 下的临时文件）附件即
    /// 永久失效且无法从 .trash 恢复。这正是 v2.10.98 及之前版本附件丢失的根因形态。
    case attachmentIngestFailed(slot: Int, attachment: UUID, source: String)
}

struct SlotManifest: Codable {
    struct Entry: Codable {
        let description: String
        let itemCount: Int
        let slot: Int
        let totalBytes: Int
        let types: [String]
        let updatedAt: String
    }

    var entries: [Entry] = []
    var version: Int = 1
}

/// P1-6 (v2.10.9): a stat(2)-derived fingerprint of a slot directory used to
/// decide whether the in-memory cache is still fresh. The old signal was the
/// directory modificationDate, but on 1-second-granularity volumes (HFS+, SMB,
/// NFS) a same-second write by the CLI shared the same mtime and was missed.
/// writeSlotContent swaps the WHOLE slot dir via replaceItemAt, so its inode
/// changes on every write — combining st_ino with the full-resolution mtime
/// (sec AND nsec) and st_size makes a same-second external write detectable.
struct DirFingerprint: Equatable {
    let ino: UInt64
    let mtimeSec: Int
    let mtimeNsec: Int
    let size: Int64
}

public final class SlotStorage {
    public static let shared = SlotStorage()

    /// P2-B (v2.10.44): invoked right after a lazy inline→external attachment migration
    /// writes into the LIVE slot dir (`.bin` files + rewritten `attachments.json`). The
    /// migration is triggered by a READ (`get()` slow path), not by a normal GUI write
    /// entry point, so the GUI's FSEvents watcher would otherwise see it as an EXTERNAL
    /// write and fire a redundant `reloadAll()` right after upgrade. The GUI registers a
    /// hook here (typically `suppressWatcher()`) so the migration write is treated as a
    /// self-write. Stays nil in the CLI (no watcher) → a harmless no-op. Kit cannot
    /// reference the GUI watcher directly, hence this injection point.
    public static var didWriteLiveSlotDir: (() -> Void)?

    private let baseURL: URL
    private let cache = SlotBodyMemoryCache()
    // P1-6 (v2.10.9): last-seen on-disk fingerprint per cached slot. `get` compares
    // it against a freshly-stat'd fingerprint so a value written by another process
    // (CLI) is picked up on the very next read, even on coarse-mtime volumes where
    // the old modificationDate signal (P2-15, v2.10.8) missed same-second writes.
    private var cacheFingerprint: [Int: DirFingerprint] = [:]
    // v2.11.7 hotfix11: 全局搜索扫描缓存（textOnly 内容，见 searchScanSnapshot）。与 `cache` 分开
    // 存：`cache` 是「用户真的打开过这个槽位」的完整内容（含图片字节），扫描缓存只装文本，专门给
    // 搜索用。GUI 每敲一个字符就重算一次全库搜索（0.2s 去抖），没有这层缓存的话 13 组 × 10 槽会
    // 每次都重读一遍磁盘；有了它，后续按键只剩一次 stat 指纹比对。指纹变了立即重读，所以 CLI 或
    // 其他进程的外部写入照样能在下一次搜索里出现。
    private let scanCache = SlotBodyMemoryCache()
    private var scanCacheFingerprint: [Int: DirFingerprint] = [:]
    private var libraryCache: [Int: LibrarySummary] = [:]
    private var libraryFingerprints: [Int: DirFingerprint] = [:]
    // P0-1 (v2.10.38): in-memory label cache + per-slot label.txt fingerprint. `getLabel`
    // previously took the cross-process StorageLock and synchronously read `label.txt` on
    // EVERY call. `allSearchableSlots()` (global search) invokes it once per slot on the main
    // thread, so a large multi-group library paid N flock acquisitions + N synchronous file
    // reads on the main thread → opening/typing search froze (the "head culprit" in the
    // v2.10.37 analysis). This mirrors the `cache`/`cacheFingerprint` design used by `get()`:
    // serve the label from memory whenever the label.txt fingerprint is unchanged, and only
    // touch the lock + disk on a genuine miss. `label == nil` (no label.txt) is cached too,
    // distinguished from "not cached" by key presence. Guarded by `queue` like `cache`.
    private var labelCache: [Int: String?] = [:]
    private var labelCacheFingerprint: [Int: DirFingerprint?] = [:]
    // P0-3 (v2.10.38): read paths use a SHORT lock timeout so a main-thread read never blocks
    // for the full write timeout (5s) while a big import holds the lock in bursts. On timeout
    // both `get()` and `getLabel()` gracefully serve the last-known cached value, so bounding
    // the wait trades a rare re-read for eliminating the "everything spins 5s" beachball.
    private static let readLockTimeout: TimeInterval = 2.0
    // ST-2 (v2.10.15): slots whose attachments.json PHYSICALLY EXISTS but FAILED to
    // decode (genuine corruption), as opposed to a slot that is legitimately empty.
    // Set/cleared by readSlotContent and consulted by writeSlotContent so an empty
    // attachments payload cannot atomically overwrite (physically delete) a corrupt
    // attachments.json — mirroring the index-layer refusingToOverwriteWithEmpty
    // poison guard in SpecialSlotStorage. Accessed only on `queue` (get/set both hop
    // through queue.sync), so a plain Set needs no extra locking.
    private var attachmentDecodeFailedSlots: Set<Int> = []
    // DS-3 / CR-3 (v2.10.30): once the owning slot group is deleted, its `SlotStorage`
    // instance must never write again. A lingering reference (retained by the UI, a watcher
    // callback, or an in-flight task captured before the delete) could otherwise call set()
    // and physically recreate the group's slot directory on disk — a "phantom group" that
    // reappears with orphaned data on the next reload. `SpecialSlotStorage` marks the cached
    // instance invalidated when it evicts the group; every write path checks this flag and
    // refuses. Guarded by `queue` like the rest of the mutable state.
    private var invalidated = false
    private let queue: DispatchQueue
    // ST-5 (v2.10.15): the diagnostic manifest rebuild (updateManifest) walks every
    // slot directory off disk. It previously ran on the shared serial `queue`, so a
    // large rebuild blocked the get/set hot path (both use queue.sync). manifest.json
    // is a write-only diagnostic (readManifest has no callers) and updateManifest
    // touches ONLY the filesystem (no in-memory cache/state), so running it on a
    // dedicated serial queue moves the rebuild entirely off the hot path without
    // changing behavior or introducing data races.
    private let manifestQueue = DispatchQueue(label: "com.clipslots.storage.manifest", qos: .utility)
    private let schedulesManifestUpdates: Bool
    // P1-1 (v2.10.53): 移除共享的 encoder / decoder 实例。JSONEncoder / JSONDecoder 非线程安全，而
    // updateManifest 自 ST-5(v2.10.15) 起跑在独立的 manifestQueue，主存储写路径（编码 meta / 附件外置后的
    // attachments.json / 迁移数据）跑在 `queue`；两条队列并发调用同一 encoder 属真实 data race——轻则 manifest
    // 损坏，重则 attachments.json 字节错乱致附件元数据丢失（叠加 v2.10.41–44 附件字节外置后果更严重）。
    // 改为在每个编解码点创建局部实例（无自定义配置，创建成本极低），彻底消除跨队列共享。

    public init(slotsDir: URL? = nil) {
        schedulesManifestUpdates = true
        queue = DispatchQueue(label: "com.clipslots.storage", qos: .utility)
        if let slotsDir {
            baseURL = slotsDir
        } else {
            baseURL = ClipSlotsPaths.slots
        }
        do {
            try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        } catch {
            NSLog("[ClipSlots] SlotStorage init: failed to create base dir: \(ApplicationDiagnostics.error(error))")
        }
        // P1-5 (v2.10.9): sweep any `.tmp_slot_*` staging dirs orphaned by a crash
        // (before replaceItemAt/moveItem completed) so they don't accumulate forever.
        cleanupStagingDirs()
    }

    /// A global read must not create directories, sweep staging files or retain
    /// one storage/queue pair for every group in the library.
    private init(searchDirectory: URL) {
        schedulesManifestUpdates = false
        baseURL = searchDirectory
        // This reader exists only for an explicit foreground search. Background
        // summaries and maintenance retain their utility scheduling.
        queue = DispatchQueue(label: "com.clipslots.search-reader", qos: .userInitiated)
    }

    /// Move staging is private to a transaction holding StorageLock. Real slot
    /// writes are synchronous; a diagnostic worker would need that same lock to
    /// read labels, so draining it before the directory swap would deadlock.
    init(moveStagingDirectory: URL) {
        baseURL = moveStagingDirectory
        schedulesManifestUpdates = false
        queue = DispatchQueue(label: "com.clipslots.move-staging", qos: .userInitiated)
    }

    public static func searchCandidates(slotsDir: URL, slotCount: Int, query: String,
                                        isCancelled: () -> Bool = { false }) -> [Int: SlotContent] {
        searchCandidatesResult(slotsDir: slotsDir, slotCount: slotCount, query: query,
                               isCancelled: isCancelled).slots
    }

    public static func searchCandidatesResult(slotsDir: URL, slotCount: Int, query: String,
                                              includeEmpty: Bool = false,
                                              isCancelled: () -> Bool = { false }) -> SlotSearchReadResult {
        guard !isCancelled() else { return .incomplete }
        guard slotCount > 0 else { return .init(slots: [:], isComplete: true) }
        // Both cache and rebuild paths return exact Swift keyword matches; callers
        // can apply media filters without rebuilding the keyword haystack.
        // Persisted-cache hits still install the bounded event watcher for this
        // explicitly searched library; a startup cache hit must not skip it.
        let eventHints = SlotSearchChangeMonitor.shared.hints(group: slotsDir)
        if let hits = SlotSearchSnapshotCache.shared.query(group: slotsDir, slotCount: slotCount,
                                                          query: query, includeEmpty: includeEmpty,
                                                          isCancelled: isCancelled) {
            return .init(slots: includeEmpty ? hits : hits.filter { !$0.value.isEmpty }, isComplete: true)
        }
        guard !isCancelled() else { return .incomplete }
        let reader = SlotStorage(searchDirectory: slotsDir)
        var snapshot = reader.searchScanResult(slotCount: slotCount, isCancelled: isCancelled,
                                               eventHints: eventHints, includeEmpty: includeEmpty)
        // An uncooperative external writer can change a stamped file mid-read.
        // Retry once after the rejected snapshot; never persist a partial read.
        if !snapshot.isComplete && !isCancelled() {
            snapshot = reader.searchScanResult(slotCount: slotCount, isCancelled: isCancelled,
                                                eventHints: eventHints, includeEmpty: includeEmpty)
        }
        guard snapshot.isComplete, !isCancelled() else { return .incomplete }
        let hits = snapshot.slots.filter { slot, content in
            !isCancelled() && SlotSearchIndex.matches(slot: slot, content: content,
                                                      label: content.label ?? "", query: query)
        }
        return isCancelled() ? .incomplete : .init(slots: hits, isComplete: true)
    }

    /// P1-6 (v2.10.9): compute a slot directory's stat(2) fingerprint. Returns nil
    /// if the path cannot be stat'd (e.g. the slot dir does not exist yet).
    private func dirFingerprint(_ path: String) -> DirFingerprint? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return DirFingerprint(
            ino: UInt64(st.st_ino),
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec,
            size: Int64(st.st_size)
        )
    }

    /// P1-5 (v2.10.9): remove orphaned atomic-write staging directories. With no
    /// argument it removes every `.tmp_slot_*` entry under baseURL (startup sweep);
    /// with `slot` it removes only `.tmp_slot_<slot>_*` entries (per-slot sweep run
    /// before a fresh write). A crash between staging and the atomic swap would
    /// otherwise leave these dirs behind permanently.
    private func cleanupStagingDirs(slot: Int? = nil) {
        let prefix = slot.map { ".tmp_slot_\($0)_" } ?? ".tmp_slot_"
        // DS-2 (v2.10.30): the startup sweep (slot == nil) previously deleted EVERY
        // `.tmp_slot_*` unconditionally. If another process (the `clipslots` CLI, or a second
        // GUI) is atomically writing a slot at the exact moment this instance starts up, its
        // in-flight staging dir would be wiped mid-write — corrupting that write. Only reap
        // staging dirs that are demonstrably stale (older than the threshold); a genuine crash
        // orphan is always far older, while a live atomic write completes within milliseconds.
        // The per-slot sweep (slot != nil) stays unconditional: it runs in THIS process right
        // before we (re)write that same slot, so there is no concurrent writer to protect.
        let isStartupSweep = (slot == nil)
        // Stat only staging candidates; normal slot directories need no resource
        // prefetch when a group handle is created during a library scan.
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: baseURL.path) else { return }
        // STG-3 (v2.10.32): the startup sweep judged staleness by the staging DIRECTORY's mtime.
        // But a directory's mtime only updates when entries are added/removed, NOT while a large
        // file is being written into item_0/*.bin. A single-file write that takes > threshold
        // (e.g. a 1GB attachment) leaves the dir mtime frozen at creation time, so another
        // process starting up would treat the still-active staging dir as stale and delete it
        // mid-write, failing the legitimate large write. Fix: (1) judge staleness by the MOST
        // RECENT mtime found anywhere in the staging subtree (a live write keeps bumping the
        // .bin file mtime), and (2) widen the threshold substantially so slow-but-legit writes
        // are never reaped.
        let staleThreshold: TimeInterval = 600
        let now = Date()
        for name in names where name.hasPrefix(prefix) {
            let entry = baseURL.appendingPathComponent(name, isDirectory: true)
            if isStartupSweep {
                let latest = latestModificationDate(in: entry)
                if let latest, now.timeIntervalSince(latest) < staleThreshold { continue }
            }
            try? FileManager.default.removeItem(at: entry)
        }
    }

    /// STG-3 (v2.10.32): return the most recent contentModificationDate found anywhere in the
    /// directory subtree rooted at `url` (including `url` itself). Used to decide whether a
    /// staging directory is truly orphaned vs. an in-progress large write. A live write keeps
    /// touching a deep `.bin` file even when the parent directory's own mtime is stale.
    private func latestModificationDate(in url: URL) -> Date? {
        var latest = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []) {
            for case let child as URL in enumerator {
                if let m = try? child.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    if latest == nil || m > latest! { latest = m }
                }
            }
        }
        return latest
    }

    // MARK: - Slot Content

    public func get(_ slot: Int) -> SlotContent {
        // Preserve the historical public contract: the degraded "unknown" state (lock busy
        // AND never cached) maps to an empty placeholder. Callers that make DESTRUCTIVE
        // decisions off emptiness must instead use `loadContentOrUnknown` and treat nil as
        // "unknown, do not overwrite" (see isSlotEmpty, P1-C v2.10.44).
        return loadContentOrUnknown(slot) ?? SlotContent()
    }

    /// P1-01 (v2.10.45): UNKNOWN-aware public read for read-modify-write callers that must
    /// PRESERVE fields (e.g. attachments carried over on a text/HTML edit). Returns nil ONLY
    /// in the degraded UNKNOWN case (cross-process lock busy AND this slot never cached);
    /// every other path returns a real value. Unlike `get()`, it does NOT collapse UNKNOWN
    /// into an empty placeholder. A caller that copies `get(slot).attachments` into a fresh
    /// SlotContent and then persists it would, on UNKNOWN, silently blank the attachments and
    /// let the staging→atomic-swap drop the externalized `attachments/` bytes permanently.
    /// Such callers MUST use this and ABORT the write when it returns nil.
    public func getOrUnknown(_ slot: Int) -> SlotContent? {
        return loadContentOrUnknown(slot)
    }

    /// Shared core for `get()` / `isSlotEmpty`. Returns nil ONLY in the degraded case where
    /// the cross-process lock could not be acquired AND this slot has never been cached — i.e.
    /// the on-disk content is genuinely UNKNOWN (NOT known-empty). Every other path returns a
    /// real value (fresh cache hit, locked disk read, or last-known cache on lock-busy).
    private func loadContentOrUnknown(_ slot: Int) -> SlotContent? {
        let slotDir = baseURL.appendingPathComponent(String(slot))
        // PERF (switch lag): fast cache-hit path that does NOT take the cross-process
        // flock. Page/group switching reloads EVERY slot of the target group (loadSlots)
        // AND probes slots for the auto-mode cursor previews, so `get` is called dozens
        // of times per switch. The old implementation wrapped the whole body — including
        // the common cache-hit branch — in `StorageLock.withLock`, so each cache hit paid
        // for a flock acquire + holder-PID file write + release (plus spin-retries when
        // the CLI/FSEvents watcher held the lock). That per-slot syscall overhead is what
        // made switching feel progressively laggier as data grew.
        //
        // Correctness: the in-memory cache is guarded by the in-process serial `queue`;
        // the `dirFingerprint` stat below (st_ino + full-resolution mtime + size) detects
        // any external (CLI) write, so a stale value can never be served without a re-read.
        // No disk I/O of slot payloads happens on this path, so the cross-process lock is
        // unnecessary here — it is still taken on the slow path where we actually read.
        let diskFP = dirFingerprint(slotDir.path)
        if let cached = queue.sync(execute: {
            cache[slot].flatMap { cacheFingerprint[slot] == diskFP ? $0 : nil }
        }) {
            return cached
        }

        // Slow path (cache miss or external change): read under the cross-process lock so
        // the directory enumeration cannot race a concurrent atomic slot swap.
        // P0-3 (v2.10.38): use the SHORT read timeout so a main-thread read never waits the full
        // 5s while a big import holds the lock in bursts; on timeout we fall through to the
        // last-known cached value below (never synthesize an empty slot).
        if let content = try? StorageLock.shared.withLock(timeout: SlotStorage.readLockTimeout, {
            queue.sync {
                // Re-check inside the lock: another thread may have populated the cache
                // (or an external write may have landed) while we waited for the flock.
                let fp = dirFingerprint(slotDir.path)
                if let cached = cache[slot], cacheFingerprint[slot] == fp {
                    return cached
                }
                let content = readSlotContent(from: slotDir)
                cache[slot] = content
                // Step 2 (v2.10.42): readSlotContent 可能触发老数据懒迁移（写 .bin + 改写
                // attachments.json），改变了 slotDir 指纹。这里在读之后重新 stat 一次指纹再缓存，
                // 否则下一次 get() 会因指纹不匹配而多做一次无谓的整槽重读。
                cacheFingerprint[slot] = dirFingerprint(slotDir.path)
                return content
            }
        }) {
            return content
        }

        // DS-1 (v2.10.30): the cross-process lock could not be acquired (storage busy /
        // timeout). Previously we fell through to `?? SlotContent()`, handing back a FRESH
        // EMPTY slot. That "假空槽" is dangerous: it makes real content look lost in the UI
        // and, worse, could feed an overwrite decision that wipes the still-intact disk data.
        // Never synthesize an empty slot on a lock failure — serve the last-known cached
        // value instead.
        if let cached = queue.sync(execute: { cache[slot] }) {
            NSLog("[ClipSlots] SlotStorage.get slot=\(slot): lock busy, serving cached value (not empty)")
            return cached
        }
        // P1-C (v2.10.44): lock busy AND never cached → the slot's content/emptiness is
        // genuinely UNKNOWN. Return nil so a caller making an overwrite decision (isSlotEmpty
        // → auto-store / auto-paste "find empty slot") never treats it as free and clobbers
        // still-intact disk data. `get()` maps this back to an empty placeholder for its
        // historical read contract.
        NSLog("[ClipSlots] SlotStorage.get slot=\(slot): lock busy and no cache; content UNKNOWN")
        return nil
    }


    /// PERF (switch lag): cheap emptiness probe that does NOT load item payloads into
    /// memory. Mirrors `SlotContent.isEmpty` (main items empty AND attachments empty) but
    /// only stats / enumerates directory entries instead of reading every `.bin` blob.
    ///
    /// The auto-store / auto-paste cursor previews (`recomputeAutoPreviews`) run on EVERY
    /// page/group switch and previously tested emptiness via `get().isEmpty`, which forced
    /// a full-content disk read (all image/file bytes) of each probed slot — and, with
    /// "自动切换" on, across many groups/pages. Probing the filesystem shape instead keeps
    /// that scan proportional to the number of directory entries, not the payload size.
    public func isSlotEmpty(_ slot: Int) -> Bool {
        let slotDir = baseURL.appendingPathComponent(String(slot))
        let diskFP = dirFingerprint(slotDir.path)
        // Reuse the in-memory cache when fresh — avoids any filesystem work at all.
        if let cached = queue.sync(execute: {
            cache[slot].flatMap { cacheFingerprint[slot] == diskFP ? $0 : nil }
        }) {
            return cached.isEmpty
        }

        let result = probeSlotEmptyOnDisk(slotDir)
        // A-4 (v2.10.31): the probe above enumerates attachments.json + item_* dirs with
        // several non-atomic I/O calls while holding NEITHER the StorageLock NOR queue.sync.
        // A concurrent `replaceItemAt` (CLI/GUI overwrite swaps the whole slot dir) can be
        // observed mid-flight, yielding a TORN result (e.g. saw the old empty attachments.json
        // but not the freshly-written item_*, or vice versa). Basing an auto-store / auto-paste
        // "find empty slot" decision on a torn read risks overwriting live data. If the slot
        // dir fingerprint changed during the probe, the read was potentially torn — fall back
        // to the authoritative `get()`, which reads the full slot under the cross-process lock.
        if dirFingerprint(slotDir.path) != diskFP {
            // A-4 (v2.10.31): torn read → resolve authoritatively under the cross-process lock.
            // P1-C (v2.10.44): if even the authoritative read cannot determine state (lock busy
            // AND never cached → loadContentOrUnknown returns nil), do NOT report empty. An
            // auto-store / auto-paste "find empty slot" decision would otherwise treat an UNKNOWN
            // slot as free and overwrite still-intact disk data. Externalizing attachment bytes
            // widened the lock-contention surface, raising the odds of hitting this path, so a
            // genuinely-unknown slot is conservatively reported as NON-empty.
            if let content = loadContentOrUnknown(slot) {
                NSLog("[ClipSlots] isSlotEmpty slot=\(slot): dir changed during probe, recomputed via authoritative read")
                return content.isEmpty
            }
            NSLog("[ClipSlots] isSlotEmpty slot=\(slot): state UNKNOWN (lock busy, no cache) after torn read; reporting NON-empty to avoid overwrite")
            return false
        }
        return result
    }

    /// A-4 (v2.10.31): the lock-free filesystem shape probe, extracted so `isSlotEmpty`
    /// can re-run it / fall back to a locked `get()` when it detects a torn read.
    private func probeSlotEmptyOnDisk(_ slotDir: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: slotDir.path, isDirectory: &isDir), isDir.boolValue else {
            return true
        }
        // P0-2 (v2.10.36): non-empty attachments.json → slot is not empty, but do NOT read
        // the whole file. Attachments are stored INLINE as base64 in attachments.json, so a
        // slot with a large attachment yields a multi-MB JSON file. The old probe did
        // `Data(contentsOf:) + JSONDecode([SlotAttachment])`, materializing every base64 blob
        // just to test `!isEmpty` — O(attachment bytes) per call. recomputeAutoPreviews (自动
        // 切换 default ON) scans isSlotEmpty across ALL groups/pages on every switch/action via
        // the auto-advance cursor, and those cross-group probes never populate the content
        // cache, so after a large (~1.6GB) pack import every UI action re-read hundreds of MB
        // on the main thread → 3-5s beachball. Replace with an O(1) head-window scan.
        let attachmentsURL = slotDir.appendingPathComponent("attachments.json")
        if attachmentsJSONHasEntry(attachmentsURL) {
            return false
        }
        // Any item_* dir containing at least one .bin file → not empty.
        if let entries = try? fm.contentsOfDirectory(at: slotDir, includingPropertiesForKeys: nil) {
            for itemDir in entries where itemDir.lastPathComponent.hasPrefix("item_") {
                if let files = try? fm.contentsOfDirectory(at: itemDir, includingPropertiesForKeys: nil),
                   files.contains(where: { $0.pathExtension == "bin" }) {
                    return false
                }
            }
        }
        return true
    }

    /// P0-2 (v2.10.36): O(1) "does attachments.json contain at least one entry?" check that
    /// avoids reading/decoding the (potentially multi-MB, inline-base64) file. attachments.json
    /// is a JSON array: an empty list serializes to `[]` (no `{`), while any element makes it
    /// `[{...}]` — the first object-open `{` sits within the first few bytes right after `[`
    /// (the encoder emits compact JSON, no indentation). We read only a small head window and
    /// look for `{` (0x7B). Missing/unreadable file → treated as no entry (empty). A corrupt or
    /// truncated file that still contains `{` is conservatively treated as NON-empty, matching
    /// the project-wide "never mistake real data for an empty slot" invariant.
    private func attachmentsJSONHasEntry(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 64)) ?? Data()
        return head.contains(0x7B) // '{'
    }

    @discardableResult
    public func set(_ slot: Int, content: SlotContent, replacingLabel: Bool = false,
                    preparedBody: PreparedSlotBody? = nil, attachmentSources: [UUID: URL] = [:]) -> Bool {
        // DS-3 / CR-3 (v2.10.30): a deleted group's storage must never write again.
        if isInvalidated {
            NSLog("[ClipSlots] SlotStorage.set slot=\(slot): refused — storage invalidated (group deleted)")
            return false
        }
        // v2.9.4 (#4): wrap the whole write in the cross-process lock so a CLI and
        // the GUI cannot clobber each other. flock is acquired OUTSIDE `queue`
        // (StorageLock uses its own NSRecursiveLock), never dispatched onto the
        // serial `queue`, so no queue.sync self-deadlock is possible. A lock
        // timeout degrades to a failed write (returns false) rather than a hang.
        return (try? StorageLock.shared.withLock {
            let ok: Bool = queue.sync {
                // A-1 (v2.10.31): re-check invalidation INSIDE the lock+queue. The pre-lock
                // `isInvalidated` guard above is a TOCTOU window: while this call waited for the
                // cross-process flock, the owning group could have been deleted + invalidated by
                // another thread/process. Writing now would resurrect the group's slot directory
                // ("phantom group"). `invalidated` is guarded by `queue`, so reading it here is safe.
                if invalidated {
                    NSLog("[ClipSlots] SlotStorage.set slot=\(slot): refused inside lock — invalidated while awaiting lock")
                    return false
                }
                do {
                    let persisted = try writeSlotContent(content, to: slot, replacingLabel: replacingLabel,
                                                         preparedBody: preparedBody, attachmentSources: attachmentSources)
                    // P2-C (v2.10.44): cache the PERSISTED attachments (data=nil, storagePath →
                    // on-disk `.bin`) rather than the caller's `content`, which still carries the
                    // inline attachment bytes. Caching `content` kept those bytes resident until
                    // the NEXT get() re-read from disk, deferring the memory win the externalization
                    // was meant to deliver. Converging the cache to the on-disk shape here releases
                    // the inline attachment bytes immediately.
                    var cachedContent = content
                    cachedContent.items = persisted.items
                    cachedContent.managedBodyFiles = persisted.managedBodyFiles
                    cachedContent.attachments = persisted.attachments
                    // v2.11.0: 缓存必须收敛到「磁盘真实形态」——用存储层归一化后的 id，而不是调用方
                    // 传进来的原值（字节缺失时会被降级为 nil）。同时清掉瞬态字节载荷，否则这份缓存会
                    // 把整张图长期驻留在内存里（与上面释放内联附件字节的动机完全一致）。
                    cachedContent.manualThumbnailId = persisted.manualThumbnailId
                    cachedContent.pendingManualThumbnailData = nil
                    cache[slot] = cachedContent
                    // P2-7 (v2.10.9): backfill the fingerprint with the freshly-written
                    // slot dir so the next get() serves the cache instead of doing a full
                    // disk re-read (the atomic swap changed the dir's inode/mtime/size).
                    let slotDir = baseURL.appendingPathComponent(String(slot))
                    cacheFingerprint[slot] = dirFingerprint(slotDir.path)
                    // hotfix11: 丢弃这个槽的搜索扫描缓存。虽然它有指纹护栏，但不能把「改完能不能
                    // 搜到新内容」这种正确性押在 mtime 粒度上——下次搜索走 `cache` 的新鲜命中即可。
                    scanCache[slot] = nil
                    scanCacheFingerprint.removeValue(forKey: slot)
                    SlotSearchChangeMonitor.shared.didWrite(group: baseURL, slot: slot)
                    return true
                } catch {
                    NSLog("[ClipSlots] SlotStorage.set FAIL slot=\(slot) error=\(ApplicationDiagnostics.error(error))")
                    return false
                }
            }
            // v2.8.0 (perf H2): manifest.json is a write-only diagnostic file (never
            // read back for correctness — `readManifest()` has no callers). Regenerating
            // it walks all 10 slot directories off disk, which previously ran inside the
            // synchronous save path and blocked the caller (usually the main thread) on
            // every save. Move it to the serial background queue so `set` returns as soon
            // as the slot itself is persisted and the in-memory cache is updated.
            if ok { scheduleManifestUpdate() }
            return ok
        }) ?? false
    }

    public func clear(_ slot: Int) {
        // DS-3 / CR-3 (v2.10.30): refuse writes on an invalidated (deleted-group) instance.
        if isInvalidated { return }
        // v2.9.4 (#4): cross-process lock around the delete write.
        try? StorageLock.shared.withLock {
            queue.sync {
                // A-1 (v2.10.31): re-check invalidation inside the lock (TOCTOU, see set()).
                if invalidated { return }
                cache[slot] = SlotContent()
                // hotfix11: 清空后立刻丢弃搜索扫描缓存，否则已删除的内容还能被搜出来。
                scanCache[slot] = nil
                scanCacheFingerprint.removeValue(forKey: slot)
                // P0-1 (v2.10.38): the slot dir (incl. label.txt) is removed below; drop its
                // label cache entry so getLabel doesn't serve a stale label for a cleared slot.
                labelCache.removeValue(forKey: slot)
                labelCacheFingerprint.removeValue(forKey: slot)
                let slotDir = baseURL.appendingPathComponent(String(slot))
                do {
                    try FileManager.default.removeItem(at: slotDir)
                    SlotSearchChangeMonitor.shared.didWrite(group: baseURL, slot: slot)
                } catch {
                    let nsErr = error as NSError
                    if nsErr.domain == NSCocoaErrorDomain && nsErr.code == 4 { /* file not found */ }
            else { NSLog("[ClipSlots] SlotStorage.clear FAIL slot=\(slot): \(ApplicationDiagnostics.error(error))") }
                }
            }
            scheduleManifestUpdate()
        }
    }

    public func clearAll(backupToTrash: Bool = true) {
        // DS-3 / CR-3 (v2.10.30): refuse on an invalidated instance — clearAll recreates
        // `baseURL`, which for a deleted group would resurrect its directory.
        if isInvalidated { return }
        // v2.9.4 (#4): cross-process lock around the wipe-and-recreate.
        try? StorageLock.shared.withLock {
            queue.sync {
                // A-1 (v2.10.31): re-check invalidation inside the lock (TOCTOU, see set()).
                if invalidated { return }
                // A-3 (v2.10.31): defense-in-depth soft delete. Previously the physical
                // `removeItem(baseURL)` below wiped the group with NO recycle-bin backup, so any
                // caller that reached the low-level `clearAll()` directly (bypassing
                // SpecialSlotStorage.clearAllSlots) lost the data unrecoverably. Snapshot the
                // group dir into `.trash` here so the LOW-LEVEL API self-defends. The one existing
                // caller already snapshots at the group layer and passes backupToTrash:false to
                // avoid a duplicate `.trash` entry.
                if backupToTrash { backupBaseDirToTrash() }
                cache.removeAll()
                // P0-1 (v2.10.38): the whole group dir is wiped/recreated; clear the label cache too.
                labelCache.removeAll()
                labelCacheFingerprint.removeAll()
                do {
                    try FileManager.default.removeItem(at: baseURL)
                    try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
                    SlotSearchChangeMonitor.shared.didWrite(group: baseURL, slot: 0)
                    NSLog("[ClipSlots] SlotStorage.clearAll OK")
                } catch {
                NSLog("[ClipSlots] SlotStorage.clearAll FAIL: \(ApplicationDiagnostics.error(error))")
                }
            }
            scheduleManifestUpdate()
        }
    }

    /// A-3 (v2.10.31): snapshot this group's slot directory into the sibling `.trash` before a
    /// destructive wipe, mirroring SpecialSlotStorage's group/overwrite soft-delete semantics.
    /// Uses `clonefile(2)` (via `cloneOrCopyItem`) so it stays cheap inside the storage lock.
    /// Only backs up a dir that actually has numeric slot data; skips a bare/empty group dir.
    /// Called on `queue` inside the StorageLock; failure only logs (never blocks the wipe).
    private func backupBaseDirToTrash() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: baseURL.path) else { return }
        let hasData = (try? fm.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: nil))?
            .contains(where: { Int($0.lastPathComponent) != nil }) ?? false
        guard hasData else { return }
        let trashDir = baseURL.deletingLastPathComponent().appendingPathComponent(".trash")
        try? fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
        let groupId = baseURL.lastPathComponent
        // Name ends with `_<秒.毫秒>` so SpecialSlotStorage.trashEntryDate() (splits on "_", last
        // segment parsed as Double) can date it for the unified retention/count pruning.
        var ts = Date().timeIntervalSince1970
        func target(_ ts: TimeInterval) -> URL {
            trashDir.appendingPathComponent("group_cleared_\(groupId)_\(String(format: "%.3f", ts))")
        }
        var t = target(ts)
        while fm.fileExists(atPath: t.path) { ts += 0.001; t = target(ts) }
        _ = cloneOrCopyItem(at: baseURL, to: t)
    }

    /// v2.8.0 (perf H2): regenerate the diagnostic manifest asynchronously on the
    /// serial storage queue so it never blocks the save/clear critical path.
    private func scheduleManifestUpdate() {
        guard schedulesManifestUpdates else { return }
        // ST-5 (v2.10.15): rebuild on the dedicated manifestQueue (not the shared
        // storage `queue`) so the full slot-directory walk never blocks the get/set
        // hot path. Both callers invoke this AFTER their queue.sync write completes,
        // so the on-disk state is already current; updateManifest only reads the
        // filesystem, so it is safe off the storage queue.
        manifestQueue.async { [weak self] in
            do {
                // ★ v2.10.91 (perf 第五轮): manifest 重建发生在 set/clear **之后**、且在独立队列上
                // 异步落盘，因此它的写盘时刻通常晚于 GUI 的自写指纹采集（写后 +0.08s）——一旦真的写了盘，
                // 尾随 FSEvents 就会因「指纹对不上环里任何一条」被判成外部写，白付一次全量 reloadAll。
                // 真的写了盘时复用既有的 didWriteLiveSlotDir 钩子（GUI 侧 = suppressWatcher，登记新的
                // 自写指纹并续上抑制窗；CLI 侧该钩子为 nil，无副作用）。
                if try self?.updateManifest() == true {
                    SlotStorage.didWriteLiveSlotDir?()
                }
            } catch {
                NSLog("[ClipSlots] SlotStorage manifest update FAIL: \(ApplicationDiagnostics.error(error))")
            }
        }
    }

    /// Drain a live owner's diagnostic IO only while outside StorageLock.
    /// Transaction staging never schedules this IO.
    public func finishPendingWritesBeforeMovingDirectory() {
        manifestQueue.sync {}
    }

    public func snapshot() -> [Int: SlotContent] {
        queue.sync { cache.snapshot() }
    }

    /// Small, read-only values for the canvas library. Missing keys mean UNKNOWN,
    /// including a busy writer; callers must retain their last known summary.
    public struct LibrarySummary: Equatable {
        public let slot: Int
        public let label: String?
        public let preview: String
        public let attachmentCount: Int
        public let isEmpty: Bool
        public let attachments: [SlotContent.SlotAttachment]
        public var cover: SlotContent.SlotAttachment? = nil
        public var revision: String = ""
    }

    public func librarySummaries(slotCount: Int) -> [Int: LibrarySummary] {
        guard slotCount > 0 else { return [:] }
        var result: [Int: LibrarySummary] = [:]
        for slot in 1...slotCount {
            let directory = baseURL.appendingPathComponent(String(slot))
            let fingerprint = dirFingerprint(directory.path)
            if let summary = queue.sync(execute: {
                libraryFingerprints[slot] == fingerprint ? libraryCache[slot] : nil
            }) {
                result[slot] = summary
                continue
            }
            let cached: SlotContent? = queue.sync {
                if let value = cache[slot], cacheFingerprint[slot] == fingerprint { return value }
                if let value = scanCache[slot], scanCacheFingerprint[slot] == fingerprint { return value }
                return nil
            }
            let content: SlotContent?
            if let cached { content = cached }
            else {
                content = try? StorageLock.shared.withLock(timeout: Self.readLockTimeout) {
                    queue.sync {
                        readSlotContent(from: directory, textOnly: true)
                    }
                }
            }
            guard let content else { continue }
            let text = content.plainText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var summary = LibrarySummary(slot: slot, label: content.label ?? getLabel(slot),
                preview: String(text.prefix(512)), attachmentCount: content.attachments.count,
                isEmpty: content.isEmpty, attachments: content.attachments)
            summary.revision = "\(content.contentId):\(content.updatedAt):\(String(describing: fingerprint))"
            let coverID = UUID(uuidString: content.contentId) ?? UUID()
            if let manual = content.manualThumbnailId {
                summary.cover = .init(id: coverID, name: "封面", type: .image,
                    path: directory.appendingPathComponent("attachments/\(manual).bin").path, createdAt: content.timestamp)
            } else if let file = content.primaryFileURL {
                summary.cover = .init(id: coverID, name: file.lastPathComponent,
                    type: .file, path: file.path, createdAt: content.timestamp)
            } else if content.items.flatMap({ $0 }).contains(where: { SlotContent.isImagePasteboardType($0.type) }) {
                let itemDirs = (try? FileManager.default.contentsOfDirectory(at: directory,
                    includingPropertiesForKeys: nil)) ?? []
                for itemDir in itemDirs.sorted(by: { $0.path < $1.path }) where itemDir.lastPathComponent.hasPrefix("item_") {
                    let files = (try? FileManager.default.contentsOfDirectory(at: itemDir, includingPropertiesForKeys: nil)) ?? []
                    if let image = files.sorted(by: { $0.path < $1.path }).first(where: {
                        $0.pathExtension == "bin" && SlotContent.isImagePasteboardType(decodeSafeFileName($0.deletingPathExtension().lastPathComponent))
                    }) {
                        summary.cover = .init(id: coverID, name: "图片", type: .image, path: image.path, createdAt: content.timestamp)
                        break
                    }
                }
            }
            // An input attachment is a fallback only when the slot has no
            // displayable body. Keep explicit cover choices above.
            if summary.cover == nil && text.isEmpty {
                summary.cover = content.attachments.first
            }
            result[slot] = summary
            queue.sync {
                libraryCache[slot] = summary
                libraryFingerprints[slot] = fingerprint
            }
        }
        return result
    }

    // MARK: - Global search scan (v2.11.7 hotfix11)

    /// Unlike best-effort search, a generation preview must report an incomplete scan.
    /// Lock one slot at a time so a large library doesn't monopolize GUI/CLI storage.
    public func batchGenerationSnapshot(slotCount: Int) throws -> [Int: SlotContent] {
        guard slotCount > 0 else { return [:] }
        var result: [Int: SlotContent] = [:]
        for slot in 1...slotCount {
            let content = try StorageLock.shared.withLock(timeout: Self.readLockTimeout) {
                guard !StorageLock.shared.isDegraded else { throw AgentCanvasError.busy }
                return queue.sync {
                    let directory = baseURL.appendingPathComponent(String(slot))
                    let fingerprint = dirFingerprint(directory.path)
                    if let cached = cache[slot], cacheFingerprint[slot] == fingerprint { return cached }
                    if let cached = scanCache[slot], scanCacheFingerprint[slot] == fingerprint { return cached }
                    let content = readSlotContent(from: directory, textOnly: true)
                    scanCache[slot] = content; scanCacheFingerprint[slot] = fingerprint
                    return content
                }
            }
            if !content.isEmpty { result[slot] = content }
        }
        return result
    }

    /// 全局搜索用的**整组**槽位快照，缺失的槽位从磁盘补读。
    ///
    /// 为什么需要它：`snapshot()` 返回的是进程内 `cache`，而 `cache` 只有被 `get(_:)` 读过的槽位
    /// 才有内容——也就是**本次会话里用户真正打开过的组**。全局搜索此前直接用 `snapshot()` 展开
    /// 全库，于是从没访问过的组一律是空字典，搜索静默跳过。本机实测：冷启动后在「全局」范围搜
    /// 默认组里的 `10%`、另一页 prompt 组里的 `骑马`，命中数都是 0，而 CLI（走磁盘）能搜到——
    /// 用户反馈的「基本不能搜到想要的内容」有一半来自这里，另一半是 haystack 只有 preview 前 30 字。
    ///
    /// 内存：本机数据目录 11 GB，绝不能把整库负载读进常驻缓存。因此这里走 `textOnly` 读取——
    /// 只取文本字节，图片 / 视频等只保留 type（过滤器判据够用），**且不写入 `cache`**，扫描结果
    /// 随搜索结束即释放。命中的槽位由调用方用 `get(_:)` 完整补齐后再渲染。
    ///
    /// - Parameter slotCount: 每组槽位数（`config.slots`）。
    public func searchScanSnapshot(slotCount: Int, isCancelled: () -> Bool = { false }) -> [Int: SlotContent] {
        searchScanResult(slotCount: slotCount, isCancelled: isCancelled).slots
    }

    public func searchScanResult(slotCount: Int, isCancelled: () -> Bool = { false },
                                 eventHints: Set<Int> = [], includeEmpty: Bool = false) -> SlotSearchReadResult {
        guard !isCancelled() else { return .incomplete }
        guard slotCount > 0 else { return .init(slots: [:], isComplete: true) }
        #if DEBUG
        let loadStart = SlotSearchDiagnostics.now
        #endif
        let hints = SlotSearchChangeMonitor.shared.hints(group: baseURL).union(eventHints)
        let revision = SlotSearchChangeMonitor.shared.revision(group: baseURL)
        guard !isCancelled() else { return .incomplete }
        let cached = SlotSearchSnapshotCache.shared.load(group: baseURL, isCancelled: isCancelled)
        #if DEBUG
        SlotSearchDiagnostics.record("cacheLoadMS", since: loadStart)
        #endif
        let changes = cached?.slotCount == slotCount && cached?.includesEmptySlots == true
            ? cached?.changedSlots(base: baseURL, slotCount: slotCount, prioritySlots: hints,
                                    isCancelled: isCancelled) : nil
        if let cached, let changes, changes.isEmpty {
            return .init(slots: includeEmpty ? cached.slots : cached.slots.filter { !$0.value.isEmpty },
                         isComplete: true)
        }
        guard !isCancelled() else { return .incomplete }
        // Read at most one group per lock acquisition. Cached reads avoid the
        // storage lock entirely; cancellation between slots yields to navigation.
        let rebuilt: SlotSearchSnapshot? = try? StorageLock.shared.withCancellableLock(
            timeout: Self.readLockTimeout, isCancelled: isCancelled) {
            guard !isCancelled(), !StorageLock.shared.isDegraded else { return nil }
            return queue.sync {
                #if DEBUG
                let inputStart = SlotSearchDiagnostics.now
                #endif
                let selected = changes?.sorted() ?? Array(1...slotCount)
                guard let inputParts = SlotSearchParallel.map(count: selected.count, isCancelled: isCancelled,
                    body: { index, cancelled in
                        SlotSearchSnapshot.inputs(base: self.baseURL, slotCount: slotCount,
                            slots: [selected[index]], isCancelled: cancelled)
                    }), inputParts.allSatisfy({ $0 != nil }) else { return nil }
                var before = inputParts.compactMap { $0 }.flatMap { $0 }.sorted { $0.path < $1.path }
                if let changes, let cached {
                    let prefix = baseURL.path + "/"
                    before += cached.stamps.filter { stamp in
                        guard stamp.path.hasPrefix(prefix),
                              let first = stamp.path.dropFirst(prefix.count).split(separator: "/").first,
                              let slot = Int(first) else { return false }
                        return !changes.contains(slot)
                    }
                }
                var entries: [String: [String]] = [:]
                for stamp in before {
                    guard stamp.identity.count > 1,
                          let separator = stamp.path.lastIndex(of: "/") else { continue }
                    entries[String(stamp.path[..<separator]), default: []]
                        .append(String(stamp.path[stamp.path.index(after: separator)...]))
                }
                #if DEBUG
                SlotSearchDiagnostics.record("inputEnumerationMS", since: inputStart)
                let readStart = SlotSearchDiagnostics.now
                #endif
                var slots = changes != nil ? cached?.slots ?? [:] : [:]
                // The owning thread retains StorageLock throughout this work.
                // These read-only workers never acquire that lock or mutate the
                // queue-owned caches/attachment poison state.
                let capturedEntries = entries
                guard let contents = SlotSearchParallel.map(count: selected.count, isCancelled: isCancelled,
                    body: { index, cancelled -> SlotContent? in
                    let slot = selected[index]
                    var readFailed = false
                    let directory = baseURL.appendingPathComponent(String(slot), isDirectory: true)
                    var content = readSlotContent(from: directory, textOnly: true, searchEntries: capturedEntries,
                        isSearchCancelled: cancelled, searchReadFailure: { readFailed = true })
                    let labelData = SlotSearchFileIO.read(directory.path + "/label.txt",
                        isCancelled: cancelled, onFailure: { readFailed = true })
                    let label = labelData.flatMap { String(data: $0, encoding: .utf8) }
                    if labelData != nil && label == nil { readFailed = true }
                    content.label = label?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    // Old attachment metadata may still contain large inline
                    // payloads. Search retains names/types, never those bytes.
                    for index in content.attachments.indices { content.attachments[index].data = nil }
                    // Keep proven empty and label-only rows in the disposable
                    // snapshot. Public nonempty searches retain their old scope.
                    return readFailed || cancelled() ? nil : content
                }), !isCancelled() else { return nil }
                for (slot, content) in zip(selected, contents) {
                    guard let content else { return nil }
                    slots[slot] = content
                }
                #if DEBUG
                SlotSearchDiagnostics.record("contentReadMS", since: readStart)
                let validationStart = SlotSearchDiagnostics.now
                #endif
                let snapshot = SlotSearchSnapshot(slotCount: slotCount, stamps: before, slots: slots,
                                                  generation: cached?.generation, includesEmptySlots: true)
                guard snapshot.isCurrent(slotCount: slotCount, isCancelled: isCancelled),
                      SlotSearchChangeMonitor.shared.revision(group: baseURL) == revision else { return nil }
                #if DEBUG
                SlotSearchDiagnostics.record("postReadValidationMS", since: validationStart)
                #endif
                return snapshot
            }
        }
        guard let rebuilt, !isCancelled() else { return .incomplete }
        #if DEBUG
        let saveStart = SlotSearchDiagnostics.now
        #endif
        SlotSearchSnapshotCache.shared.save(rebuilt, group: baseURL, changedSlots: changes, isCancelled: isCancelled)
        #if DEBUG
        SlotSearchDiagnostics.record("cacheSaveMS", since: saveStart)
        #endif
        return isCancelled() ? .incomplete
            : .init(slots: includeEmpty ? rebuilt.slots : rebuilt.slots.filter { !$0.value.isEmpty },
                    isComplete: true)
    }

    /// 搜索扫描时哪些 pasteboard type 的字节值得读。
    ///
    /// 命中的都是可能承载可搜索文字的类型：纯文本 / RTF / HTML，以及 file-url、url——后两者的
    /// 负载本身就是一小段 URL 字符串，而且 `primaryFileURL` / `detectedWebURL` 这两个过滤器判据
    /// 与「按文件名搜」都依赖它。其余（public.png、public.tiff、视频、自定义二进制…）只留 type。
    public static func isSearchableTextType(_ type: String) -> Bool {
        if type == "NSStringPboardType" { return true }
        if type.hasSuffix(".file-url") || type.hasSuffix(".url") { return true }
        let lower = type.lowercased()
        return lower.contains("text") || lower.contains("rtf") || lower.contains("html")
            || lower.contains("utf8") || lower.contains("utf16")
    }

    /// v2.9.15 (fix): drop the in-memory SlotContent cache so the next `get(_:)`
    /// re-reads from disk. `get(_:)` serves cached SlotContent and never notices a
    /// change made by ANOTHER process (the `clipslots` CLI). The GUI's FSEvents watcher
    /// calls this before reloading so external writes are reflected. (The body was always
    /// correctly persisted to disk — this was a read-cache staleness bug, not a write bug.)
    /// P0-1 (v2.10.38): also drops the label cache (getLabel now caches label.txt too), so an
    /// external CLI label change is guaranteed to surface on the next read after invalidation.
    public func invalidateCache() {
        // P1-6 (v2.10.9): also clear the fingerprint map so the next get() cannot
        // match a stale fingerprint and serve dropped content.
        queue.sync {
            cache.removeAll()
            cacheFingerprint.removeAll()
            labelCache.removeAll()
            labelCacheFingerprint.removeAll()
            // hotfix11: 搜索扫描缓存同样要清，否则外部（CLI）写入后全局搜索会继续搜到旧文本。
            // 它本身有指纹护栏，这里一起清只是让「显式失效」语义完整。
            scanCache.removeAll()
            scanCacheFingerprint.removeAll()
            libraryCache.removeAll()
            libraryFingerprints.removeAll()
        }
    }

    /// DS-3 / CR-3 (v2.10.30): permanently disable this storage instance. Called by
    /// `SpecialSlotStorage` when the owning slot group is deleted. After this, every write
    /// path (`set` / `clear` / `clearAll` / `setLabel`) refuses, so a lingering reference to
    /// a deleted group's storage can never physically recreate its directory ("phantom group").
    public func invalidate() {
        queue.sync { invalidated = true }
    }

    /// Whether this instance has been invalidated (group deleted). Read on `queue`.
    private var isInvalidated: Bool { queue.sync { invalidated } }

    // MARK: - Label

    public func getLabel(_ slot: Int) -> String? {
        let labelFile = baseURL.appendingPathComponent(String(slot)).appendingPathComponent("label.txt")
        // P0-1 (v2.10.38): fast path — if the label.txt fingerprint is unchanged since we last
        // read it, serve the cached label WITHOUT taking the cross-process lock or touching disk.
        // This is what makes global search on a large multi-group library stop freezing the main
        // thread. `dirFingerprint` returns nil when label.txt is absent; that (== nil) is a valid
        // cached state too. Outer optional from the closure = "was it a cache hit?".
        let diskFP = dirFingerprint(labelFile.path)
        if let cached: String? = queue.sync(execute: { () -> String?? in
            // P2 (v2.10.49): 去强解包。原先用 `labelCacheFingerprint[slot]!` / `labelCache[slot]!`，
            // 依赖「labelCache 有 key ⇒ labelCacheFingerprint 必有 key」这一隐式不变量；若因并发/
            // 部分状态导致二者不同步（或未来改动破坏该不变量），强解包会直接崩溃。改为逐个 if/guard let：
            // 任一缺失即安全回退到下面的慢路径重读，永不崩溃。
            guard let cachedFP = labelCacheFingerprint[slot], cachedFP == diskFP,
                  let cachedLabel = labelCache[slot] else { return nil }  // 未缓存/指纹缺失或过期 — 重读
            return cachedLabel                                            // .some(String?)
        }) {
            return cached
        }

        // Slow path (miss or changed): read label.txt under the cross-process lock with the SHORT
        // read timeout (P0-3) so a main-thread search never stalls for the full 5s write timeout.
        if let result = try? StorageLock.shared.withLock(timeout: SlotStorage.readLockTimeout, {
            queue.sync { () -> String? in
                // Re-check inside the lock: another thread may have refreshed the cache meanwhile.
                let fp = dirFingerprint(labelFile.path)
                // P2 (v2.10.49): 同样去强解包，缓存缺失即落到下面的实际读盘逻辑。
                if let cachedFP = labelCacheFingerprint[slot], cachedFP == fp,
                   let cachedLabel = labelCache[slot] {
                    return cachedLabel
                }
                let text = (try? String(contentsOf: labelFile, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let value = text?.isEmpty == false ? text : nil
                labelCache[slot] = value
                labelCacheFingerprint[slot] = fp
                return value
            }
        }) {
            return result
        }

        // Lock busy / timed out: serve the last-known cached label rather than stall or lie.
        return queue.sync { labelCache.index(forKey: slot) != nil ? labelCache[slot]! : nil }
    }

    /// P0 (v2.10.40): no-lock label read for callers that ALREADY run on `queue`
    /// (and, in the write path, already hold `StorageLock`). `getLabel` takes
    /// `queue.sync`, so calling it from inside `set()`'s `queue.sync` block (via
    /// `writeSlotContent`) triggered "dispatch_sync called on queue already owned
    /// by current thread" (EXC_BREAKPOINT) — the v2.10.39 pack-import crash. This
    /// variant mirrors `getLabel`'s cache/disk logic WITHOUT re-dispatching onto
    /// `queue` or re-taking the cross-process lock. MUST only be called while
    /// executing on `queue`.
    private func getLabelOnQueue(_ slot: Int) -> String? {
        let labelFile = baseURL.appendingPathComponent(String(slot)).appendingPathComponent("label.txt")
        let fp = dirFingerprint(labelFile.path)
        // Serve the cache when its fingerprint still matches disk.
        // P2 (v2.10.53): 去强解包，与公共 getLabel 的 v2.10.49 加固对齐。原先用 `labelCacheFingerprint[slot]!`
        // / `labelCache[slot]!` 依赖「labelCache 有 key ⇒ labelCacheFingerprint 必有 key」这一隐式不变量；串行
        // queue 下一般成立，但若并发/部分状态破坏该不变量，强解包会 EXC_BREAKPOINT 崩溃。改逐个 if let：任一
        // 缺失即安全回退下面慢路径重读，永不崩溃。（labelCache 值为 String?，`if let` 只解外层 Optional，故已
        // 缓存的「无标签」nil 态仍能命中并原样返回。）
        if let cachedFP = labelCacheFingerprint[slot], cachedFP == fp,
           let cachedLabel = labelCache[slot] {
            return cachedLabel
        }
        // Miss / stale: read label.txt directly (we're already on `queue`, and the
        // caller holds the cross-process lock, so no extra locking is needed).
        let text = (try? String(contentsOf: labelFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let value = text?.isEmpty == false ? text : nil
        labelCache[slot] = value
        labelCacheFingerprint[slot] = fp
        return value
    }

    @discardableResult public func setLabel(_ slot: Int, label: String?) -> Bool {
        // DS-3 / CR-3 (v2.10.30): refuse writes on an invalidated (deleted-group) instance.
        if isInvalidated { return false }
        // v2.9.4 (#4): cross-process lock around the label write.
        do {
            try StorageLock.shared.withLock {
                guard !StorageLock.shared.isDegraded else { throw AgentCanvasError.busy }
                try queue.sync {
                let slotDir = baseURL.appendingPathComponent(String(slot))
                do {
                    try FileManager.default.createDirectory(at: slotDir, withIntermediateDirectories: true)
                } catch {
            NSLog("[ClipSlots] setLabel: create dir FAIL slot=\(slot): \(ApplicationDiagnostics.error(error))")
                    throw error
                }
                let labelFile = slotDir.appendingPathComponent("label.txt")
                if let label = label, !label.isEmpty {
                    // ★ v2.10.91 (perf 第五轮): 写前比对 —— label.txt 内容已是同一字符串就不写。
                    // `label.txt` 位于被 FSEvents 监听的目录内且是非隐藏文件，一次无意义的重写就换来
                    // 一次全量 reloadAll。批量改名 / 重复提交同名标签 / 导入回填标签等路径都会出现
                    // 「写入与磁盘现状相同」的情形。语义不变：跳过的前提就是磁盘内容已完全相同。
                    if let existing = try? String(contentsOf: labelFile, encoding: .utf8), existing == label {
                        // 缓存照旧失效（与写入分支一致），保证下一次 getLabel 的读路径行为不变。
                        labelCache.removeValue(forKey: slot)
                        labelCacheFingerprint.removeValue(forKey: slot)
                        return
                    }
                    do {
                        try label.write(to: labelFile, atomically: true, encoding: .utf8)
                    } catch {
                        throw error
                    }
                } else {
                    do { try FileManager.default.removeItem(at: labelFile) } catch {
                        let nsErr = error as NSError
                        if !(nsErr.domain == NSCocoaErrorDomain && nsErr.code == 4) {
                            throw error
                        }
                    }
                }
                // P0-1 (v2.10.38): invalidate the label cache entry so the next getLabel re-reads
                // the just-written value exactly once and repopulates the cache coherently.
                labelCache.removeValue(forKey: slot)
                labelCacheFingerprint.removeValue(forKey: slot)
                SlotSearchChangeMonitor.shared.didWrite(group: baseURL, slot: slot)
                }
            }
            return true
        } catch {
            NSLog("[ClipSlots] setLabel failed slot=\(slot): \(ApplicationDiagnostics.error(error))")
            return false
        }
    }

    // MARK: - Content Metadata (persisted alongside item data)

    private struct SlotContentMeta: Codable {
        let contentId: String
        let updatedAt: TimeInterval
        // v2.11.0「槽位缩略图手动上传」：手动缩略图字节文件的标识（文件落在
        // `{slotDir}/attachments/{id}.bin`）。老 content.json 无此键 → 可选类型的合成解码器
        // 走 decodeIfPresent 自动回落 nil，完全向后兼容；编码时 nil 会被省略，因此没设置
        // 手动缩略图的槽位其 content.json 与升级前逐字节一致。
        var manualThumbnailId: String? = nil
        // Body CAS/undo must survive cache invalidation and restart, including HTML
        // and pasteboard format priority. Older metadata decodes these as nil.
        var htmlSource: String? = nil
        var itemTypeOrder: [[String]]? = nil
        var managedBodyFiles: [String: SlotContent.SlotAttachment]? = nil
    }

    /// v2.11.0：手动缩略图在槽位目录内的字节文件路径（不校验存在性）。
    /// 与附件共用 `attachments/` 目录：它同样是「随槽位目录原子 swap 一起生效」的外置字节，
    /// 复用同一目录可让 `.trash` 快照、组删除、pack 导出等既有清理/搬运逻辑天然覆盖到它。
    private static func manualThumbnailFile(in slotDir: URL, id: String) -> URL {
        slotDir.appendingPathComponent("attachments", isDirectory: true)
            .appendingPathComponent("\(id).bin")
    }

    /// v2.11.0：读取某槽位手动缩略图的磁盘 URL；未设置或文件缺失时返回 nil。
    /// 只做一次轻量 `fileExists`，不读字节——调用方（ThumbnailProvider / 轮盘）自行按需解码。
    public func manualThumbnailURL(slot: Int) -> URL? {
        let content = get(slot)
        guard let id = content.manualThumbnailId, !id.isEmpty else { return nil }
        let url = Self.manualThumbnailFile(in: baseURL.appendingPathComponent(String(slot)), id: id)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - Internal Read/Write

    /// - Parameter textOnly: v2.11.7 hotfix11。`true` 时只读**文本类** item 负载字节，非文本
    ///   （图片 / 视频 / 大二进制）只保留 `type` 而把 `data` 留空，并跳过任何懒迁移写盘。
    ///   专供全局搜索的整库扫描使用：搜索只需要文本 + 类型（类型决定过滤器语义，且 file-url /
    ///   url 本身就是文本），不需要把几百 MB 图片字节读进内存。命中的槽位由调用方再用 `get(_:)`
    ///   走完整读取路径补齐，用于渲染。
    private func readSlotContent(from slotDir: URL, textOnly: Bool = false,
                                 searchEntries: [String: [String]]? = nil,
                                 isSearchCancelled: () -> Bool = { false },
                                 searchReadFailure: () -> Void = {}) -> SlotContent {
        var content = SlotContent()
        func readData(_ url: URL) -> Data? {
            textOnly ? SlotSearchFileIO.read(url.path, isCancelled: isSearchCancelled,
                                             onFailure: searchReadFailure) : try? Data(contentsOf: url)
        }
        func names(_ url: URL) -> [String]? {
            if let searchEntries { return searchEntries[url.path] ?? [] }
            return textOnly ? SlotSearchFileIO.names(url.path)
                : try? FileManager.default.contentsOfDirectory(atPath: url.path)
        }

        var directoryInfo = stat()
        guard stat(slotDir.path, &directoryInfo) == 0,
              directoryInfo.st_mode & S_IFMT == S_IFDIR else {
            return content
        }

        content.timestamp = Date(timeIntervalSince1970: Double(directoryInfo.st_mtimespec.tv_sec)
            + Double(directoryInfo.st_mtimespec.tv_nsec) / 1_000_000_000)

        // Enumerate all item_N directories, sorted
        guard let slotNames = names(slotDir) else { return content }
        let itemDirs = slotNames.filter { $0.hasPrefix("item_") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { slotDir.appendingPathComponent($0, isDirectory: true) }

        var groups: [[PasteboardItem]] = []

        for itemDir in itemDirs {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: itemDir.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }

            guard let fileNames = names(itemDir) else { continue }
            let files = fileNames.map { itemDir.appendingPathComponent($0, isDirectory: false) }

            var items: [PasteboardItem] = []
            for file in files where file.pathExtension == "bin" {
                let encodedType = file.deletingPathExtension().lastPathComponent
                let typeName = decodeSafeFileName(encodedType)
                // hotfix11: 搜索扫描只需要文本。非文本负载保留 type、data 留空——`hasImage` /
                // `isImageFile` 等过滤器判据都只看 type，因此过滤语义不受影响；preview 里的
                // 「[图片 N KB]」体积数字会变成 0KB，但扫描结果只用于匹配，命中后会重新完整读取。
                if textOnly, !Self.isSearchableTextType(typeName) {
                    items.append(PasteboardItem(type: typeName, data: Data()))
                    continue
                }
                if let data = readData(file) {
                    items.append(PasteboardItem(type: typeName, data: data))
                } else {
                    if textOnly { searchReadFailure() }
                NSLog("[ClipSlots] readSlotContent read file FAIL")
                }
            }

            if !items.isEmpty {
                groups.append(items)
            }
        }

        content.items = groups

        // Restore content identity from metadata file (v2.3.6+).
        // Slots saved before v2.3.6 won't have this file — we generate new IDs
        // so the first thumbnail load after upgrade is a one-time cache miss.
        let metaURL = slotDir.appendingPathComponent("content.json")
        let metaData = readData(metaURL)
        let meta = metaData.flatMap { try? JSONDecoder().decode(SlotContentMeta.self, from: $0) }
        let invalidSearchMetadata = textOnly && metaData != nil && meta == nil
        if let meta {
            content.contentId = meta.contentId
            content.updatedAt = meta.updatedAt
            content.htmlSource = meta.htmlSource
            if let managed = meta.managedBodyFiles {
                // Directory moves / restores must not retain the old absolute URLs.
                var normalized: [String: SlotContent.SlotAttachment] = [:]
                var replacements: [String: String] = [:]
                for (oldURL, var file) in managed {
                    let name = Self.bodyFileName(file)
                    let url = slotDir.appendingPathComponent("body-files").appendingPathComponent(name)
                    file.storagePath = url.path
                    file.path = url.path
                    normalized[url.absoluteString] = file
                    replacements[oldURL] = url.absoluteString
                }
                content.items = Self.replacingFileURLs(content.items, replacements: replacements)
                content.managedBodyFiles = normalized.isEmpty ? nil : normalized
            }
            if let order = meta.itemTypeOrder, order.count == content.items.count {
                for index in content.items.indices {
                    let positions = Dictionary(order[index].enumerated().map { ($0.element, $0.offset) },
                                               uniquingKeysWith: { first, _ in first })
                    content.items[index].sort {
                        (positions[$0.type] ?? Int.max, $0.type) < (positions[$1.type] ?? Int.max, $1.type)
                    }
                }
            }
            // v2.11.0: 恢复手动缩略图身份，并**校验字节文件确实存在**。
            // 为什么要校验：manualThumbnailId 在 content.json 里，字节在 attachments/{id}.bin 里，
            // 二者虽随同一次原子 swap 生效（不会半写），但用户手动清理数据目录、外部同步工具漏传、
            // 或从老版本回滚后再升级等场景仍可能留下「有 id 无字节」的悬空引用。悬空 id 会让
            // thumbnailKey 编进一个永远解不出图的分支，缩略图退化为空白且无法自愈。这里读到即
            // 归一化为 nil，等价于「没有手动缩略图」，自动 fallback 到原有的自动生成逻辑。
            if let id = meta.manualThumbnailId, !id.isEmpty,
               FileManager.default.fileExists(atPath: Self.manualThumbnailFile(in: slotDir, id: id).path) {
                content.manualThumbnailId = id
            } else {
                if let id = meta.manualThumbnailId, !id.isEmpty {
                    NSLog("[ClipSlots] readSlotContent slot=\(slotDir.lastPathComponent): manual thumbnail "
                        + "\(id).bin missing on disk; falling back to auto thumbnail")
                }
                content.manualThumbnailId = nil
            }
        } else {
            // Legacy slot: generate stable-ish IDs so restarts don't thrash.
            content.contentId = UUID().uuidString
            content.updatedAt = content.timestamp.timeIntervalSince1970
        }

        // v2.8.3 (fix): restore slot attachments persisted alongside item data.
        // Prior to v2.8.3 attachments lived only in SlotStorage's in-memory cache
        // and were never serialized, so they vanished on the next app launch
        // (cold cache → disk read reconstructed SlotContent without attachments).
        // Missing/legacy file → keep the default empty array (fully backward compatible).
        let attachmentsURL = slotDir.appendingPathComponent("attachments.json")
        // ST-2 (v2.10.15): track whether THIS slot's attachments.json failed to decode
        // so writeSlotContent can refuse to physically overwrite a corrupt file with an
        // empty payload. Slot number is derived from the dir name (get() passes the
        // integer-named slot dir); nil means an unexpected path — treat as no tracking.
        let slotNum = Int(slotDir.lastPathComponent)
        if FileManager.default.fileExists(atPath: attachmentsURL.path) {
            if let attData = readData(attachmentsURL),
               let atts = try? JSONDecoder().decode([SlotContent.SlotAttachment].self, from: attData) {
                // Step 2 (v2.10.42) 老数据懒迁移：若解码出的附件仍内联着 base64 `data`
                // （老格式，storagePath 缺失/文件不存在），首次读到时把字节外置成独立文件并
                // 回写 JSON，收敛到「JSON 只存元数据 + storagePath」的新格式。见方法内注释——
                // 全程原子化、先落盘 .bin 再改写 JSON，中途崩溃不丢原始 data；无迁移需求时零写盘。
                // P1-B (v2.10.44): 迁移后再按当前 slotDir 约定重建外置字节路径，消除「存量绝对
                // 路径随数据目录迁移/换机/CLIPSLOTS_DATA_DIR 变更而全量断链」。
                // hotfix11: 搜索扫描（textOnly）绝不触发懒迁移写盘——一次全局搜索会扫过整库
                // 每个组，让只读的搜索路径顺手改写几十个槽位的 attachments.json 既意外也危险。
                // 迁移仍由正常的 get(_:) 读取路径承担；搜索只需要附件**名字**，不受影响。
                let normalizedAtts = textOnly ? atts : migrateInlineAttachmentsIfNeeded(atts, slotDir: slotDir)
                content.attachments = normalizeStoragePaths(normalizedAtts, slotDir: slotDir)
                // Clean decode clears any prior corruption poison for this slot.
                if !textOnly, let s = slotNum { attachmentDecodeFailedSlots.remove(s) }
            } else {
                // Search is strictly read-only, including corrupt legacy
                // metadata. Normal get() retains the existing poison/backup
                // protection before any following edit.
                if textOnly {
                    if content.isEmpty { searchReadFailure() }
                    return content
                }
                // P2 (v2.10.13): 文件「存在但解码失败」= 真实损坏（区别于「文件缺失」的正常
                // 首次/legacy 情形）。此前一律走 try? 静默回退为空，随后一次 writeSlotContent
                // 会因 attachments 为空而不再写 attachments.json，把「空」固化 → 附件永久丢失。
                // 这里在返回空之前，先把损坏文件备份到 baseURL 下的兄弟文件（放在 slotDir 之外，
                // 使其能在下一次「原子替换整个槽目录」后依然存活），与 index.json 的
                // poison+backup 保护对齐，保证用户仍可从备份恢复。
                // ST-2 (v2.10.15): also POISON this slot so a following empty-attachment
                // write refuses to drop the corrupt file (see writeSlotContent).
                if let s = slotNum { attachmentDecodeFailedSlots.insert(s) }
                let slotName = slotDir.lastPathComponent
                // P2-6 (v2.10.16): 损坏备份改为「固定文件名覆盖式」。此前用带时间戳的
                // `.corrupt-<ts>`，每次读到同一损坏文件都会新建一份备份且无任何清理，
                // 反复读会持续堆盘，与 index.json「单份备份」的设计不一致。改为统一用
                // 不带时间戳的 `slot_<slotName>_attachments.json.corrupt`，每次损坏就以
                // .atomic 覆盖写这一份，保证同一损坏文件最多只占用一份备份。
                let backupURL = baseURL.appendingPathComponent(
                    "slot_\(slotName)_attachments.json.corrupt")
                do {
                    try Data(contentsOf: attachmentsURL).write(to: backupURL, options: .atomic)
                    NSLog("[ClipSlots] ERROR: slot \(slotName) attachments.json failed to decode; corrupt bytes backed up.")
                } catch {
                    NSLog("[ClipSlots] ERROR: slot \(slotName) attachments.json failed to decode AND "
                        + "the corrupt backup failed: \(ApplicationDiagnostics.error(error)). Falling back to empty attachments.")
                }
            }
        } else {
            // ST-2 (v2.10.15): no file on disk = genuinely empty (or legacy). Clear any
            // stale poison so it never blocks a legitimate empty-attachment write.
            if !textOnly, let s = slotNum { attachmentDecodeFailedSlots.remove(s) }
        }

        if invalidSearchMetadata && content.isEmpty { searchReadFailure() }
        return content
    }

    /// v2.11.0: `writeSlotContent` 的返回体。此前它只返回「已持久化的附件数组」，现在还要把
    /// **实际落盘生效的** `manualThumbnailId` 带回给 `set`——因为存储层可能把调用方给的 id 归一化掉
    /// （字节缺失时降级为 nil）。若 `set` 仍按调用方原值填缓存，就会出现「内存说有图、磁盘没字节」
    /// 的不一致，下一次冷读又自愈成 nil，表现为缩略图诡异地时有时无。
    struct PersistedSlotShape {
        var items: [[PasteboardItem]]
        var managedBodyFiles: [String: SlotContent.SlotAttachment]?
        var attachments: [SlotContent.SlotAttachment]
        var manualThumbnailId: String?
    }

    /// Persists `content` to the slot's directory via an atomic staging-dir swap and returns
    /// the attachment array as PERSISTED to `attachments.json` — i.e. with inline bytes
    /// externalized (`data=nil`, `storagePath` → the post-swap `.bin` path). The caller (set)
    /// caches this shape so the freshly-written slot doesn't keep inline bytes resident (P2-C).
    /// A slot with no attachments returns the (empty) `content.attachments` unchanged.
    @discardableResult
    private func writeSlotContent(_ content: SlotContent, to slot: Int, replacingLabel: Bool = false,
                                  preparedBody: PreparedSlotBody? = nil,
                                  attachmentSources: [UUID: URL] = [:]) throws -> PersistedSlotShape {
        var content = content
        let slotDir = baseURL.appendingPathComponent(String(slot))
        // P2-C (v2.10.44): the attachment shape actually written to disk. Defaults to the
        // caller's attachments (covers the no-attachment / non-externalized paths); the
        // externalize branch below replaces it with the `data=nil` + storagePath form.
        var persistedAttachments = content.attachments

        // v2.11.0: 本次实际落盘生效的手动缩略图 id。默认 nil（未设置 / 被归一化掉），
        // 由 stageManualThumbnail 在字节确实进入 staging 后回填。
        var effectiveManualThumbnailId: String? = nil

        // P1-5 (v2.10.9): sweep any staging dirs for THIS slot orphaned by a prior
        // crash before creating a fresh one, so `.tmp_slot_<slot>_*` cannot pile up.
        cleanupStagingDirs(slot: slot)

        // Preserve label before rebuilding.
        // P0 (v2.10.40): writeSlotContent always runs inside set()'s `queue.sync`
        // block, so it MUST use the no-lock, on-queue variant. Calling the public
        // `getLabel` here re-entered `queue.sync` on the queue-owning thread and
        // crashed with "dispatch_sync called on queue already owned by current
        // thread" during pack import (v2.10.39).
        let existingLabel = replacingLabel ? content.label : getLabelOnQueue(slot)

        // P1-3 (v2.10.8): atomic write. The old implementation removed `slotDir`
        // first and then rebuilt it file-by-file. If the process crashed / was
        // killed after the delete but before the rebuild finished (auto-update
        // ditto over a running bundle, power loss, etc.), the slot was left as a
        // half-written directory — or an empty one — losing data permanently.
        // Now everything is written into a same-volume staging directory and then
        // swapped into place with `replaceItemAt` (atomic rename on the same
        // volume). Any mid-way failure leaves the existing slot fully intact.
        let stagingDir = baseURL.appendingPathComponent(".tmp_slot_\(slot)_\(UUID().uuidString)")
        try? FileManager.default.removeItem(at: stagingDir)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        do {
            if let managed = content.managedBodyFiles {
                let referenced = Set(content.items.flatMap { $0 }.filter { $0.type == "public.file-url" }
                    .compactMap { String(data: $0.data, encoding: .utf8) })
                var saved: [String: SlotContent.SlotAttachment] = [:]
                var replacements: [String: String] = [:]
                for (oldURL, var file) in managed where referenced.contains(oldURL) {
                    let name = Self.bodyFileName(file)
                    let directory = stagingDir.appendingPathComponent("body-files")
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let staged = directory.appendingPathComponent(name)
                    try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(),
                                                            withIntermediateDirectories: true)
                    if let preparedBody {
                        try preparedBody.stage(file.id, to: staged)
                    } else if let data = file.data {
                        try data.write(to: staged, options: .atomic)
                    } else if let source = managedBodySource(file, slot: slot),
                              ingestExternalFile(at: source, to: staged) {
                        // Copied into the same atomic slot staging tree.
                    } else { throw AgentCanvasError.unavailable }
                    guard (try? staged.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
                        throw AgentCanvasError.unavailable
                    }
                    let final = slotDir.appendingPathComponent("body-files").appendingPathComponent(name)
                    file.data = nil
                    file.storagePath = final.path
                    file.path = final.path
                    saved[final.absoluteString] = file
                    replacements[oldURL] = final.absoluteString
                }
                content.items = Self.replacingFileURLs(content.items, replacements: replacements)
                content.managedBodyFiles = saved.isEmpty ? nil : saved
            }
            // Restore label into the staging dir.
            if let label = existingLabel, !label.isEmpty {
                try label.write(to: stagingDir.appendingPathComponent("label.txt"),
                                atomically: true, encoding: .utf8)
            }

            // v2.8.3 (fix): a slot may carry attachments even when its main content is
            // empty (attachments are added independently in the node canvas). Persist
            // payload if EITHER items or attachments exist; an empty slot is a
            // label-only staging dir (matches the previous wipe-then-empty behaviour).
            if !content.isEmpty || !content.attachments.isEmpty || content.hasManualThumbnail {
                for (groupIdx, items) in content.items.enumerated() {
                    let targetDir = stagingDir.appendingPathComponent("item_\(groupIdx)")
                    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

                    for item in items {
                        let safeName = encodeSafeFileName(item.type) + ".bin"
                        let typeFile = targetDir.appendingPathComponent(safeName)
                        try item.data.write(to: typeFile, options: .atomic)
                    }
                }

                // v2.11.0: 手动缩略图字节必须在写 content.json **之前**搬进 staging——meta 里记的
                // id 只有在字节确实落到 staging 后才算数，顺序颠倒会写出「指向不存在字节」的 meta。
                effectiveManualThumbnailId = try stageManualThumbnail(content,
                                                                     slot: slot,
                                                                     slotDir: slotDir,
                                                                     stagingDir: stagingDir)

                // Persist content identity so thumbnail keys survive app restarts.
                let meta = SlotContentMeta(contentId: content.contentId,
                                           updatedAt: content.updatedAt,
                                           manualThumbnailId: effectiveManualThumbnailId,
                                           htmlSource: content.htmlSource,
                                           itemTypeOrder: content.items.map { $0.map(\.type) },
                                           managedBodyFiles: content.managedBodyFiles)
                let metaData = try JSONEncoder().encode(meta)
                try metaData.write(to: stagingDir.appendingPathComponent("content.json"), options: .atomic)

                // Persist slot attachments alongside item data so they survive restarts.
                // Step 2 (v2.10.42) 附件字节外置：把「带字节」的附件写成独立文件
                // `{slotDir}/attachments/{id}.bin`，attachments.json 从此只存元数据 + storagePath
                // （data 置 nil）。externalizeAttachments 在 staging 目录内落盘，随整槽目录原子 swap
                // 一并生效——JSON 与其引用的 .bin 文件永远同生共死，不会出现「JSON 指向不存在字节」。
                if !content.attachments.isEmpty {
                    let externalized = try externalizeAttachments(content.attachments, slot: slot, stagingDir: stagingDir,
                                                                    attachmentSources: attachmentSources)
                    persistedAttachments = externalized
                    let attData = try JSONEncoder().encode(externalized)
                    try attData.write(to: stagingDir.appendingPathComponent("attachments.json"), options: .atomic)
                }
            }

            // ST-2 (v2.10.15): if this payload carries NO attachments but the slot's
            // on-disk attachments.json previously FAILED to decode (genuine corruption,
            // tracked in attachmentDecodeFailedSlots — NOT a legitimately-empty slot),
            // do NOT let the atomic swap physically drop that file: that would be
            // permanent data loss. Mirror the index-layer refusingToOverwriteWithEmpty
            // guard by carrying the original (corrupt) file into the staging dir so it
            // survives the swap, and log the refusal instead of silently clearing.
            if content.attachments.isEmpty, attachmentDecodeFailedSlots.contains(slot) {
                let liveAttachments = slotDir.appendingPathComponent("attachments.json")
                let stagedAttachments = stagingDir.appendingPathComponent("attachments.json")
                if FileManager.default.fileExists(atPath: liveAttachments.path),
                   !FileManager.default.fileExists(atPath: stagedAttachments.path) {
                    try? FileManager.default.copyItem(at: liveAttachments, to: stagedAttachments)
                    NSLog("[ClipSlots] WARNING: slot \(slot) attachments.json is corrupt (failed to decode); "
                        + "refusing to overwrite it with an empty payload — preserving the original file "
                        + "across the atomic write so it stays recoverable.")
                }
                // P2-04 (v2.10.45): 外置后 attachments.json 与字节分离，仅保 JSON 不保
                // {slotDir}/attachments/ 目录，原子 swap 后 JSON 引用的外置 .bin 仍会随 swap 丢失。
                // 守卫触发时连同整个 attachments/ 字节目录一并克隆进 staging，最大化保住可能仍有效的字节。
                let liveAttachmentsDir = slotDir.appendingPathComponent("attachments", isDirectory: true)
                let stagedAttachmentsDir = stagingDir.appendingPathComponent("attachments", isDirectory: true)
                if FileManager.default.fileExists(atPath: liveAttachmentsDir.path),
                   !FileManager.default.fileExists(atPath: stagedAttachmentsDir.path) {
                    try? FileManager.default.copyItem(at: liveAttachmentsDir, to: stagedAttachmentsDir)
                    NSLog("[ClipSlots] WARNING: slot \(slot) corrupt-guard — also preserved attachments/ byte directory across the atomic write.")
                }
            }

            // Atomic swap: replace the live slot dir with the fully-built staging dir.
            if FileManager.default.fileExists(atPath: slotDir.path) {
                _ = try FileManager.default.replaceItemAt(slotDir, withItemAt: stagingDir)
            } else {
                try FileManager.default.moveItem(at: stagingDir, to: slotDir)
            }
        } catch {
            // Best-effort cleanup of the staging dir; the original slot is untouched.
            try? FileManager.default.removeItem(at: stagingDir)
            throw error
        }

        // P2-C (v2.10.44): the atomic swap succeeded — hand back the on-disk attachment shape
        // so the caller can cache it (inline bytes released).
        return PersistedSlotShape(items: content.items, managedBodyFiles: content.managedBodyFiles,
                                  attachments: persistedAttachments,
                                  manualThumbnailId: effectiveManualThumbnailId)
    }

    private static func bodyFileName(_ attachment: SlotContent.SlotAttachment) -> String {
        let name = URL(fileURLWithPath: attachment.name).lastPathComponent
        return attachment.id.uuidString + "/" + (name.isEmpty ? "file" : name)
    }

    /// An undo snapshot may still name an owned body removed by an atomic
    /// overwrite/clear. Recover that UUID from this group's retained snapshots;
    /// external clipboard sources never use this fallback.
    private func managedBodySource(_ file: SlotContent.SlotAttachment, slot: Int) -> URL? {
        guard let path = file.storagePath ?? file.localFileReferencePath else { return nil }
        let source = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: source.path) { return source }
        let relative = "body-files/" + Self.bodyFileName(file)
        let expected = baseURL.appendingPathComponent(String(slot)).appendingPathComponent(relative)
        guard file.storagePath != nil, source.standardizedFileURL == expected.standardizedFileURL else { return nil }
        let trash = baseURL.deletingLastPathComponent().appendingPathComponent(".trash")
        let group = baseURL.lastPathComponent
        guard let entries = try? FileManager.default.contentsOfDirectory(at: trash,
            includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        for entry in entries {
            let name = entry.lastPathComponent
            let candidate: URL
            if name.hasPrefix("slot_overwritten_\(group)_\(slot)_")
                || name.hasPrefix("slot_cleared_\(group)_\(slot)_") {
                candidate = entry.appendingPathComponent(relative)
            } else if name.hasPrefix("group_cleared_\(group)_") {
                candidate = entry.appendingPathComponent(String(slot)).appendingPathComponent(relative)
            } else { continue }
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    private static func replacingFileURLs(_ items: [[PasteboardItem]],
                                          replacements: [String: String]) -> [[PasteboardItem]] {
        items.map { group in group.map { item in
            guard item.type == "public.file-url" || item.type == "public.url",
                  let old = String(data: item.data, encoding: .utf8),
                  let new = replacements[old] else { return item }
            return PasteboardItem(type: item.type, data: Data(new.utf8))
        } }
    }

    /// A multi-slot transaction stages outside the live group. Rebase only
    /// transaction-owned paths before exchanging directories, so persisted
    /// manifests and raw file-URL bytes already name their final locations.
    static func rebasePreparedSlot(_ staged: URL, to live: URL) throws {
        func path(_ old: String) -> String {
            guard old.hasPrefix(staged.path + "/") else { return old }
            return live.path + old.dropFirst(staged.path.count)
        }
        func file(_ input: SlotContent.SlotAttachment) -> SlotContent.SlotAttachment {
            var value = input
            value.storagePath = value.storagePath.map(path)
            value.path = value.path.map(path)
            return value
        }
        let metadataURL = staged.appendingPathComponent("content.json")
        if FileManager.default.fileExists(atPath: metadataURL.path) {
            var metadata = try JSONDecoder().decode(SlotContentMeta.self, from: Data(contentsOf: metadataURL))
            if let managed = metadata.managedBodyFiles {
                metadata.managedBodyFiles = Dictionary(managed.map { key, value in
                    let oldURL = URL(string: key)
                    let newKey = oldURL.map { URL(fileURLWithPath: path($0.path)).absoluteString } ?? key
                    return (newKey, file(value))
                }, uniquingKeysWith: { a, _ in a })
            }
            try JSONEncoder().encode(metadata).write(to: metadataURL, options: .atomic)
        }
        let attachmentsURL = staged.appendingPathComponent("attachments.json")
        if FileManager.default.fileExists(atPath: attachmentsURL.path) {
            let attachments = try JSONDecoder().decode([SlotContent.SlotAttachment].self,
                                                       from: Data(contentsOf: attachmentsURL))
            try JSONEncoder().encode(attachments.map(file)).write(to: attachmentsURL, options: .atomic)
        }
        for directory in try FileManager.default.contentsOfDirectory(at: staged, includingPropertiesForKeys: nil)
            where directory.lastPathComponent.hasPrefix("item_") {
          for type in ["public.file-url", "public.url"] {
            let itemURL = directory.appendingPathComponent(type + ".bin")
            guard FileManager.default.fileExists(atPath: itemURL.path),
                  let old = String(data: try Data(contentsOf: itemURL), encoding: .utf8),
                  let url = URL(string: old), url.isFileURL, url.path.hasPrefix(staged.path + "/") else { continue }
            try Data(URL(fileURLWithPath: path(url.path)).absoluteString.utf8).write(to: itemURL, options: .atomic)
          }
        }
    }

    /// v2.11.0「槽位缩略图手动上传」：把手动缩略图字节搬进 staging 目录，返回实际生效的 id。
    ///
    /// 与 `externalizeAttachments` 同源的道理——`writeSlotContent` 用「staging 整目录原子 swap」
    /// 落盘，**任何没被显式搬进 staging 的文件都会在 swap 后物理消失**。所以每次写槽位都必须重新
    /// 把缩略图字节放进 staging，否则「只改了标签 / 只编辑了正文」这类无关写入就会顺手把用户的
    /// 封面图抹掉。字节来源优先级：
    ///   1) `pendingManualThumbnailData`：本次新设置的图（GUI 压缩后的 JPEG / pack 导入的字节），
    ///      直接写文件。
    ///   2) live 目录里的现存 `.bin`：历次写入留下的图，用 clonefile(2) 写时复制克隆进 staging
    ///      （亚毫秒、常数时间、不放大磁盘占用，与附件 A-5/A-2 的做法一致）。
    ///   3) 都没有：说明 id 悬空（字节丢失/被外部删除），返回 nil 让它自然降级为「无手动缩略图」，
    ///      而不是写出一个指向不存在文件的 meta。
    private func stageManualThumbnail(_ content: SlotContent,
                                      slot: Int,
                                      slotDir: URL,
                                      stagingDir: URL) throws -> String? {
        guard let id = content.manualThumbnailId, !id.isEmpty else { return nil }

        let fm = FileManager.default
        let stagingAttachmentsDir = stagingDir.appendingPathComponent("attachments", isDirectory: true)
        let dest = stagingAttachmentsDir.appendingPathComponent("\(id).bin")

        // externalizeAttachments 可能已经建过该目录（附件与缩略图共用 attachments/）。
        if !fm.fileExists(atPath: stagingAttachmentsDir.path) {
            try fm.createDirectory(at: stagingAttachmentsDir, withIntermediateDirectories: true)
        }
        // 极端巧合：新缩略图 id 与某个附件 id 撞名（id 都是 UUID，实际不可能，但撞了就是静默覆盖
        // 附件字节的严重后果）。已存在即视为已就位，不覆盖。
        if fm.fileExists(atPath: dest.path) { return id }

        // 情形 1：本次新设置的字节。
        if let data = content.pendingManualThumbnailData, !data.isEmpty {
            try data.write(to: dest, options: .atomic)
            return id
        }

        // 情形 2：把 live 目录里的既有字节克隆进 staging，保证它熬过这次原子 swap。
        let live = Self.manualThumbnailFile(in: slotDir, id: id)
        if fm.fileExists(atPath: live.path) {
            if cloneLinkOrCopyFile(at: live, to: dest) { return id }
            NSLog("[ClipSlots] stageManualThumbnail slot=\(slot): failed to carry \(id).bin across the "
                + "atomic swap; dropping the manual thumbnail rather than persisting a dangling id")
            return nil
        }

        // 情形 3：id 悬空——降级为「无手动缩略图」，下次读取即自愈。
        NSLog("[ClipSlots] stageManualThumbnail slot=\(slot): no bytes for manual thumbnail \(id) "
            + "(neither pending data nor an on-disk .bin); dropping the id")
        return nil
    }

    /// Step 2 (v2.10.42) 附件字节外置：把每个「带字节」的附件写成独立文件
    /// `{stagingDir}/attachments/{id}.bin`（随整槽目录原子 swap 后成为 `{slotDir}/attachments/{id}.bin`），
    /// 返回「字节已外置」的附件数组（`data=nil`、`storagePath=最终路径`）用于写入 attachments.json。
    ///
    /// 字节来源优先级：
    ///   1) 内联 `data`（新写入 / 尚未迁移的内存态）——直接写文件；inline 已在内存中，不额外放大内存。
    ///   2) 已外置的 `storagePath` 指向的现存文件（本槽历次写入 / 读后内存 data 为 nil）——用 clonefile
    ///      克隆进 staging，保证「重写槽位（如只改正文/标签）」时不丢历史外置字节；否则整槽目录每次
    ///      staging→原子 swap，旧 `.bin` 会随 swap 一并消失。
    ///   3) 二者皆无但 `path` / `originalPath` 指向一个【现存的外部源文件】（纯路径引用型附件，
    ///      如 CLI write-attachment / GUI 拖拽刚加进来的文件）——P0 (v2.10.99) 起在此摄取其字节
    ///      进自有 `.bin`，把「寄生在外部文件上的引用」转成「自有副本」。这是附件丢失 bug 的修复点，
    ///      详见该分支内的长注释。
    ///   4) 以上皆无（url / reference / 真断链）——原样保留元数据，不外置。
    private func externalizeAttachments(_ attachments: [SlotContent.SlotAttachment],
                                        slot: Int,
                                        stagingDir: URL,
                                        attachmentSources: [UUID: URL]) throws -> [SlotContent.SlotAttachment] {
        let fm = FileManager.default
        let finalAttachmentsDir = baseURL.appendingPathComponent(String(slot))
            .appendingPathComponent("attachments", isDirectory: true)
        let stagingAttachmentsDir = stagingDir.appendingPathComponent("attachments", isDirectory: true)

        func ensureStagingDir() throws {
            if !fm.fileExists(atPath: stagingAttachmentsDir.path) {
                try fm.createDirectory(at: stagingAttachmentsDir, withIntermediateDirectories: true)
            }
        }

        var result: [SlotContent.SlotAttachment] = []
        result.reserveCapacity(attachments.count)

        for att in attachments {
            let binName = att.id.uuidString + ".bin"
            let destFile = stagingAttachmentsDir.appendingPathComponent(binName)
            // storagePath 记录的是「原子 swap 后」的最终路径，读侧稳定可寻址。
            let finalPath = finalAttachmentsDir.appendingPathComponent(binName).path

            var out = att
            if let source = attachmentSources[att.id] {
                // An import source is required input, never a persistent fallback path.
                try ensureStagingDir()
                guard ingestExternalFile(at: source, to: destFile) else {
                    throw SlotStorageError.attachmentIngestFailed(slot: slot, attachment: att.id, source: source.path)
                }
                out.data = nil
                out.storagePath = finalPath
            } else if let inline = att.data, !inline.isEmpty {
                // 情形 1：内联字节 → 落成独立文件。
                try ensureStagingDir()
                try inline.write(to: destFile, options: .atomic)
                out.data = nil
                out.storagePath = finalPath
            } else if let sp = att.storagePath, !sp.isEmpty, fm.fileExists(atPath: sp) {
                // 情形 2：本已外置、内存无 data → 把现存 .bin 克隆进 staging（零内存），
                // 否则整目录原子 swap 会把旧字节文件一并替换掉导致丢失。
                try ensureStagingDir()
                try? fm.removeItem(at: destFile)
                if cloneLinkOrCopyFile(at: URL(fileURLWithPath: sp), to: destFile) {
                    out.data = nil
                    out.storagePath = finalPath
                } else {
                    // P1-A (v2.10.44): 克隆现存 .bin 失败 → 抛错中断整槽写入，放弃原子 swap。
                    // 旧实现把 storagePath 置 nil 后继续写 attachments.json 并完成 swap，会把仍在
                    // 【旧槽目录】下的原始 .bin 随整目录替换掉 → 附件字节永久丢失（本槽内存 data 已为
                    // nil，无处可回退）。抛错后 writeSlotContent 的 catch 清理 staging、保留原槽目录
                    // 及其现存字节，本次写入整体回滚；宁可让本次 set 失败，也绝不静默丢字节。
                    NSLog("[ClipSlots] externalizeAttachments slot=\(slot) att=\(att.id) clone FAIL from \(sp) — aborting write to preserve existing bytes")
                    throw SlotStorageError.attachmentExternalizeFailed(slot: slot, attachment: att.id, source: sp)
                }
            } else {
                // 情形 3：内联无 data 且 storagePath 缺失 / 断链。
                // P2-03 (v2.10.45): 清空 storagePath 前先【回探规范路径】{slotDir}/attachments/{id}.bin。
                // att.storagePath 可能是绕过 P1-B normalizeStoragePaths 的陈旧路径（未来重构、或从持久化
                // JSON 直接构造 SlotContent 而绕过 readSlotContent），而真实字节其实仍躺在规范位置。整槽
                // 目录每次 staging→原子 swap 会把 live 目录整体替换掉，若不把规范路径下的 .bin 克隆进
                // staging，swap 后这份真实字节就被丢弃 → 永久丢失。故：
                //   • 规范路径存在 → 按情形 2 克隆进 staging 并回填 storagePath（克隆失败同样抛错回滚）；
                //   • 仅当规范路径也确不存在时，才判为真断链、清空 storagePath（如实反映，避免读侧误判有字节）。
                let canonicalURL = finalAttachmentsDir.appendingPathComponent(binName)
                if fm.fileExists(atPath: canonicalURL.path) {
                    try ensureStagingDir()
                    try? fm.removeItem(at: destFile)
                    if cloneLinkOrCopyFile(at: canonicalURL, to: destFile) {
                        out.data = nil
                        out.storagePath = finalPath
                    } else {
                        NSLog("[ClipSlots] externalizeAttachments slot=\(slot) att=\(att.id) clone FAIL; preserving existing bytes")
                        throw SlotStorageError.attachmentExternalizeFailed(slot: slot, attachment: att.id, source: canonicalURL.path)
                    }
                } else if let srcPath = att.localFileReferencePath,
                          fm.fileExists(atPath: srcPath),
                          (try? URL(fileURLWithPath: srcPath).resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                    // ── 情形 2.5（P0 修复，v2.10.99）：外部本地文件引用 → 摄取字节，转为自有外置副本。
                    //
                    // 这是「附件显示⚠️文件不存在」的根因修复点。此前 CLI `write-attachment`、GUI 拖拽
                    // 与文件选择器都只把源文件的【绝对路径】写进 attachments.json（data=nil、
                    // storagePath=nil），字节从未进入 App 数据目录。于是附件的存活完全寄生在外部源文件上：
                    // 源文件被删、被移动、或位于 /tmp、/private/tmp、Aime 共享目录等【会被系统或工具自动
                    // 清理】的临时路径时，附件即静默永久失效——元数据还在，字节没了。线上实例：一整页 4 个
                    // 槽位 26 个附件的 path 全部指向 /private/tmp/aime-agent-shared-dir/...，临时目录被回收
                    // 后集体断链，且因从未落盘，.trash 里的备份也只有 attachments.json，无从恢复。
                    //
                    // 修复策略——在【唯一的落盘汇聚点】摄取，而不是逐个修每条写入链路：
                    // 所有写入路径（CLI write-attachment / GUI 拖拽 / 文件选择器 / pack 导入 / 自动存储）
                    // 最终都经由 set() → writeSlotContent → 本函数，因此只要这里补上「引用型附件首次落盘时
                    // 顺手把字节摄取进来」，全部入口一次性收敛，不会再有新增入口漏掉这一步。
                    //
                    // 摄取后 storagePath 指向自有 `.bin`，字节从此由存储层掌管，享受既有的全部保障：
                    // 情形 2 的跨写入克隆保活、normalizeStoragePaths 的数据目录迁移重定位、.trash 备份
                    // 含真实字节因而可恢复。同时【保留 originalPath】记录来源以便展示与 pack 导出。
                    //
                    // 用 clonefile 而非硬链接：APFS 上是 O(1) copy-on-write，摄取 GB 级视频也不会长时间
                    // 占着跨进程 StorageLock，且不与用户源文件共享 inode（见 ingestExternalFile 注释）。
                    try ensureStagingDir()
                    try? fm.removeItem(at: destFile)
                    if ingestExternalFile(at: URL(fileURLWithPath: srcPath), to: destFile) {
                        out.data = nil
                        out.storagePath = finalPath
                        // 保留来源路径用于展示 / pack 导出溯源；字节已自有，源文件此后可安全消失。
                        if out.originalPath == nil || out.originalPath?.isEmpty == true {
                            out.originalPath = srcPath
                        }
                        NSLog("[ClipSlots] externalizeAttachments slot=\(slot) att=\(att.id) ingested external file")
                    } else {
                        // 摄取失败（磁盘满 / 权限 / 源文件读不了）→ 与情形 2 同样抛错回滚整槽写入。
                        // 绝不「静默写入一条注定断链的纯路径记录」：那正是本次 bug 的形态，用户会以为
                        // 附件已安全存档，实际只存了个迟早失效的路径。宁可让本次写入显式失败并报错。
                        NSLog("[ClipSlots] externalizeAttachments slot=\(slot) att=\(att.id) ingest FAIL; preserving existing bytes")
                        throw SlotStorageError.attachmentIngestFailed(slot: slot, attachment: att.id, source: srcPath)
                    }
                } else if let sp = att.storagePath, !sp.isEmpty {
                    // 规范路径也不存在 → 真断链，清空以如实反映断链，避免读侧误判有字节。
                    out.storagePath = nil
                }
            }
            result.append(out)
        }
        return result
    }

    /// Step 2 (v2.10.42) 老数据懒迁移：把 attachments.json 里仍内联着 base64 `data` 的老附件
    /// 字节外置成独立文件 `{slotDir}/attachments/{id}.bin`，并回写 JSON（data 置 nil、写入
    /// storagePath），使老数据收敛到新格式。仅在 get() 的慢路径（已持跨进程 StorageLock + 串行
    /// queue）内被 readSlotContent 调用，故此处磁盘写入是并发安全的。
    ///
    /// 崩溃安全（要求 5）——严格的落盘顺序 + 原子操作：
    ///   1) 逐条把内联字节写入唯一命名的临时文件，再 rename 到最终 `{id}.bin`（rename 前最终名不
    ///      可见，崩溃只会留下可被覆盖/清理的 .tmp，绝不产生半截 .bin）。
    ///   2) 只有 .bin 全部安全落盘后，才原子改写 attachments.json 去掉内联 data。
    ///   因此任意时刻「原始内联 data」与「已外置 .bin」至少一份完整存在：崩溃在改写 JSON 之前 →
    ///   旧 JSON（含 data）仍在，下次读幂等重迁；崩溃在之后 → .bin + 新 JSON 一致。原始 data 永不丢。
    ///
    /// 无迁移需求时（新数据 / 无内联 data）零写盘，直接返回原数组，不影响正常读取。
    private func migrateInlineAttachmentsIfNeeded(_ attachments: [SlotContent.SlotAttachment],
                                                  slotDir: URL) -> [SlotContent.SlotAttachment] {
        let fm = FileManager.default
        // 需要迁移 = 携带内联 data，且尚无可用的外置文件。
        func needsMigration(_ att: SlotContent.SlotAttachment) -> Bool {
            guard let d = att.data, !d.isEmpty else { return false }
            if let sp = att.storagePath, !sp.isEmpty, fm.fileExists(atPath: sp) { return false }
            return true
        }
        guard attachments.contains(where: needsMigration) else { return attachments }

        let attachmentsDir = slotDir.appendingPathComponent("attachments", isDirectory: true)
        var migrated = attachments
        var anyChanged = false

        for i in migrated.indices {
            let att = migrated[i]
            guard needsMigration(att), let bytes = att.data else { continue }
            let binName = att.id.uuidString + ".bin"
            let finalFile = attachmentsDir.appendingPathComponent(binName)
            do {
                if !fm.fileExists(atPath: attachmentsDir.path) {
                    try fm.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
                }
                // 临时文件 + rename：唯一命名的 .tmp 写完再 move 到最终名，保证最终 .bin 不会半截。
                let tmpFile = attachmentsDir.appendingPathComponent(".mig_\(binName)_\(UUID().uuidString).tmp")
                try bytes.write(to: tmpFile)
                if fm.fileExists(atPath: finalFile.path) { try? fm.removeItem(at: finalFile) }
                try fm.moveItem(at: tmpFile, to: finalFile)
                // .bin 安全落盘后，才把内存态改为「已外置」：data 置 nil、storagePath 指向新文件。
                migrated[i].data = nil
                migrated[i].storagePath = finalFile.path
                anyChanged = true
            } catch {
                // 单条迁移失败：保留内联 data（绝不丢原始字节），下次读再重试（幂等）。
                NSLog("[ClipSlots] migrate attachment slot=\(slotDir.lastPathComponent) att=\(att.id) FAIL: \(ApplicationDiagnostics.error(error))")
            }
        }

        // 只有确有字节成功外置后，才原子改写 attachments.json（此时 .bin 已安全落盘）。
        if anyChanged {
            do {
                let attData = try JSONEncoder().encode(migrated)
                try attData.write(to: slotDir.appendingPathComponent("attachments.json"), options: .atomic)
            } catch {
                // JSON 改写失败：.bin 已在盘上但 JSON 仍是旧的（含 data）——数据不丢；下次读因旧 JSON
                // 无 storagePath 仍判定需迁移，会覆盖同名 .bin 并重试写 JSON（幂等）。本次返回 migrated
                // （storagePath 已指向存在文件），读取正常。
            NSLog("[ClipSlots] migrate rewrite attachments.json FAIL slot=\(slotDir.lastPathComponent): \(ApplicationDiagnostics.error(error))")
            }
            // P2-B (v2.10.44): 懒迁移直接写 live slotDir（.bin + attachments.json）。这是由「读」
            // 触发的写，不经过任何 GUI 写入入口，GUI 的 FSEvents watcher 会把它当外部写触发多余
            // reloadAll（升级后首次读老数据时尤为集中）。通知 GUI 登记自写指纹 / 抑制 watcher。
            // CLI 中该 hook 为 nil，无副作用。
            SlotStorage.didWriteLiveSlotDir?()
        }
        return migrated
    }

    /// P1-B (v2.10.44): 修正外置附件的 `storagePath`，消除「存量绝对路径不可移植」的断链回归。
    ///
    /// `attachments.json` 里的 `storagePath` 存的是【写入时】的绝对路径（如
    /// `/Users/alice/.local/share/clipslots/.../attachments/{id}.bin`）。一旦整个数据目录被迁移、
    /// 换机恢复、或 `CLIPSLOTS_DATA_DIR` 指向别处，存量绝对路径就整体失效，`resolveData()`
    /// 走 `fileExists(sp)` 全部落空 → 附件字节全量断链（其实字节就在 slotDir 旁边）。
    ///
    /// 约定：外置字节文件恒为 `{slotDir}/attachments/{id}.bin`，永远与 `attachments.json` 同目录树。
    /// 因此读取时按【当前】slotDir 重建期望路径：只要该 `.bin` 就在当前 slotDir 下，就把
    /// `storagePath` 回填成当前真实绝对路径，无论存量记录是否已失效。仅改内存态（下次 `set()`
    /// 的 externalize 情形 2 会自然把修正后的路径持久化到 JSON），不在读路径额外写盘，避免多余的
    /// watcher 抖动。若当前 slotDir 下不存在该 `.bin`（例如同机原位仍有效、或真断链），保持原
    /// `storagePath` 不动——`resolveData()` 仍会 `fileExists` 校验，真断链时返回 nil，行为不回退。
    private func normalizeStoragePaths(_ attachments: [SlotContent.SlotAttachment],
                                       slotDir: URL) -> [SlotContent.SlotAttachment] {
        let fm = FileManager.default
        let attachmentsDir = slotDir.appendingPathComponent("attachments", isDirectory: true)
        var out = attachments
        for i in out.indices {
            // 仅处理「字节应由存储层外置管理」的附件：有 storagePath 记录且内存无 inline data。
            guard out[i].data == nil else { continue }
            let expected = attachmentsDir.appendingPathComponent(out[i].id.uuidString + ".bin")
            guard fm.fileExists(atPath: expected.path) else { continue }
            // 外置文件就在当前 slotDir 下——以当前真实路径为准，覆盖可能已失效的存量绝对路径。
            if out[i].storagePath != expected.path {
                out[i].storagePath = expected.path
            }
        }
        return out
    }


    private let slashPlaceholder = "$slash$"

    private func encodeSafeFileName(_ raw: String) -> String {
        raw.replacingOccurrences(of: "/", with: slashPlaceholder)
    }

    private func decodeSafeFileName(_ encoded: String) -> String {
        encoded.replacingOccurrences(of: slashPlaceholder, with: "/")
    }

    // MARK: - Manifest

    private func manifestURL() -> URL {
        baseURL.appendingPathComponent("manifest.json")
    }

    private func readManifest() throws -> SlotManifest {
        let data = try Data(contentsOf: manifestURL())
        return try JSONDecoder().decode(SlotManifest.self, from: data)
    }

    private func updateManifest() throws -> Bool {
        var entries: [SlotManifest.Entry] = []
        // ★ v2.10.91 (perf 第五轮): 一个 formatter 复用，且时间取「槽位目录自身的修改时间」而非
        // 「本次重建时刻」，见文件末尾写盘处的说明。
        let isoFormatter = ISO8601DateFormatter()

        // v2.10.3 (P2): enumerate actual on-disk integer-named slot dirs instead of a
        // hardcoded `1...10`, so a larger configured slot count is not silently dropped.
        let slotNumbers = (try? FileManager.default.contentsOfDirectory(atPath: baseURL.path))?
            .compactMap { Int($0) }
            .sorted() ?? []

        for slot in slotNumbers {
            let slotDir = baseURL.appendingPathComponent(String(slot))

            var isSlotDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: slotDir.path, isDirectory: &isSlotDir), isSlotDir.boolValue else {
                continue
            }

            // Find the first item_N directory
            let itemDirs = try FileManager.default.contentsOfDirectory(at: slotDir, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("item_") }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

            guard !itemDirs.isEmpty, let firstItemDir = itemDirs.first else { continue }

            var types: [String] = []
            var totalBytes = 0
            var preview = "(empty)"
            let itemCount = itemDirs.count

            // Read all item dirs for types and totals
            for itemDir in itemDirs {
                let files = try FileManager.default.contentsOfDirectory(at: itemDir, includingPropertiesForKeys: [.fileSizeKey])
                for file in files where file.pathExtension == "bin" {
                    let encodedType = file.deletingPathExtension().lastPathComponent
                    let typeName = decodeSafeFileName(encodedType)
                    types.append(typeName)

                    let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
                    if let size = attrs[.size] as? Int { totalBytes += size }

                    // Preview from the first item dir only
                    if itemDir == firstItemDir {
                        if typeName == "public.utf8-plain-text" || typeName == "NSStringPboardType" {
                            if let data = try? Data(contentsOf: file),
                               let str = String(data: data, encoding: .utf8) {
                                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                                preview = String(trimmed.prefix(37))
                            }
                        } else if typeName == "public.rtf" {
                            preview = "[Rich Text]"
                        } else if typeName.contains("image") {
                            preview = "[Image \(totalBytes / 1024)KB]"
                        } else if typeName == "public.file-url" {
                            if let data = try? Data(contentsOf: file),
                               let urlStr = String(data: data, encoding: .utf8),
                               let url = URL(string: urlStr) {
                                preview = "[File] \(url.lastPathComponent)"
                            } else {
                                preview = "[File]"
                            }
                        }
                    }
                }
            }

            if let label = getLabel(slot), !label.isEmpty {
                preview = "[\(label)] \(preview)"
            }

            if preview.hasPrefix("[Rich Text]"),
               let richTextFile = firstItemDir.appendingPathComponent(encodeSafeFileName("public.utf8-plain-text") + ".bin") as URL?,
               FileManager.default.fileExists(atPath: richTextFile.path),
               let data = try? Data(contentsOf: richTextFile),
               let text = String(data: data, encoding: .utf8) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let chars = trimmed.count
                let suffix = chars > 0 ? " \(chars) chars: \(String(trimmed.prefix(37)))" : ""
                preview = "[Rich Text]\(suffix)"
            }

            // ★ v2.10.91 (perf 第五轮): updatedAt 改用「该槽位目录的实际修改时间」（取不到才退回 now）。
            // 原来写的是 `Date()` = 本次重建时刻，导致 manifest.json 的字节**每次重建必然不同**，
            // 于是下面的「写前比对」永远无法生效，任何一次重建都会在被监听目录里制造一次 mtime 变化
            // → FSEvents → 全量 reloadAll。改用槽位目录 mtime 后：内容没变 ⇒ 字节不变 ⇒ 不写盘。
            // 语义上也更准确（这个字段本就该表达「槽位何时被更新」），且 manifest.json 是纯诊断产物
            // （readManifest 无任何调用方，CLI / 文档 / 导出包都不读它），不影响任何功能行为。
            let slotUpdatedAt = (try? FileManager.default.attributesOfItem(atPath: slotDir.path))?[.modificationDate] as? Date
            entries.append(SlotManifest.Entry(
                description: preview,
                itemCount: itemCount,
                slot: slot,
                totalBytes: totalBytes,
                types: types.sorted(),
                updatedAt: isoFormatter.string(from: slotUpdatedAt ?? Date())
            ))
        }

        let manifest = SlotManifest(entries: entries, version: 1)
        let data = try JSONEncoder().encode(manifest)
        // ★ v2.10.91 (perf 第五轮): 写前比对 —— 与磁盘上现有 manifest.json 字节一致就不写。
        // 返回值告诉调用方「本次是否真的动了磁盘」，以便 GUI 把这次（发生在写入路径之后、异步落盘的）
        // 写入纳入自写抑制，避免被自己的 watcher 判成外部写。
        if let existing = try? Data(contentsOf: manifestURL()), existing == data {
            return false
        }
        try data.write(to: manifestURL(), options: .atomic)
        return true
    }
}
