import Foundation
import UniformTypeIdentifiers

// MARK: - Slot Group Direction (v2.4.1)

public enum SlotGroupDirection {
    case previous
    case next
}

// P0-1: raised by saveIndex when a save would overwrite real data with the empty fallback.
public enum SpecialSlotStorageError: Error {
    case refusingToOverwriteWithEmptyIndex
}

public final class SpecialSlotStorage {
    public static let shared = SpecialSlotStorage()

    // MARK: - 两个存储根（v2.14.0）

    /// 这个实例扮演的角色。
    ///
    /// 一个进程里有**两个** `SpecialSlotStorage` 实例，各管一个磁盘根：
    ///
    ///   - `.main` → `special_slots/`：用户的槽位库（页面 / 组 / 槽位），唯一资产，死保。
    ///   - `.canvasPrivate` → `canvas/private_slots/`：画布上「没有对应槽位的节点」的内容落点。
    ///     它对槽位库完全不可见 —— 不是被过滤，而是不在同一张索引里（见 `ClipSlotsPaths.canvasPrivateSlots`）。
    ///
    /// 角色不是装饰：`.canvasPrivate` 要跳过两件**只对槽位库成立**的事 ——
    ///   1. 首启时把 legacy `slots/` 目录迁移成"默认槽位组"（画布私有库里凭空多一份用户数据副本）；
    ///   2. `repairDefaultsIfNeeded()` 强行补出「默认页面 / 默认槽位组」（画布私有库不需要默认组，
    ///      它的组全部由画布项目按需创建）。
    public enum Role: String {
        case main
        case canvasPrivate
    }

    public let role: Role

    /// 画布私有内容的存储（v2.14.0）。惰性单例：只有真的用到画布时才建目录。
    public static let canvasPrivate = SpecialSlotStorage(baseDirectory: ClipSlotsPaths.canvasPrivateSlots,
                                                        role: .canvasPrivate)

    /// 按组 id 选存储 —— **所有**拿着"任意组 id"读写内容的代码都必须经过这里（v2.14.0）。
    ///
    /// 保留组 id（`__unfiled__` / `__canvas__*`）的内容在画布私有库里，普通组在槽位库里。
    /// 调用方（画布卡片、缩略图、附件面板、生成结果回写……）不需要知道这件事，只要别直接抓
    /// `SpecialSlotStorage.shared`。
    public static func storage(forGroupId id: String) -> SpecialSlotStorage {
        isReservedGroupId(id) ? canvasPrivate : shared
    }

    // MARK: - 画布私有组（v2.11.8 二轮引入，v2.14.0 搬出槽位库）

    /// 「未入库」的**保留 id**，也是默认画布项目的私有组 id。
    ///
    /// ## 画布节点的内容为什么还是"槽位形状"
    /// `CanvasNode.id` 是 `"\(groupId)#\(slot)"` 派生的 —— 节点在数据层必须指向一个内容落点，
    /// 否则它既没有身份也没有内容。把 id 改成可空是一次跨 Kit/CLI/存储/画布文档的大改。
    /// 所以画布私有内容沿用"组 + 槽位"的物理形状，好处是附件外置、Label、手动缩略图、`.trash`
    /// 兜底、跨进程锁全都免费继承。
    ///
    /// ## ★ v2.14.0：形状一样，但**不在同一个库里**
    /// v2.13.x 之前这些组就在 `special_slots/index.json` 里，靠"发布边界过滤"对用户隐身。
    /// 那是错的：过滤点不止一处（漏了两条旁路赋值），它们还挂在真实页面下、被算进这一页的组数。
    /// 用户的反馈很直接 —— 「未入库和暂存区都会占用槽位组的创建，不应该显示在默认页面中」。
    ///
    /// 现在它们活在 `canvas/private_slots/index.json`（`SpecialSlotStorage.canvasPrivate`）：
    /// 槽位库的索引里**没有任何记录**，所以编辑页组标签栏、页面组数、切组快捷键、`list-groups`
    /// 结构性地看不到它 —— 不需要过滤。`isReservedGroupId` 的职责也随之从"过滤"变成"选存储"
    /// （见 `storage(forGroupId:)`）。
    public static let unfiledGroupId = "__unfiled__"
    /// 画布私有内容分区的展示名。所有项目统一叫这个（v2.14.0 起不再有「暂存区」这种第二种叫法）。
    public static let unfiledGroupName = "未入库"
    /// 单个画布项目的私有内容容量。
    ///
    /// 普通槽位组固定 10 个（`Config.slots` 上限也是 10）。画布是草稿区，用户可能连着建十几个
    /// 节点再慢慢归档，卡在 10 会让「新建节点」直接失败。存储层本身没有 1...10 的硬校验
    /// （槽位是一文件一槽），所以这里可以放宽；给 60 是因为再多的话侧栏那一列会长到没法用。
    public static let unfiledCapacity = 60

    /// 画布私有库里的**宿主页面** id（v2.14.0）。
    ///
    /// `SpecialSlot.pageId` 非空是字段约束，而画布私有库根本没有"页面"这个概念，所以给它一个
    /// 固定的宿主页面。它只存在于 `canvas/private_slots/index.json` 里，永远不会出现在任何 UI。
    public static let canvasPrivatePageId = "canvas_private_page"

    /// 画布**项目私有组**的 id 前缀（v2.13.0）。
    ///
    /// 每个项目各自持有一个私有组：容量互不挤占，删项目时能把它那部分内容整块带走。
    /// 默认项目**沿用** `__unfiled__`（见 `CanvasProject.privateGroupId`）：老用户的画布内容全在
    /// 那里，换 id 就得整组搬家，而搬家是有损操作（附件外置、Label、缩略图都要跟着走）。
    public static let canvasGroupPrefix = "__canvas__"

    /// 某个画布项目的私有组 id。
    public static func canvasGroupId(forProject projectId: String) -> String {
        canvasGroupPrefix + projectId
    }

    /// 是不是画布私有组的 id。
    ///
    /// ★ v2.14.0 起它的用途是**选存储**（`storage(forGroupId:)`）而不是"从列表里过滤掉"：
    /// 这类 id 的内容在 `canvas/private_slots` 里，普通组在 `special_slots` 里。历史上散落的
    /// 过滤点保留着当第二道防线（老数据在迁移前仍可能在主索引里带着它们）。
    public static func isReservedGroupId(_ id: String) -> Bool {
        id == unfiledGroupId || id.hasPrefix(canvasGroupPrefix)
    }

    private let baseDir: URL

    /// 这个实例的磁盘根（v2.14.0）。迁移代码要在两个根之间搬目录，所以必须能读到。
    public var storageRoot: URL { baseDir }
    private let indexURL: URL
    private struct IndexFingerprint: Equatable {
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
    }
    private var cachedIndex: (fingerprint: IndexFingerprint, index: SpecialSlotIndex)?

    private func indexFingerprint() -> IndexFingerprint? {
        var info = stat()
        guard stat(indexURL.path, &info) == 0 else { return nil }
        return IndexFingerprint(inode: UInt64(info.st_ino), size: Int64(info.st_size),
                                seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
    }
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let queue = DispatchQueue(label: "com.clipslots.specialstorage", qos: .utility)
    /// v2.9.4 (#4): cross-process advisory lock. Acquired OUTSIDE `queue` (never
    /// dispatched onto it) so `flock` acquisition can never deadlock with the
    /// serial `queue.sync` used inside `loadIndex`.
    private let storageLock = StorageLock.shared

    /// P1-4 (v2.10.9): "poison" flag set true when loadIndex() hits a genuine
    /// DECODE failure (corrupt index.json that physically exists), reset false on
    /// a clean successful decode. saveIndex() consults it to refuse persisting the
    /// schemaVersion=0 empty fallback (or a single slot appended to it) over real
    /// data — the P0-1 "completely empty" guard alone does not catch that case.
    ///
    /// P2 (v2.10.13): 该标志此前在 loadIndex()（queue.sync 内，行 398/415）写、在
    /// saveIndex()（不在 queue.sync 内，行 469）读，跨队列裸访问存在数据竞争（TSan 可报）。
    /// 改为经专用 NSLock 原子访问的计算属性——loadIndex 已在 queue.sync 内也能安全读写
    /// （不同锁，不会自锁），saveIndex 在任意上下文读取也线程安全。
    private let decodeFailedLock = NSLock()
    private var _lastLoadDecodeFailed = false
    private var lastLoadDecodeFailed: Bool {
        get { decodeFailedLock.lock(); defer { decodeFailedLock.unlock() }; return _lastLoadDecodeFailed }
        set { decodeFailedLock.lock(); defer { decodeFailedLock.unlock() }; _lastLoadDecodeFailed = newValue }
    }

    // F7 (契约5): records what the startup default-page/group repair did on this
    // process. Empty => nothing needed repair. Read by the CLI to emit `repaired`
    // (+ `repair_actions`) on responses.
    // DS-5 (v2.10.30): `lastRepairActions` is written on the background repair path
    // (repairDefaultsIfNeeded) and read by the CLI/UI on another thread — an unsynchronized
    // Array read/write is a data race (can crash / read a torn value). Back it with a private
    // store guarded by a dedicated lock; expose thread-safe get/set accessors.
    private var _lastRepairActions: [String] = []
    private let repairActionsLock = NSLock()
    public private(set) var lastRepairActions: [String] {
        get { repairActionsLock.lock(); defer { repairActionsLock.unlock() }; return _lastRepairActions }
        set { repairActionsLock.lock(); _lastRepairActions = newValue; repairActionsLock.unlock() }
    }
    public var didRepairDefaults: Bool { !lastRepairActions.isEmpty }

    public convenience init() {
        // v2.9.29: honor CLIPSLOTS_DATA_DIR via ClipSlotsPaths (env > default).
        self.init(baseDirectory: ClipSlotsPaths.specialSlots, role: .main)
    }

    /// v2.14.0：带根目录 + 角色的初始化。画布私有库（`.canvasPrivate`）走这条。
    public init(baseDirectory: URL, role: Role) {
        self.role = role
        baseDir = baseDirectory
        indexURL = baseDir.appendingPathComponent("index.json")

        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        try? storageLock.withLock { try SlotMoveDiskTransaction.recover() }
        ensureInitialized()
        // F7 (契约5): detect + auto-repair a missing default page / default group on
        // every process init (before trash cleanup so a repaired install is fully
        // consistent for the command about to run).
        //
        // v2.14.0：画布私有库不走这一步。它没有"默认组"的概念（组 = 画布项目，按需创建），
        // 补出来的「默认槽位组」只会变成一个永远空着、谁都不认识的目录。
        if role == .main {
            repairDefaultsIfNeeded()
        }
        // v2.9.5 (Feature #1): opportunistic trash cleanup at startup so a long-idle
        // install still shrinks accumulated `.trash` even without a new delete.
        cleanupTrash()
    }

    // MARK: - Init / Migration

    private func ensureInitialized() {
        if !FileManager.default.fileExists(atPath: indexURL.path) {
            // P2 (v2.10.13): 首启建库 / legacy 迁移的写入纳入跨进程 storageLock，并在锁内
            // 二次校验 index.json 是否已被并发进程创建，做到幂等——GUI 与 CLI 同时首启时
            // 只有一个进程真正建库，另一个直接跳过，避免 copyItem 目标已存在报错或 index 半写。
            try? storageLock.withLock {
                guard !FileManager.default.fileExists(atPath: indexURL.path) else { return }
                // v2.14.0：画布私有库**绝不能**走 legacy 迁移。那条路径会把 `slots/`（老版本的
                // 扁平槽位目录）整体拷成"默认槽位组"—— 在画布私有库里等于凭空多出一份用户数据副本。
                if role == .canvasPrivate {
                    try? createCanvasPrivateIndex()
                    return
                }
                migrateLegacySlotsOrCreateDefault()
            }
            return
        }
        // v2.14.0：画布私有库天生就是 schema 2，也没有"当前页 / 当前组"这种面向用户的游标，
        // v2.4 迁移与页面级修复对它都是空转（而且每次启动都会判定 changed=true 白写一次索引）。
        if role == .canvasPrivate { return }
        // v2.4 migration: upgrade existing index to schemaVersion 2
        migrateToV2SchemaIfNeeded()
    }

    /// 画布私有库的初始索引（v2.14.0）。
    ///
    /// 只有一个**宿主页面**、零个组：组等于画布项目，按需由 `ensureReservedGroup` 创建。
    /// 宿主页面纯粹是为了满足 `SpecialSlot.pageId` 非空这个字段约束 —— 它永远不会被任何 UI 渲染，
    /// 因为槽位库的页面列表来自主索引，而这里是另一个索引文件。
    private func createCanvasPrivateIndex() throws {
        let page = SlotPage(id: SpecialSlotStorage.canvasPrivatePageId,
                            name: "画布私有内容",
                            order: 0,
                            createdAt: Date(),
                            updatedAt: Date())
        let index = SpecialSlotIndex(
            schemaVersion: 2,
            version: 4,
            currentPageId: SpecialSlotStorage.canvasPrivatePageId,
            pages: [page],
            currentSpecialSlotId: "",
            specialSlots: [],
            settings: .default
        )
        try saveIndex(index)
    }

    /// v2.4 migration: add Page layer on top of existing SpecialSlots.
    /// Safe to call repeatedly — checks schemaVersion before migrating.
    private func migrateToV2SchemaIfNeeded() {
        // Fast pre-check outside the lock (common already-migrated path avoids lock churn).
        if loadIndex().schemaVersion >= 2 {
            repairPageScopedSlotGroupsIfNeeded()
            return
        }

        // P2-12 (v2.10.8): run the migration read→transform→save atomically under the
        // cross-process lock. ensureInitialized()/migrate runs on EVERY CLI invocation
        // and GUI launch, so two processes racing on a not-yet-migrated index could both
        // migrate and clobber each other (lost update / duplicate default page). Re-load
        // and re-check the schema version under the lock so only the first writer migrates.
        //
        // P1-2 (v2.10.16): 与 repairPageScopedSlotGroupsIfNeeded 同理，此处也在 init 路径上。
        // 之前用默认 5s 超时，CLI 持锁时 GUI 启动仍可卡最多 5s。改为短超时（0.5s）：超时即跳过本次
        // 迁移，迁移逻辑幂等且下次任一命令启动会再次尝试，不会丢数据也不会阻塞启动。
        try? storageLock.withLock(timeout: 0.5) {
        let index = loadIndex()

        // Already v2.4+ format — another process migrated while we waited for the lock.
        if index.schemaVersion >= 2 {
            // P2-6 (v2.10.9): the fast pre-check path (schema>=2) runs the page-scoped
            // group repair; this in-lock recheck branch returned early WITHOUT it, so a
            // process that lost the migration race skipped repair entirely. repair is
            // idempotent, so run it here too before returning.
            repairPageScopedSlotGroupsIfNeeded()
            return
        }

        // Safety: if the index is empty/corrupt (e.g. from a failed decode fallback),
        // don't proceed — the original file is still on disk, try to back it up.
        if index.specialSlots.isEmpty && index.schemaVersion < 2 {
            NSLog("[ClipSlots] v2.4 migration: index has no slots (schemaVersion=\(index.schemaVersion)), possible decode error. Backing up and creating clean slate.")
            let backupDir = baseDir
                .deletingLastPathComponent()
                .appendingPathComponent("special_slots_backup_v2_corrupt", isDirectory: true)
            try? FileManager.default.removeItem(at: backupDir)
            try? FileManager.default.copyItem(at: baseDir, to: backupDir)
            NSLog("[ClipSlots] v2.4 migration: corrupt index backed up")
            try? createDefaultIndex()
            return
        }

        NSLog("[ClipSlots] Starting v2.4 schema migration (schemaVersion \(index.schemaVersion) → 2, slots=\(index.specialSlots.count))")

        // 1. Backup entire special_slots directory
        let backupDir = baseDir
            .deletingLastPathComponent()
            .appendingPathComponent("special_slots_backup_v2", isDirectory: true)
        do {
            if FileManager.default.fileExists(atPath: backupDir.path) {
                try? FileManager.default.removeItem(at: backupDir)
            }
            try FileManager.default.copyItem(at: baseDir, to: backupDir)
            NSLog("[ClipSlots] v2.4 migration: backup created")
        } catch {
            NSLog("[ClipSlots] v2.4 migration: backup failed \(ApplicationDiagnostics.error(error)), aborting")
            return
        }

        // 2. Create default page
        let defaultPage = SlotPage(
            id: "default_page",
            name: "默认页面",
            order: 0,
            createdAt: Date(),
            updatedAt: Date()
        )

        // 3. Assign all existing SpecialSlots to default page
        var updatedSlots = index.specialSlots
        for i in 0..<updatedSlots.count {
            updatedSlots[i].pageId = "default_page"
            updatedSlots[i].order = i
        }

        // 4. Build upgraded index
        var upgraded = index
        upgraded.schemaVersion = 2
        upgraded.version = 4
        upgraded.currentPageId = "default_page"
        upgraded.pages = [defaultPage]
        upgraded.specialSlots = updatedSlots

        // 5. Save
        do {
            try saveIndex(upgraded)
            NSLog("[ClipSlots] v2.4 migration complete: \(updatedSlots.count) slot groups → 默认页面")
        } catch {
            NSLog("[ClipSlots] v2.4 migration save failed: \(ApplicationDiagnostics.error(error))")
        }
        } // end storageLock.withLock (P2-12)
    }

    /// v2.4.1 Repair: ensure page-scoped slot group consistency.
    ///
    /// v2.9.41 (Problem B): this repair now runs INSIDE the cross-process lock and
    /// re-loads the index under that lock. Previously it read the index outside any
    /// lock (during storage init, which happens on EVERY CLI invocation) and then
    /// wrote back if it found an inconsistency. Because a parallel `create-group` /
    /// `write` could hold the lock and mutate the index between this read and write,
    /// the unlocked repair could clobber a concurrent write (a lost update) — which
    /// itself MANUFACTURED the very inconsistencies (dangling currentSpecialSlotId,
    /// missing groups) that caused a "repair event" to fire on the next command
    /// (e.g. delete-page). Reading + deciding + writing atomically under the lock
    /// removes that self-inflicted inconsistency source. If the lock is momentarily
    /// busy we simply skip repair this run (try?) — a later command repairs it.
    private func repairPageScopedSlotGroupsIfNeeded() {
        // P1-2 (v2.10.16): 此修复位于 init()/ensureInitialized() 路径，随每次 CLI 调用与 GUI 启动执行，
        // 且是所有已迁移用户（schema>=2）的公共快路径。之前用默认 5s 超时的 withLock，当 CLI 正持锁时
        // GUI 启动仍会在此阻塞最多 5s，正是 ST-1 (v2.10.15) 想根除的「启动卡死」。ST-1 只给
        // repairDefaultsIfNeeded 加了 0.5s 超时，却漏掉了 init 路径上更早的本修复与 v2 迁移。
        // 统一改为短超时（0.5s），超时即跳过本次修复——修复是幂等的，交由后续任一命令再修复。
        try? storageLock.withLock(timeout: 0.5) {
            var modified = loadIndex()
            var changed = false

        // 1. Ensure pages array is non-empty
        if modified.pages.isEmpty {
            let defaultPage = SlotPage(
                id: "default_page",
                name: "默认页面",
                order: 0,
                createdAt: Date(),
                updatedAt: Date()
            )
            modified.pages = [defaultPage]
            modified.currentPageId = "default_page"
            changed = true
        }

        let validPageIds = Set(modified.pages.map { $0.id })

        // 2. Ensure currentPageId is valid
        if modified.currentPageId.isEmpty || !validPageIds.contains(modified.currentPageId) {
            modified.currentPageId = modified.pages.first?.id ?? "default_page"
            changed = true
        }

        // 3. Fix slot groups with invalid or missing pageId
        for i in 0..<modified.specialSlots.count {
            let pageId = modified.specialSlots[i].pageId
            if pageId.isEmpty || !validPageIds.contains(pageId) {
                modified.specialSlots[i].pageId = modified.currentPageId
                changed = true
            }
        }

        // 3b. (v2.9.41) Back-fill `order` for legacy data. Pre-order groups decode
        // with order == 0, so a page full of legacy groups has duplicate orders and
        // no stable sort key. When a page's group orders are not all-distinct we
        // renumber them 0..n-1 IN THEIR CURRENT ARRAY ORDER (the historical insert
        // order), giving concurrent create-group a clean, gap-free base to insert
        // into. Pages whose orders are already distinct are left untouched.
        for pageId in validPageIds {
            let idxs = modified.specialSlots.indices.filter { modified.specialSlots[$0].pageId == pageId }
            guard idxs.count > 1 else { continue }
            let orders = idxs.map { modified.specialSlots[$0].order }
            if Set(orders).count != orders.count {
                for (newOrder, i) in idxs.enumerated() where modified.specialSlots[i].order != newOrder {
                    modified.specialSlots[i].order = newOrder
                    changed = true
                }
            }
        }

        // 4. (removed in v2.9.33) Previously this step lazily back-filled a
        // "默认槽位组" for any page that had none. That lazy backfill has been
        // removed to avoid two competing code paths: `createPage` now creates
        // the default group synchronously, so pages are never left empty at
        // creation time. Keeping the lazy repair as well caused unpredictable
        // timing (a page could momentarily appear empty between operations).

        // 5. Fix currentSpecialSlotId if it doesn't belong to current page
        let currentPageGroups = modified.specialSlots.filter { $0.pageId == modified.currentPageId }
        if !currentPageGroups.contains(where: { $0.id == modified.currentSpecialSlotId }) {
            let fallback = currentPageGroups.sorted { $0.order != $1.order ? $0.order < $1.order : $0.id < $1.id }.first
            modified.currentSpecialSlotId = fallback?.id ?? modified.specialSlots.first?.id ?? "default"
            changed = true
        }

        // 6. Fix selectedSpecialSlotId / activeHotkeySpecialSlotId
        if let selectedId = modified.selectedSpecialSlotId,
           !currentPageGroups.contains(where: { $0.id == selectedId }) {
            modified.selectedSpecialSlotId = modified.currentSpecialSlotId
            changed = true
        }
        if let activeId = modified.activeHotkeySpecialSlotId,
           !currentPageGroups.contains(where: { $0.id == activeId }) {
            modified.activeHotkeySpecialSlotId = modified.currentSpecialSlotId
            changed = true
        }

            if changed {
                try? saveIndex(modified)
                NSLog("[ClipSlots] v2.4.1 repair: fixed page-scoped slot group inconsistencies")
            }
        }
    }

    private func migrateLegacySlotsOrCreateDefault() {
        let legacyDir = ClipSlotsPaths.slots

        if FileManager.default.fileExists(atPath: legacyDir.path) {
            NSLog("[ClipSlots] Migrating legacy slots to default special slot")
            do {
                try migrateLegacySlots(from: legacyDir)
            } catch {
                NSLog("[ClipSlots] Migration failed: \(ApplicationDiagnostics.error(error)). Creating default index.")
                try? createDefaultIndex()
            }
        } else {
            try? createDefaultIndex()
        }
    }

    private func migrateLegacySlots(from legacyDir: URL) throws {
        let defaultDir = specialSlotDirectory(for: "default")

        if !FileManager.default.fileExists(atPath: defaultDir.path) {
            try FileManager.default.copyItem(at: legacyDir, to: defaultDir)
            NSLog("[ClipSlots] Copied legacy slots to special_slots/default")
        }

        try createDefaultIndex()

        // Write migration marker
        let marker = baseDir.appendingPathComponent(".migration_v2_done")
        try? "done".write(to: marker, atomically: true, encoding: .utf8)
        NSLog("[ClipSlots] Migration complete")
    }

    private func createDefaultIndex() throws {
        let defaultPage = SlotPage(
            id: "default_page",
            name: "默认页面",
            order: 0,
            createdAt: Date(),
            updatedAt: Date()
        )

        let defaultSlot = SpecialSlot(
            id: "default",
            name: "默认槽位组",
            icon: "folder",
            colorHex: nil,
            sourceType: .migratedDefault,
            sourcePath: nil,
            pageId: "default_page",
            order: 0,
            createdAt: Date(),
            updatedAt: Date()
        )

        let index = SpecialSlotIndex(
            schemaVersion: 2,
            version: 4,
            currentPageId: "default_page",
            pages: [defaultPage],
            currentSpecialSlotId: "default",
            specialSlots: [defaultSlot],
            settings: .default
        )

        try saveIndex(index)

        // Ensure default directory exists
        let defaultDir = specialSlotDirectory(for: "default")
        try? FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)
    }

    /// F7 (契约5): ensure default page ("default_page") and default group ("default")
    /// exist; recreate whichever is missing. Idempotent, runs inside the cross-process
    /// storage lock. Records human-readable actions in `lastRepairActions` so the CLI
    /// can surface `repaired` / `repair_actions` on its responses.
    private func repairDefaultsIfNeeded() {
        do {
            // ST-1 (v2.10.15): init() calls this synchronously on the launching
            // thread (the main thread for the GUI). It previously used the default
            // 5s blocking lock timeout, so if the CLI held storageLock during a slow
            // import, GUI launch stalled for the full ~5s. Fix (least invasive, keeps
            // lastRepairActions semantics): stay SYNCHRONOUS — so the CLI still repairs
            // before its command runs and reports `repaired`/`repair_actions` — but
            // acquire the lock with a SHORT timeout instead of blocking 5s. On lock
            // contention the acquisition throws quickly and we fall back gracefully
            // (leave lastRepairActions empty; a later command performs the idempotent
            // repair), so the GUI never blocks on launch.
            try storageLock.withLock(timeout: 0.5) {
                var index = loadIndex()
                // Skip repair for the empty/corrupt fallback index (schemaVersion 0):
                // ensureInitialized()/migration owns that path; repairing here could
                // clobber a corrupt-but-recoverable file.
                guard index.schemaVersion >= 2 else { return }
                var actions: [String] = []
                var changed = false

                let hasDefaultPage = index.pages.contains { $0.id == "default_page" }
                if !hasDefaultPage {
                    let page = SlotPage(id: "default_page", name: "默认页面",
                                        order: (index.pages.map { $0.order }.max() ?? -1) + 1,
                                        createdAt: Date(), updatedAt: Date())
                    index.pages.append(page)
                    if index.currentPageId.isEmpty { index.currentPageId = "default_page" }
                    actions.append("recreated_default_page")
                    changed = true
                }

                if let gi = index.specialSlots.firstIndex(where: { $0.id == "default" }) {
                    // orphan reassign: default group points to a missing page
                    if !index.pages.contains(where: { $0.id == index.specialSlots[gi].pageId }) {
                        index.specialSlots[gi].pageId = "default_page"
                        index.specialSlots[gi].updatedAt = Date()
                        actions.append("reassigned_orphan_default_group")
                        changed = true
                    }
                } else {
                    let existingInPage = index.specialSlots.filter { $0.pageId == "default_page" }
                    let slot = SpecialSlot(id: "default", name: "默认槽位组", icon: "folder",
                                           colorHex: nil, sourceType: .migratedDefault, sourcePath: nil,
                                           pageId: "default_page",
                                           order: (existingInPage.map { $0.order }.max() ?? -1) + 1,
                                           createdAt: Date(), updatedAt: Date())
                    index.specialSlots.append(slot)
                    if index.currentSpecialSlotId.isEmpty { index.currentSpecialSlotId = "default" }
                    actions.append("recreated_default_group")
                    changed = true
                    let dir = specialSlotDirectory(for: "default")
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                }

                if changed { try saveIndex(index) }
                self.lastRepairActions = actions
            }
        } catch {
            // lock contention etc: leave lastRepairActions empty (no repair reported)
        }
    }

    // MARK: - Index Operations

    public func loadIndex() -> SpecialSlotIndex {
        queue.sync { loadIndexOnQueue() }
    }

    /// P1 (v2.10.51): 无锁内部版——**必须已在 `queue` 上执行**（由 `loadIndex()` 或其它
    /// `queue.sync`/`queue.async` 闭包调用），内部绝不再 `queue.sync`，杜绝 v2.10.40 式重入死锁。
    /// 抽出此版本的目的：让「已持有 queue」的路径（saveIndexOnQueue 的 schema 重读、未来的 repair
    /// 逻辑）能复用同一份读逻辑而不二次进队列。索引读/写现全部收敛到 `queue` 串行执行，
    /// 消除「load 走 queue、save 不走 queue」的队列不一致 data race。
    private func loadIndexOnQueue() -> SpecialSlotIndex {
        let before = indexFingerprint()
        if let before, let cachedIndex, cachedIndex.fingerprint == before {
            lastLoadDecodeFailed = false
            return cachedIndex.index
        }
        cachedIndex = nil
        do {
                let data = try Data(contentsOf: indexURL)
                let decoded = try decoder.decode(SpecialSlotIndex.self, from: data)
                if let before, indexFingerprint() == before {
                    cachedIndex = (before, decoded)
                }
                // P1-4 (v2.10.9): clean successful decode clears the poison flag.
                lastLoadDecodeFailed = false
                return decoded
            } catch {
                // NOTE (round 1 data-loss fix): loadIndex() intentionally does NOT throw.
                // It is called in ~30 places and converting it to `throws` is out of scope
                // for round 1. The risk is that this empty fallback index, once returned,
                // will be persisted by the next `saveIndex` mutation and permanently
                // overwrite the real index.json (losing all groups/pages).
                //
                // Mitigation: if the index file physically exists on disk, this is a real
                // corruption (not a first-run missing file). Before returning the empty
                // fallback, copy the corrupt bytes to a single stable backup so the user's
                // original data can be recovered even after a later save clobbers index.json.
                if FileManager.default.fileExists(atPath: indexURL.path) {
                    // P1-4 (v2.10.9): a physically-present index.json that fails to
                    // decode is a genuine corruption — poison saveIndex so the empty
                    // fallback (or a slot appended to it) cannot overwrite real data.
                    lastLoadDecodeFailed = true
                    let backupURL = indexURL.deletingLastPathComponent()
                        .appendingPathComponent("index.json.corrupt.bak")
                    do {
                        // Overwrite the single backup if it already exists — loadIndex is
                        // called many times, so we must NOT create timestamped duplicates.
                        if FileManager.default.fileExists(atPath: backupURL.path) {
                            try FileManager.default.removeItem(at: backupURL)
                        }
                        try FileManager.default.copyItem(at: indexURL, to: backupURL)
                        NSLog("[ClipSlots] ERROR: index.json failed to decode (\(ApplicationDiagnostics.error(error))). The corrupt file was backed up.")
                    } catch {
                        NSLog("[ClipSlots] ERROR: index.json failed to decode AND the backup "
                            + "to index.json.corrupt.bak failed: \(ApplicationDiagnostics.error(error)). Falling back to empty index.")
                    }
                } else {
                    // File missing = normal first run. Just fall back quietly, no scary log.
                    NSLog("[ClipSlots] index.json not found — treating as first run, creating empty index.")
                }
                // Return a minimal index with schemaVersion=0 so migration is forced.
                // This fallback has NO slots — if saved it would create a clean slate,
                // so the migration code must detect and back up the original file first.
                return SpecialSlotIndex(
                    schemaVersion: 0,
                    version: 1,
                    currentPageId: "",
                    pages: [],
                    currentSpecialSlotId: "default",
                    specialSlots: [],
                    settings: .default
                )
            }
    }

    public func saveIndex(_ index: SpecialSlotIndex) throws {
        // P1 (v2.10.51): 收编到与 loadIndex 相同的串行 `queue`，使索引的读与写全程串行化，
        // 消除「load 走 queue、save 不走 queue」的队列不一致 data race（schema 重读也一并纳入队列）。
        // 实际逻辑放在无锁内部版 saveIndexOnQueue()——任何「已持有 queue」的路径（未来的 repair 逻辑等）
        // 必须调用 saveIndexOnQueue() 而非本方法，否则会二次 queue.sync 触发 v2.10.40 式重入死锁。
        try queue.sync { try saveIndexOnQueue(index) }
    }

    /// P1 (v2.10.51): saveIndex 的无锁内部版——**必须已在 `queue` 上执行**，内部绝不再 `queue.sync`
    /// （否则重入死锁）。把原先在队列外裸执行的「schema 重读 + 原子写盘」整段纳入队列串行区间，
    /// 保证与 `loadIndexOnQueue()` 互斥，读到的现有索引不会是并发写的中间态。
    private func saveIndexOnQueue(_ index: SpecialSlotIndex) throws {
        // All mutation/repair paths invalidate before writing, including failed writes.
        cachedIndex = nil
        // P0-1: never let the empty decode-failure fallback (schemaVersion 0, no pages
        // and no slots) overwrite an existing real index.json — that would wipe the
        // whole library. All legitimate save paths persist schemaVersion >= 2.
        if index.schemaVersion < 2, index.pages.isEmpty, index.specialSlots.isEmpty,
           FileManager.default.fileExists(atPath: indexURL.path) {
            NSLog("[ClipSlots] ERROR: refusing to overwrite index.json with empty fallback index; preserving existing data")
            throw SpecialSlotStorageError.refusingToOverwriteWithEmptyIndex
        }
        // P1-4 (v2.10.9): the P0-1 guard above only catches a COMPLETELY empty
        // fallback. loadIndex() returns a schemaVersion=0 fallback on ANY decode
        // failure; a write path that appended one slot to it would slip past the
        // "empty" check and PERMANENTLY overwrite the real (schema>=2) library.
        // Refuse a schema<2 save over an existing index when EITHER the last load
        // hit a decode failure (poison flag), OR the on-disk index is already
        // schema>=2 (a schema downgrade can only be the corrupt fallback).
        if index.schemaVersion < 2, FileManager.default.fileExists(atPath: indexURL.path) {
            if lastLoadDecodeFailed {
                NSLog("[ClipSlots] ERROR: refusing to overwrite index.json (last load decode failed); preserving existing data")
                throw SpecialSlotStorageError.refusingToOverwriteWithEmptyIndex
            }
            if let data = try? Data(contentsOf: indexURL),
               let existing = try? decoder.decode(SpecialSlotIndex.self, from: data),
               existing.schemaVersion >= 2 {
                NSLog("[ClipSlots] ERROR: refusing to downgrade index.json from schemaVersion \(existing.schemaVersion) to \(index.schemaVersion); preserving existing data")
                throw SpecialSlotStorageError.refusingToOverwriteWithEmptyIndex
            }
        }
        let data = try encoder.encode(index)
        // ★ v2.10.91 (perf 第五轮): 写前比对 —— 编码结果与磁盘上现有字节完全一致就跳过这次写盘。
        //
        // 为什么需要：`index.json` 是被 FSEvents 监听的目录里**写得最频繁的非隐藏文件**，而它的多个
        // 写入者是「无条件 load→改→save」的结构（updateSelectedSpecialSlot / updateActiveHotkey... /
        // setAuto*Cursor / reset*Cursor / updateSettings / switchToPage …）。只要传入值与磁盘现状相同，
        // 原实现照样 encode + 原子写（临时文件 + rename），于是凭空产生一次 mtime 变化 → 一批 FSEvents
        // → 去抖 → 整棵 ContentView 的全量 reloadAll（实测单次占住主线程 140~180ms）。这类「什么都
        // 没改的保存」在切组/切页/开关设置这些高频路径上大量存在。
        //
        // 语义完全不变：跳过的前提正是「要写的字节与磁盘上已有的字节逐字节相同」，无论写与不写，
        // 之后任何一次 load 读到的都是同一份索引。判定就在 `queue` 串行区间内、且调用方仍持跨进程
        // storageLock，故不存在「比对后被别人改写」的 TOCTOU。JSONEncoder 对同一 Codable 结构的
        // 键序是确定的，因此内容相同必然字节相同；万一编码不稳定，也只是退化成照旧写盘（原行为）。
        // 这与 v2.10.84 给 resetAutoPasteCursor 加的短路、以及 StorageLock.writeHolderPID 的
        // 「PID 已一致就不写」是同一套写前比对思路，只是收敛到了所有索引写入者的唯一收口。
        if let existing = try? Data(contentsOf: indexURL), existing == data {
            if let fingerprint = indexFingerprint() { cachedIndex = (fingerprint, index) }
            return
        }
        try data.write(to: indexURL, options: .atomic)
        if let fingerprint = indexFingerprint() { cachedIndex = (fingerprint, index) }
    }

    /// A-6 (v2.10.31): escape the read-only "poison" dead state WITHOUT a process restart.
    /// When `loadIndex()` hits a genuine decode failure it sets `lastLoadDecodeFailed = true`,
    /// after which every `saveIndex` is refused (`refusingToOverwriteWithEmptyIndex`) to protect
    /// real data. That flag previously had NO in-memory self-heal path, so the GUI stayed frozen
    /// until relaunch. This method — meant to be wired to a user-confirmed "修复 / 从备份恢复"
    /// entry — clears the flag and rebuilds a usable index:
    ///   1) if `index.json.corrupt.bak` decodes cleanly (schema ≥ 2), restore it as the live index;
    ///   2) otherwise drop the corrupt `index.json` and recreate defaults (the corrupt bytes stay
    ///      in `.corrupt.bak` for manual recovery).
    /// Returns a short action string for logging / UI feedback.
    @discardableResult
    public func forceRepair() -> String {
        var action = "none"
        try? storageLock.withLock {
            let backupURL = indexURL.deletingLastPathComponent()
                .appendingPathComponent("index.json.corrupt.bak")

            // P0-1 (v2.10.32): NEVER run the destructive rebuild on a HEALTHY index.
            // Previously forceRepair() fell through to `removeItem(indexURL)` + recreate-default
            // whenever no decodable `.corrupt.bak` existed — but for a healthy library that is the
            // NORMAL case (no corrupt backup ever gets written), so `repair-index` on a perfectly
            // fine install silently deleted the real index and wiped every user page/group while
            // still returning ok:true. Guard: only enter ANY destructive path when the index is
            // ACTUALLY corrupt, i.e. the poison flag is set OR the current on-disk index.json
            // cannot be decoded into a schema>=2 index right now.
            let indexExists = FileManager.default.fileExists(atPath: indexURL.path)
            var indexIsCorrupt = lastLoadDecodeFailed
            if indexExists, !indexIsCorrupt {
                // P1 (v2.10.51): 腐坏判定的读盘+解码收进 `queue` 串行执行——原先在队列外裸用共享
                // `decoder` 与 loadIndexOnQueue/saveIndexOnQueue 并发访问同一 decoder 是真实 data race；
                // 收进队列后既消除共享解码器竞争，读到的也是与索引读写串行一致的磁盘态。
                let decodesCleanly: Bool = queue.sync {
                    if let data = try? Data(contentsOf: indexURL),
                       let decoded = try? decoder.decode(SpecialSlotIndex.self, from: data),
                       decoded.schemaVersion >= 2 {
                        return true
                    }
                    return false
                }
                indexIsCorrupt = !decodesCleanly
            }
            // Healthy index (file present AND decodes cleanly) → refuse to touch anything.
            // A physically-missing index.json is a legitimate first-run/legacy recovery case
            // and is allowed to fall through to the (non-destructive) recreate path below.
            if indexExists, !indexIsCorrupt {
                action = "index_healthy_no_action"
                NSLog("[ClipSlots] P0-1 forceRepair: index is healthy — no action taken")
                return
            }

            // Clear the poison flag first so the writes below are not refused by saveIndex().
            lastLoadDecodeFailed = false
            // 1) Try restoring a valid backup.
            // P1 (v2.10.51): 备份读取/解码/写回整体收进 `queue` 串行——消除共享 decoder/encoder 的并发
            // 访问，并让恢复写入经无锁内部版 saveIndexOnQueue() 与其它索引读写互斥。restored.schemaVersion
            // >= 2，saveIndexOnQueue 的 schema<2 降级护栏不会触发，等价于原子写回。forceRepair 本身在
            // 队列外（仅持 storageLock），故此处 queue.sync 不会重入死锁。
            let restoredFromBackup: Bool = queue.sync {
                guard let data = try? Data(contentsOf: backupURL),
                      let restored = try? decoder.decode(SpecialSlotIndex.self, from: data),
                      restored.schemaVersion >= 2 else { return false }
                do { try saveIndexOnQueue(restored); return true } catch { return false }
            }
            if restoredFromBackup { action = "restored_from_corrupt_backup" }
            // 2) No usable backup → drop the corrupt index and recreate defaults.
            if action == "none" {
                if FileManager.default.fileExists(atPath: indexURL.path) {
                    // Preserve the corrupt file as the single stable backup if none exists yet.
                    if !FileManager.default.fileExists(atPath: backupURL.path) {
                        try? FileManager.default.copyItem(at: indexURL, to: backupURL)
                    }
                    // P0-1 (v2.10.32): additionally keep a timestamped snapshot so a second
                    // (mis)invocation cannot clobber the first backup, preserving every prior
                    // on-disk index state for manual recovery.
                    let stamp = Int(Date().timeIntervalSince1970)
                    let tsBackup = indexURL.deletingLastPathComponent()
                        .appendingPathComponent("index.json.corrupt.\(stamp).bak")
                    if !FileManager.default.fileExists(atPath: tsBackup.path) {
                        try? FileManager.default.copyItem(at: indexURL, to: tsBackup)
                    }
                    try? FileManager.default.removeItem(at: indexURL)
                }
                migrateLegacySlotsOrCreateDefault()
                action = "recreated_default_index"
            }
        }
        // Drop stale in-memory caches so the next read reflects the repaired index.
        NSLog("[ClipSlots] A-6 forceRepair: \(action)")
        return action
    }

    // MARK: - Auto Mode Cursors (v2.10.0)
    // 写/读游标持久化到磁盘 index.json（不用 UserDefaults），所有写入走跨进程写锁，
    // 与其它 index 变更串行化，避免 GUI/CLI 并发覆盖。

    public func autoStoreCursor() -> SpecialSlotCursor? {
        loadIndex().autoStoreCursor
    }

    public func autoPasteCursor() -> SpecialSlotCursor? {
        loadIndex().autoPasteCursor
    }

    public func setAutoStoreCursor(_ cursor: SpecialSlotCursor?) throws {
        try storageLock.withLock {
            var index = loadIndex()
            index.autoStoreCursor = cursor
            try saveIndex(index)
        }
    }

    public func setAutoPasteCursor(_ cursor: SpecialSlotCursor?) throws {
        try storageLock.withLock {
            var index = loadIndex()
            index.autoPasteCursor = cursor
            try saveIndex(index)
        }
    }

    // v2.10.1: 回退历史（深度 1）访问器。
    public func autoStoreCursorPrev() -> SpecialSlotCursor? {
        loadIndex().autoStoreCursorPrev
    }

    public func autoPasteCursorPrev() -> SpecialSlotCursor? {
        loadIndex().autoPasteCursorPrev
    }

    /// 推进写游标：把当前游标压入 prev（供回退），再写入新落点。原子操作。
    public func advanceAutoStoreCursor(to cursor: SpecialSlotCursor?) throws {
        try storageLock.withLock {
            var index = loadIndex()
            index.autoStoreCursorPrev = index.autoStoreCursor
            index.autoStoreCursor = cursor
            try saveIndex(index)
        }
    }

    /// 推进读游标：把当前游标压入 prev（供回退），再写入新落点。原子操作。
    public func advanceAutoPasteCursor(to cursor: SpecialSlotCursor?) throws {
        try storageLock.withLock {
            var index = loadIndex()
            index.autoPasteCursorPrev = index.autoPasteCursor
            index.autoPasteCursor = cursor
            try saveIndex(index)
        }
    }

    /// 回退写游标一步：cursor ← prev，prev ← nil。返回回退后的游标值。
    @discardableResult
    public func goBackAutoStoreCursor() throws -> SpecialSlotCursor? {
        try storageLock.withLock {
            var index = loadIndex()
            // v2.10.3 (P2): with no back-history, do NOT silently reset to the head —
            // that made "回退" destructively jump the cursor to slot 1. No-op instead.
            guard index.autoStoreCursorPrev != nil else { return index.autoStoreCursor }
            index.autoStoreCursor = index.autoStoreCursorPrev
            index.autoStoreCursorPrev = nil
            try saveIndex(index)
            return index.autoStoreCursor
        }
    }

    /// 回退读游标一步：cursor ← prev，prev ← nil。返回回退后的游标值。
    @discardableResult
    public func goBackAutoPasteCursor() throws -> SpecialSlotCursor? {
        try storageLock.withLock {
            var index = loadIndex()
            // v2.10.3 (P2): same guard — no history means no-op, not a reset.
            guard index.autoPasteCursorPrev != nil else { return index.autoPasteCursor }
            index.autoPasteCursor = index.autoPasteCursorPrev
            index.autoPasteCursorPrev = nil
            try saveIndex(index)
            return index.autoPasteCursor
        }
    }

    /// 重置写游标：cursor 与 prev 均清零，下次从第一个有效槽位开始。
    public func resetAutoStoreCursor() throws {
        try storageLock.withLock {
            var index = loadIndex()
            index.autoStoreCursor = nil
            index.autoStoreCursorPrev = nil
            try saveIndex(index)
        }
    }

    /// 重置读游标：cursor 与 prev 均清零，下次从第一个有效槽位开始。
    public func resetAutoPasteCursor() throws {
        try storageLock.withLock {
            var index = loadIndex()
            // PERF-7 (v2.10.84): 游标本来就是空时直接返回，跳过整份 index.json 的重新编码 + 原子写盘。
            //
            // 为什么值得加这道短路：GUI 每次切组/切页都会调用本方法（"游标跟随激活组"，见
            // selectSpecialSlotForPreview / selectAndActivateSpecialSlot），且是在**主线程同步**调用。
            // 而绝大多数切组场景下用户并没有用过自动粘贴，两个游标本就是 nil —— 此时原实现仍会照常
            // encode 整份索引并做一次 atomic write（临时文件 + rename，多次 syscall），纯属无谓的
            // 主线程磁盘写，直接叠加在切组这条最敏感的交互路径上。
            //
            // 语义完全等价：把已经是 nil 的两个游标再置为 nil 是空操作。判断刻意放在
            // storageLock 临界区**内部**，因此不存在「检查后、写入前被其它进程改动」的 TOCTOU——
            // 要么我们看到有游标并照常清空，要么确实无游标可清。
            guard index.autoPasteCursor != nil || index.autoPasteCursorPrev != nil else { return }
            index.autoPasteCursor = nil
            index.autoPasteCursorPrev = nil
            try saveIndex(index)
        }
    }

    // MARK: - Current Special Slot

    public func currentSpecialSlot() throws -> SpecialSlot {
        // Fast path: read outside the lock. If the current id still resolves, no
        // write is needed, so an unlocked read is safe (and avoids lock churn on
        // the hot path).
        let snapshot = loadIndex()
        if let current = snapshot.specialSlots.first(where: { $0.id == snapshot.currentSpecialSlotId }) {
            return current
        }
        // Auto-fix path: the current id points at a missing group. This is a
        // read-modify-write and MUST be atomic. P1-2 (v2.10.8): the whole
        // load→decide→save is now performed INSIDE the cross-process lock and
        // re-loads the index under that lock. Previously the snapshot was read
        // OUTSIDE the lock (only the save was locked, v2.10.6 P2-13), so a parallel
        // create-group / switch / write landing between the unlocked read and the
        // locked write would be clobbered by the stale `fixed` snapshot (a silent
        // lost update). currentSpecialSlot() itself holds no lock, so wrapping the
        // reload here does not re-enter/deadlock.
        var result: SpecialSlot?
        try storageLock.withLock {
            var index = loadIndex()
            // Re-check under the lock: a concurrent writer may have already fixed
            // (or legitimately changed) currentSpecialSlotId while we waited.
            if let current = index.specialSlots.first(where: { $0.id == index.currentSpecialSlotId }) {
                result = current
                return
            }
            index.currentSpecialSlotId = index.specialSlots.first?.id ?? "default"
            try saveIndex(index)
            result = index.specialSlots.first
        }
        guard let fallback = result else {
            throw SpecialSlotError.specialSlotNotFound
        }
        return fallback
    }

    public func switchToSpecialSlot(id: String) throws {
        try storageLock.withLock {
            var index = loadIndex()
            guard let slot = index.specialSlots.first(where: { $0.id == id }) else {
                throw SpecialSlotError.specialSlotNotFound
            }
            // v2.4: also switch to the page that owns this slot group
            index.currentPageId = slot.pageId
            index.currentSpecialSlotId = id
            index.selectedSpecialSlotId = id
            index.activeHotkeySpecialSlotId = id
            try saveIndex(index)
        }
    }

    /// UI navigation commits selection and cursor reset in one transaction.
    /// The caller runs this on its serial write queue, never on the UI thread.
    public func persistNavigation(groupId: String, shouldCommit: () -> Bool = { true },
                                  didCommit: () -> Void = {}) throws -> SpecialSlotIndex? {
        try storageLock.withLock {
            guard shouldCommit() else { return nil }
            var index = loadIndex()
            guard let group = index.specialSlots.first(where: { $0.id == groupId }),
                  index.pages.contains(where: { $0.id == group.pageId }),
                  !Self.isReservedGroupId(groupId) else {
                throw SpecialSlotError.specialSlotNotFound
            }
            index.currentPageId = group.pageId
            index.currentSpecialSlotId = groupId
            index.selectedSpecialSlotId = groupId
            index.activeHotkeySpecialSlotId = groupId
            index.autoPasteCursor = nil
            index.autoPasteCursorPrev = nil
            try saveIndex(index)
            didCommit()
            return index
        }
    }

    // v2.4.1: cycle through slot groups within the current page
    public func switchToAdjacentSpecialSlot(direction: SlotGroupDirection) throws {
        try storageLock.withLock {
            var index = loadIndex()

            let groupsInPage = index.specialSlots
                .filter { $0.pageId == index.currentPageId }
                .sorted { $0.order != $1.order ? $0.order < $1.order : $0.id < $1.id }

            guard !groupsInPage.isEmpty else {
                throw SpecialSlotError.specialSlotNotFound
            }

            let currentId = index.currentSpecialSlotId
            let currentIdx = groupsInPage.firstIndex(where: { $0.id == currentId })

            let targetIdx: Int
            if let currentIdx = currentIdx {
                switch direction {
                case .previous:
                    targetIdx = currentIdx == 0 ? groupsInPage.count - 1 : currentIdx - 1
                case .next:
                    targetIdx = currentIdx >= groupsInPage.count - 1 ? 0 : currentIdx + 1
                }
            } else {
                // Current not in this page — pick first
                targetIdx = 0
            }

            let target = groupsInPage[targetIdx]
            index.currentSpecialSlotId = target.id
            index.selectedSpecialSlotId = target.id
            index.activeHotkeySpecialSlotId = target.id
            try saveIndex(index)
            NSLog("[ClipSlots] switchToAdjacentSpecialSlot direction=\(direction) to=\(target.id)")
        }
    }

    public func updateSelectedSpecialSlot(id: String) {
        // ST-4 (v2.10.15): this previously used `try? storageLock.withLock { ... }`
        // and dropped any lock timeout on the floor — under fast group switching the
        // persist could be silently skipped, so the selected item was lost on restart
        // with no trace. Surface the failure via NSLog (do NOT silently swallow), and
        // let the inner saveIndex error propagate to the same handler.
        do {
            try storageLock.withLock {
                var index = loadIndex()
                guard index.specialSlots.contains(where: { $0.id == id }) else { return }
                index.selectedSpecialSlotId = id
                index.currentSpecialSlotId = id
                try saveIndex(index)
            }
        } catch {
            NSLog("[ClipSlots] updateSelectedSpecialSlot(id=\(id)) failed to persist: \(ApplicationDiagnostics.error(error)). "
                + "Selected slot may not survive restart.")
        }
    }

    public func updateActiveHotkeySpecialSlot(id: String) throws {
        try storageLock.withLock {
            var index = loadIndex()
            guard index.specialSlots.contains(where: { $0.id == id }) else {
                throw SpecialSlotError.specialSlotNotFound
            }
            index.activeHotkeySpecialSlotId = id
            try saveIndex(index)
        }
    }

    // MARK: - CRUD Special Slots

    public func createSpecialSlot(
        name: String,
        pageId: String? = nil,
        sourceType: SpecialSlotSourceType = .manual,
        sourcePath: String? = nil,
        parentGroupId: String? = nil,
        requestedAt: Date = Date()
    ) throws -> SpecialSlot {
        try storageLock.withLock {
            var index = loadIndex()

            // v2.4.1: per-page limit instead of global limit
            let targetPageId = pageId ?? index.currentPageId
            guard index.pages.contains(where: { $0.id == targetPageId }) else { throw PageError.pageNotFound }
            let existingInPage = index.specialSlots.filter { $0.pageId == targetPageId }
            if let parentGroupId {
                guard !lastLoadDecodeFailed, role == .main, !storageLock.isDegraded,
                      !Self.isReservedGroupId(parentGroupId),
                      existingInPage.contains(where: { $0.id == parentGroupId }) else {
                    throw SpecialSlotError.invalidGroupParent
                }
            }

            guard existingInPage.count < index.settings.maxSpecialSlots else {
                throw SpecialSlotError.maxSpecialSlotsReached
            }

            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw SpecialSlotError.invalidSpecialSlotName
            }

            // v2.9.4 (Feature #4): reject a duplicate (trimmed) name WITHIN the same
            // target page (mirrors createPage's duplicate guard). A group name may
            // still repeat across DIFFERENT pages — only same-page collisions fail.
            let finalName = String(trimmed.prefix(30))
            guard !existingInPage.contains(where: { $0.name == finalName }) else {
                throw SpecialSlotError.duplicateName
            }

            // v2.9.41 (Problem A): assign order by REQUEST-RECEIPT time, not by
            // lock-acquisition (write-completion) time. Parallel `create-group`
            // processes serialize on the cross-process lock in a non-deterministic
            // order, so a blind `maxOrder + 1` append records "who won the lock"
            // rather than "who was invoked first". Instead we place the new group
            // BEFORE any existing group that was requested strictly later than us
            // (only siblings that also carry a `requestedAt` participate — legacy
            // groups without one are never reordered), then shift the trailing
            // orders up by one. This keeps issue order stable regardless of the
            // lock race, without renumbering / disturbing pre-existing groups.
            let laterOrders = existingInPage
                .compactMap { g -> Int? in
                    guard let r = g.requestedAt, r > requestedAt else { return nil }
                    return g.order
                }
            let insertOrder: Int
            if let minLater = laterOrders.min() {
                insertOrder = minLater
                for i in index.specialSlots.indices
                where index.specialSlots[i].pageId == targetPageId
                    && index.specialSlots[i].order >= insertOrder {
                    index.specialSlots[i].order += 1
                }
            } else {
                let maxOrder = existingInPage.map { $0.order }.max() ?? (-1)
                insertOrder = maxOrder + 1
            }

            let slot = SpecialSlot(
                id: "special_\(UUID().uuidString)",
                name: finalName,
                icon: "folder",
                colorHex: nil,
                sourceType: sourceType,
                sourcePath: sourcePath,
                pageId: targetPageId,
                parentGroupId: parentGroupId,
                order: insertOrder,
                requestedAt: requestedAt,
                createdAt: Date(),
                updatedAt: Date()
            )

            let dir = specialSlotDirectory(for: slot.id)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            index.specialSlots.append(slot)
            try saveIndex(index)

            return slot
        }
    }

    /// Moves the whole branch without moving, copying or renaming any slot files.
    @discardableResult
    public func moveSpecialSlot(id: String, parentGroupId: String?) throws -> SpecialSlot {
        guard role == .main, !Self.isReservedGroupId(id) else { throw SpecialSlotError.invalidGroupId }
        return try storageLock.withLock {
            var index = loadIndex()
            guard !lastLoadDecodeFailed, !storageLock.isDegraded else { throw SpecialSlotError.indexCorrupted }
            guard let position = index.specialSlots.firstIndex(where: { $0.id == id }) else {
                throw SpecialSlotError.specialSlotNotFound
            }
            let targetPage = index.specialSlots[position].pageId
            var ancestor = parentGroupId
            var visited: Set<String> = [id]
            while let candidate = ancestor {
                guard visited.insert(candidate).inserted, !Self.isReservedGroupId(candidate),
                      let group = index.specialSlots.first(where: { $0.id == candidate && $0.pageId == targetPage }) else {
                    throw SpecialSlotError.invalidGroupParent
                }
                ancestor = group.parentGroupId
            }
            guard index.specialSlots[position].parentGroupId != parentGroupId else {
                return index.specialSlots[position]
            }
            index.specialSlots[position].parentGroupId = parentGroupId
            index.specialSlots[position].updatedAt = Date()
            try saveIndex(index)
            return index.specialSlots[position]
        }
    }

    /// 保证「未入库」保留组存在，并返回它（v2.11.8 二轮）。
    ///
    /// v2.13.0 起它只是 `ensureReservedGroup` 的一个调用点：默认画布项目的私有组就是未入库
    /// （见 `CanvasProject.privateGroupId`）。
    @discardableResult
    public func ensureUnfiledGroup() throws -> SpecialSlot {
        try ensureReservedGroup(id: SpecialSlotStorage.unfiledGroupId,
                                name: SpecialSlotStorage.unfiledGroupName)
    }

    /// 保证某个**画布私有组**存在，并返回它。
    ///
    /// 刻意**不走** `createSpecialSlot`：那条路径带着每页组数上限、同页重名校验、按 `requestedAt`
    /// 插序等一整套面向用户的规则，而画布私有组既不占用户的组配额（它压根不在槽位库里），也不该
    /// 因为「这一页组满了」而创建失败 —— 那会让「新建节点」这个基本操作直接不可用。
    ///
    /// 幂等：已存在就直接返回，不动 index。
    ///
    /// - Throws:
    ///   - `invalidGroupId`：id 不是画布私有组 id。这不是代码洁癖 —— 这条路径绕开了所有面向用户的
    ///     组规则，一旦能拿它创建普通组，就等于开了一个"绕过每页组数上限"的后门。
    ///   - `invalidGroupId`：在**主存储**（`.main`）上调用。★ v2.14.0 的核心不变量：画布私有组
    ///     只能存在于 `canvas/private_slots`。这个 guard 就是防止老代码（或未来某个手滑的调用）
    ///     又往用户的槽位库索引里插一个「未入库」组 —— 那正是用户反馈的 bug。
    @discardableResult
    public func ensureReservedGroup(id: String, name: String, icon: String = "tray") throws -> SpecialSlot {
        guard SpecialSlotStorage.isReservedGroupId(id) else {
            throw SpecialSlotError.invalidGroupId
        }
        guard role == .canvasPrivate else {
            NSLog("[ClipSlots] ensureReservedGroup(\(id)) 被拒绝：画布私有组只能建在画布私有库里，不能进槽位库索引")
            throw SpecialSlotError.invalidGroupId
        }
        return try storageLock.withLock {
            var index = loadIndex()
            if let existing = index.specialSlots.first(where: { $0.id == id }) {
                return existing
            }

            // 挂在私有库的宿主页面下。`pageId` 不能为空（空 pageId 会让"按页面聚合"的 filter 把它
            // 归到一个不存在的页，之后想清理都找不到），而私有库里本来就只有这一个页面。
            let hostPageId = index.pages.sorted { $0.order < $1.order }.first?.id
                ?? SpecialSlotStorage.canvasPrivatePageId
            let group = SpecialSlot(
                id: id,
                name: name,
                icon: icon,
                colorHex: nil,
                sourceType: .manual,
                sourcePath: nil,
                pageId: hostPageId,
                order: 9_000,
                requestedAt: Date(),
                createdAt: Date(),
                updatedAt: Date()
            )

            let dir = specialSlotDirectory(for: group.id)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            // 宿主页面缺失（比如 index 是 v2.13 迁移过来的半成品）时补出来，否则这个组会挂在一个
            // 不存在的页面上。
            if !index.pages.contains(where: { $0.id == hostPageId }) {
                index.pages.append(SlotPage(id: hostPageId, name: "画布私有内容", order: 0,
                                            createdAt: Date(), updatedAt: Date()))
            }
            index.specialSlots.append(group)
            try saveIndex(index)
            NSLog("[ClipSlots] ensureReservedGroup: created \(id) in canvas private store")
            return group
        }
    }

    /// 删掉一个**画布项目私有组**（删项目时用，v2.13.0）。
    ///
    /// 为什么不复用 `deleteSpecialSlot`：那条路径明确拒绝所有保留组（防的是 CLI 手敲 id 把用户的
    /// 画布暂存区删了），而且带着"不能删本页最后一个组"这类面向用户的规则 —— 私有组对用户不可见，
    /// 那条规则在这里毫无意义，却会让"删项目"在某些页面上直接失败。
    ///
    /// 三条硬约束：
    /// - **只接受 `canvasGroupPrefix` 开头的 id**。默认项目的 `__unfiled__` 需要保留组身份，
    ///   由项目删除事务清空，而不是通过此 API 删除。
    /// - 目录走 `.trash` 软删除，与删组同一套语义（30 天可恢复）。
    /// - 搬移失败回滚，落盘成功后才驱逐缓存和通知。
    public func deleteCanvasPrivateGroup(id: String) throws {
        guard id.hasPrefix(SpecialSlotStorage.canvasGroupPrefix) else {
            throw SpecialSlotError.defaultGroupProtected
        }
        slotStorage(for: id).finishPendingWritesBeforeMovingDirectory()
        try withCanvasProjectPrivateGroupDeletion(id: id) { _ in }
    }

    public struct CanvasPrivateGroupDeletionFailure: Error, LocalizedError {
        public let message: String
        public let recoveryPaths: [URL]
        public let rollbackErrors: [String]
        public var errorDescription: String? { message }
    }

    /// Internal project transaction hook. The caller must drain manifest IO before
    /// acquiring StorageLock. Nothing fallible may follow a successful commit closure.
    func withCanvasProjectPrivateGroupDeletion<T>(id: String, projectTrashID: UUID? = nil,
                                                   commit: ([URL]) throws -> T) throws -> T {
        guard SpecialSlotStorage.isReservedGroupId(id), !id.contains("/"), !id.contains("\\") else {
            throw SpecialSlotError.invalidGroupId
        }
        guard role == .canvasPrivate else { throw SpecialSlotError.invalidGroupId }
        return try storageLock.withLock {
            guard !storageLock.isDegraded else { throw AgentCanvasError.busy }
            let before = loadIndex()
            guard !lastLoadDecodeFailed, before.schemaVersion >= 2 else { throw AgentCanvasError.unavailable }
            var index = before
            let keepGroup = id == Self.unfiledGroupId
            if keepGroup {
                if let idx = index.specialSlots.firstIndex(where: { $0.id == id }) {
                    index.specialSlots[idx].updatedAt = Date()
                }
            } else {
                index.specialSlots.removeAll { $0.id == id }
            }
            if index.autoStoreCursor?.groupId == id { index.autoStoreCursor = nil }
            if index.autoStoreCursorPrev?.groupId == id { index.autoStoreCursorPrev = nil }
            if index.autoPasteCursor?.groupId == id { index.autoPasteCursor = nil }
            if index.autoPasteCursorPrev?.groupId == id { index.autoPasteCursorPrev = nil }
            let fm = FileManager.default
            let dir = specialSlotDirectory(for: id)
            var trashDir = baseDir.appendingPathComponent(".trash")
            if let projectTrashID {
                // Project archives are paired with a graph and managed by its Trash.
                // Generic slot backup cleanup skips these hidden directories.
                trashDir.appendPathComponent(".project-" + projectTrashID.uuidString, isDirectory: true)
            }
            let stashDir = canvasUndoStashDirectory(forGroup: id)
            var moved: [(live: URL, trash: URL)] = []
            var createdEmptyGroup = false
            var savedIndex = false
            do {
                for (source, prefix) in [(dir, keepGroup ? "group_cleared" : "deleted"), (stashDir, "undo_stash")] {
                    guard fm.fileExists(atPath: source.path) else { continue }
                    try fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
                    var timestamp = Date().timeIntervalSince1970
                    func target() -> URL {
                        trashDir.appendingPathComponent("\(prefix)_\(id)_\(String(format: "%.3f", timestamp))")
                    }
                    while fm.fileExists(atPath: target().path) { timestamp += 0.001 }
                    let destination = target()
                    try fm.moveItem(at: source, to: destination)
                    moved.append((source, destination))
                }
                if keepGroup, before.specialSlots.contains(where: { $0.id == id }) {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    createdEmptyGroup = true
                }
                if index.specialSlots != before.specialSlots
                    || index.autoStoreCursor != before.autoStoreCursor
                    || index.autoStoreCursorPrev != before.autoStoreCursorPrev
                    || index.autoPasteCursor != before.autoPasteCursor
                    || index.autoPasteCursorPrev != before.autoPasteCursorPrev {
                    try saveIndex(index)
                    savedIndex = true
                }
                let result = try commit(moved.map(\.trash))
                evictStorageCacheAndNotifyGroupDeletion(groupId: id)
                NSLog("[ClipSlots] deleteCanvasPrivateGroup: \(id) 已移入 .trash")
                return result
            } catch {
                var rollbackErrors: [String] = []
                if savedIndex {
                    do { try saveIndex(before) }
                    catch { rollbackErrors.append(error.localizedDescription) }
                }
                if createdEmptyGroup {
                    do { try fm.removeItem(at: dir) }
                    catch { rollbackErrors.append(error.localizedDescription) }
                }
                for item in moved.reversed() {
                    do { try fm.moveItem(at: item.trash, to: item.live) }
                    catch { rollbackErrors.append(error.localizedDescription) }
                }
                if projectTrashID != nil { _ = rmdir(trashDir.path) }
                throw CanvasPrivateGroupDeletionFailure(message: error.localizedDescription,
                    recoveryPaths: rollbackErrors.isEmpty ? [] : moved.map(\.trash) + [indexURL],
                    rollbackErrors: rollbackErrors)
            }
        }
    }

    // MARK: - 画布撤销暂存区（v2.14.0）

    /// 画布撤销暂存区的根目录：`<画布私有库>/.canvas_undo/<groupId>/<slot>/`。
    ///
    /// ## 它解决什么
    ///
    /// 用户要的是「在画布中删除节点，内容就该跟着消失」。v2.13.0 用的是"声明式清扫 + 撤销栈豁免"：
    /// 被撤销栈引用的内容留在原地不清 —— 于是用户删了 24 个节点，侧栏里 24 条内容一条不少（他的
    /// 录屏就是这个），只有重启后才被清掉。撤销安全是对的，表现是错的。
    ///
    /// v2.14.0 换成**搬走而不是留下**：删节点时把那个槽位目录整体 `moveItem` 进暂存区。
    ///
    ///   - 用户视角：内容立刻从列表里消失（槽位目录不在了，`get` 读到空）。
    ///   - 撤销视角：Cmd+Z 把目录原样搬回来，**字节级无损** —— 附件外置文件、Label、手动缩略图
    ///     全都在那个目录里，所以不存在"恢复出一个附件指向已被删文件的残废内容"这种问题。
    ///     这也是为什么用目录搬移而不是"把 SlotContent 快照进内存"。
    ///   - 崩溃视角：暂存区在磁盘上，进程挂了也不会丢；下次启动 `purgeCanvasUndoStash()` 把它整体
    ///     移进 `.trash`（30 天可恢复），因为画布撤销栈是内存态，重启后谁也撤不回来了。
    private func canvasUndoStashDirectory(forGroup groupId: String) -> URL {
        baseDir.appendingPathComponent(".canvas_undo", isDirectory: true)
            .appendingPathComponent(groupId, isDirectory: true)
    }

    /// 把一个槽位的内容搬进撤销暂存区（v2.14.0）。
    ///
    /// - Returns: 真的搬走了内容返回 `true`；槽位本来就没内容（目录不存在）返回 `false`。
    @discardableResult
    public func stashSlotForCanvasUndo(_ slot: Int, in groupId: String) -> Bool {
        guard role == .canvasPrivate, SpecialSlotStorage.isReservedGroupId(groupId) else { return false }
        let fm = FileManager.default
        let source = specialSlotDirectory(for: groupId).appendingPathComponent(String(slot), isDirectory: true)
        guard fm.fileExists(atPath: source.path) else { return false }
        do {
            return try storageLock.withLock {
                let stash = canvasUndoStashDirectory(forGroup: groupId)
                    .appendingPathComponent(String(slot), isDirectory: true)
                // 同一个槽位不该出现两份暂存（暂存中的槽位在 `allocateCanvasPrivateSlot` 里算"已占用"，
                // 所以不会被重新分配）。真撞上了就把旧的那份送进 `.trash`，绝不覆盖。
                if fm.fileExists(atPath: stash.path) {
                    let trashDir = baseDir.appendingPathComponent(".trash")
                    try? fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
                    let target = trashDir.appendingPathComponent(
                        "undo_stash_conflict_\(groupId)_\(slot)_\(Int(Date().timeIntervalSince1970))")
                    try? fm.moveItem(at: stash, to: target)
                }
                try fm.createDirectory(at: stash.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                try fm.moveItem(at: source, to: stash)
                // 缓存不用手动失效：`SlotStorage` 的缓存带目录指纹（inode + mtime + size），
                // 目录被搬走后指纹对不上，下一次 `get` 自动重读成空内容。
                NSLog("[ClipSlots] canvas undo stash: \(groupId)#\(slot) 已搬入暂存区")
                return true
            }
        } catch {
            NSLog("[ClipSlots] canvas undo stash 失败 \(groupId)#\(slot)：\(ApplicationDiagnostics.error(error))")
            return false
        }
    }

    /// 把暂存区里的内容搬回槽位（撤销，v2.14.0）。
    ///
    /// 目标槽位已经有内容时**拒绝**恢复（返回 `false`）：那说明这个槽位在删除之后被重新用上了，
    /// 搬回去会覆盖用户新写的东西。宁可让撤销出来的节点是空的。
    @discardableResult
    public func restoreCanvasUndoStash(_ slot: Int, in groupId: String) -> Bool {
        guard role == .canvasPrivate, SpecialSlotStorage.isReservedGroupId(groupId) else { return false }
        let fm = FileManager.default
        let stash = canvasUndoStashDirectory(forGroup: groupId)
            .appendingPathComponent(String(slot), isDirectory: true)
        guard fm.fileExists(atPath: stash.path) else { return false }
        do {
            return try storageLock.withLock {
                let target = specialSlotDirectory(for: groupId)
                    .appendingPathComponent(String(slot), isDirectory: true)
                if fm.fileExists(atPath: target.path) {
                    let items = (try? fm.contentsOfDirectory(atPath: target.path)) ?? []
                    guard items.isEmpty else {
                        NSLog("[ClipSlots] canvas undo restore 拒绝：\(groupId)#\(slot) 已有新内容")
                        return false
                    }
                    try? fm.removeItem(at: target)
                }
                try fm.createDirectory(at: target.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                try fm.moveItem(at: stash, to: target)
                NSLog("[ClipSlots] canvas undo restore: \(groupId)#\(slot) 已恢复")
                return true
            }
        } catch {
            NSLog("[ClipSlots] canvas undo restore 失败 \(groupId)#\(slot)：\(ApplicationDiagnostics.error(error))")
            return false
        }
    }

    /// 某个画布私有组当前被暂存起来的槽位号（v2.14.0）。
    ///
    /// 两个用途：① 撤销时判断"这个节点的内容能不能捞回来"；② 分配新槽位时把它们算作已占用，
    /// 避免新节点占了一个等着被撤销恢复的槽位号。
    public func stashedCanvasUndoSlots(in groupId: String) -> Set<Int> {
        guard role == .canvasPrivate else { return [] }
        let dir = canvasUndoStashDirectory(forGroup: groupId)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return Set(names.compactMap(Int.init))
    }

    /// 启动时清空撤销暂存区（v2.14.0）。
    ///
    /// 画布的撤销栈是内存态，重启后一条都撤不回来，所以上次会话留下的暂存内容不再有恢复入口。
    /// 整体移进 `.trash`（而不是直接 `removeItem`）：万一用户其实想要那份内容，30 天内还能捞。
    public func purgeCanvasUndoStash() {
        guard role == .canvasPrivate else { return }
        let fm = FileManager.default
        let root = baseDir.appendingPathComponent(".canvas_undo", isDirectory: true)
        guard fm.fileExists(atPath: root.path) else { return }
        guard let groups = try? fm.contentsOfDirectory(atPath: root.path), !groups.isEmpty else { return }
        try? storageLock.withLock {
            let trashDir = baseDir.appendingPathComponent(".trash")
            try? fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
            let stamp = Int(Date().timeIntervalSince1970)
            let target = trashDir.appendingPathComponent("undo_stash_purged_\(stamp)")
            do {
                try fm.moveItem(at: root, to: target)
                NSLog("[ClipSlots] canvas undo stash: 上次会话的 \(groups.count) 组暂存内容已移入 .trash")
            } catch {
                NSLog("[ClipSlots] canvas undo stash 清理失败：\(ApplicationDiagnostics.error(error))")
            }
        }
    }

    /// 启动时清暂存区的**惰性入口**（v2.14.0）。
    ///
    /// 先在磁盘上看一眼 `.canvas_undo` 存不存在，再决定要不要求值 `canvasPrivate` 单例 ——
    /// 后者一被触碰就会建出 `canvas/private_slots/` 和索引文件。从没打开过画布的用户不该因为
    /// 一次"清理"而凭空多一个数据目录。
    public static func purgeCanvasUndoStashIfPresent() {
        let root = ClipSlotsPaths.canvasPrivateSlots.appendingPathComponent(".canvas_undo",
                                                                           isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        canvasPrivate.purgeCanvasUndoStash()
    }

    public func deleteSpecialSlot(id: String) throws {
        try storageLock.withLock {
            // F6 (契约5): default group is protected at the Kit layer too (双保险).
            if id == "default" { throw SpecialSlotError.defaultGroupProtected }
            // v2.11.8 二轮：保留组（未入库）同样不允许删除。它不在任何用户可见的组列表里，
            // 走到这里只可能是 CLI 手敲 id 或将来某处漏了过滤 —— 直接按「默认组受保护」拒掉。
            if SpecialSlotStorage.isReservedGroupId(id) { throw SpecialSlotError.defaultGroupProtected }
            var index = loadIndex()

            guard let targetSlot = index.specialSlots.first(where: { $0.id == id }) else {
                throw SpecialSlotError.specialSlotNotFound
            }

            // v2.4.1: check per-page — cannot delete the last slot group in its page
            let groupsInSamePage = index.specialSlots.filter { $0.pageId == targetSlot.pageId }
            guard groupsInSamePage.count > 1 else {
                throw SpecialSlotError.cannotDeleteLastSpecialSlot
            }

            // P2-3 (v2.10.16): 先更新并持久化索引（新索引不再引用该组），saveIndex 成功后再把
            // 数据目录移入 .trash。旧顺序是「先移目录再 saveIndex」，一旦 saveIndex 写盘失败（磁盘满/
            // IO 错误），目录已移走而索引仍指向它 → 悬挂索引项/孤儿数据。反转顺序后 saveIndex 抛错会在
            // 目录被移动前就 throw 退出（withLock 内、无副作用），数据保持一致。
            // Update index — use page-scoped fallback
            index.specialSlots.removeAll { $0.id == id }
            for i in index.specialSlots.indices where index.specialSlots[i].parentGroupId == id {
                index.specialSlots[i].parentGroupId = index.specialSlots[i].pageId == targetSlot.pageId
                    ? targetSlot.parentGroupId : nil
            }

            let fallbackInPage = index.specialSlots
                .filter { $0.pageId == targetSlot.pageId }
                .sorted { $0.order != $1.order ? $0.order < $1.order : $0.id < $1.id }
                .first
            let fallbackId = fallbackInPage?.id ?? index.specialSlots.first?.id ?? "default"

            if index.currentSpecialSlotId == id {
                index.currentSpecialSlotId = fallbackId
            }
            if index.selectedSpecialSlotId == id {
                index.selectedSpecialSlotId = fallbackId
            }
            if index.activeHotkeySpecialSlotId == id {
                index.activeHotkeySpecialSlotId = fallbackId
            }

            // P2-12 (v2.10.6): 删除组时一并清理指向该组的自动存储/自动粘贴读写游标及其
            // Prev 历史，避免留下悬空游标（遍历层虽能兜底不崩，但会丢失续传语义，且残留
            // Prev 会让「回退」还原到已不存在的组）。命中被删组即重置为 nil（下次从头开始）。
            if index.autoStoreCursor?.groupId == id { index.autoStoreCursor = nil }
            if index.autoStoreCursorPrev?.groupId == id { index.autoStoreCursorPrev = nil }
            if index.autoPasteCursor?.groupId == id { index.autoPasteCursor = nil }
            if index.autoPasteCursorPrev?.groupId == id { index.autoPasteCursorPrev = nil }

            guard let page = index.pages.first(where: { $0.id == targetSlot.pageId }) else { throw PageError.pageNotFound }
            try commitSpaceDeletion(index, origin: page, page: nil, groups: [targetSlot])

            // P2-3 (v2.10.9): evict this group's cached SlotStorage and notify the
            // GUI to clean up its connection cache for the deleted group.
            evictStorageCacheAndNotifyGroupDeletion(groupId: id)

            // v2.9.5 (Feature #1): prune old trash after adding a fresh entry so
            // repeated deletes cannot let `.trash` grow without bound.
            cleanupTrash()
        }
    }

    public func renameSpecialSlot(id: String, name: String) throws {
        try storageLock.withLock {
            // v2.11.8 二轮：保留组（未入库）的名字是 UI 契约的一部分，不允许改。
            if SpecialSlotStorage.isReservedGroupId(id) { throw SpecialSlotError.defaultGroupProtected }
            var index = loadIndex()

            guard let idx = index.specialSlots.firstIndex(where: { $0.id == id }) else {
                throw SpecialSlotError.specialSlotNotFound
            }

            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw SpecialSlotError.invalidSpecialSlotName
            }

            // v2.9.42: reject a rename that would collide with another group on
            // the SAME page (self-rename to the identical name is a no-op and is
            // allowed). Mirrors the page-scoped duplicate rule enforced by
            // createSpecialSlot, so group names stay unique within a page.
            let pageId = index.specialSlots[idx].pageId
            let clipped = String(trimmed.prefix(30))
            guard !index.specialSlots.contains(where: {
                $0.id != id && $0.pageId == pageId && $0.name == clipped
            }) else {
                throw SpecialSlotError.duplicateName
            }

            index.specialSlots[idx].name = clipped
            index.specialSlots[idx].updatedAt = Date()

            try saveIndex(index)
        }
    }

    /// Commit imported appearance metadata together, after all slot writes have
    /// succeeded. Read/modify/write stays under the cross-process storage lock.
    public func updateGroupAppearances(_ values: [(id: String, icon: String, colorHex: String?)]) throws {
        try storageLock.withLock {
            var index = loadIndex()
            for value in values {
                guard let position = index.specialSlots.firstIndex(where: { $0.id == value.id }) else {
                    throw SpecialSlotError.specialSlotNotFound
                }
                index.specialSlots[position].icon = value.icon
                index.specialSlots[position].colorHex = value.colorHex
            }
            try saveIndex(index)
        }
    }

    // MARK: - Page CRUD (v2.4)

    /// Result of `createPage`: the new page plus its synchronously-created
    /// default slot group (nil only when `withDefaultGroup` is false).
    public struct CreatePageResult {
        public let page: SlotPage
        public let defaultGroup: SpecialSlot?
        public init(page: SlotPage, defaultGroup: SpecialSlot?) {
            self.page = page
            self.defaultGroup = defaultGroup
        }
    }

    /// Create a page and, by default, synchronously create its default slot
    /// group inside the same lock/transaction.
    ///
    /// v2.9.33: previously a page was created empty and its default group was
    /// only materialized lazily (by `repairPageScopedConsistency` on the next
    /// load, or by `switchToPage`). That lazy backfill created a timing hole:
    /// a `create-page` CLI call could return before any group existed, so a
    /// follow-up `groups` query might see none and callers could wrongly create
    /// an extra group. Building the group synchronously here — and returning it
    /// in `CreatePageResult.defaultGroup` — closes that gap so callers can use
    /// the id immediately without a second query.
    @discardableResult
    public func createPage(name: String, withDefaultGroup: Bool = true, defaultGroupName: String? = nil) throws -> CreatePageResult {
        try storageLock.withLock {
            var index = loadIndex()

            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PageError.emptyName
            }

            // P2 (v2.10.13): 去重比较改用「截断后」的名字（与实际存储口径一致——下方按
            // prefix(30) 截断落盘）。此前用未截断的 trimmed 比较，两个仅在第 30 字符之后
            // 不同的长名会通过去重检查、却截断成同一存储名，导致页内出现重复显示名。
            let clipped = String(trimmed.prefix(30))
            // Check for duplicate name
            guard !index.pages.contains(where: { $0.name == clipped }) else {
                throw PageError.duplicateName
            }

            let maxOrder = index.pages.map { $0.order }.max() ?? (-1)
            let page = SlotPage(
                id: "page_\(UUID().uuidString)",
                name: clipped,
                order: maxOrder + 1,
                createdAt: Date(),
                updatedAt: Date()
            )

            index.pages.append(page)

            var defaultGroup: SpecialSlot? = nil
            if withDefaultGroup {
                // v2.9.43: create the default group with its final name in the SAME
                // transaction. Previously `create-page --group-name` created a group
                // literally named "默认槽位组" and then issued a SECOND rename write.
                // That intermediate state (a page carrying "默认槽位组") could be
                // observed by the running GUI (separate process; storageLock is
                // in-process only), and a GUI self-write racing between the two CLI
                // writes could resurrect/duplicate the default group — leaving both
                // "默认槽位组" and the intended group on the page. Naming the group
                // correctly up front means it is NEVER called "默认槽位组", removing
                // the race window entirely.
                let resolvedGroupName: String = {
                    guard let raw = defaultGroupName?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !raw.isEmpty else {
                        return "默认槽位组"
                    }
                    return String(raw.prefix(30))
                }()
                let group = SpecialSlot(
                    id: "special_\(UUID().uuidString)",
                    name: resolvedGroupName,
                    icon: "folder",
                    colorHex: nil,
                    sourceType: .manual,
                    sourcePath: nil,
                    pageId: page.id,
                    order: 0,
                    createdAt: Date(),
                    updatedAt: Date()
                )
                let dir = specialSlotDirectory(for: group.id)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                index.specialSlots.append(group)
                defaultGroup = group
            }

            try saveIndex(index)
            NSLog("[ClipSlots] Page created: defaultGroup=\(defaultGroup != nil)")
            return CreatePageResult(page: page, defaultGroup: defaultGroup)
        }
    }

    public func renamePage(id: String, name: String) throws {
        try storageLock.withLock {
            var index = loadIndex()
            guard let idx = index.pages.firstIndex(where: { $0.id == id }) else {
                throw PageError.pageNotFound
            }

            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PageError.emptyName
            }
            // P2 (v2.10.13): 去重比较使用「截断后」名，与存储口径（prefix(30)）一致，
            // 避免两个超长名截断后同名却绕过去重（与 createPage 对齐）。
            let clipped = String(trimmed.prefix(30))
            guard !index.pages.contains(where: { $0.id != id && $0.name == clipped }) else {
                throw PageError.duplicateName
            }

            index.pages[idx].name = clipped
            index.pages[idx].updatedAt = Date()
            try saveIndex(index)
            NSLog("[ClipSlots] Page renamed")
        }
    }

    public func deletePage(id: String) throws {
        try storageLock.withLock {
            // F6 (契约5): default page is protected at the Kit layer too (双保险).
            if id == "default_page" { throw PageError.defaultPageProtected }
            var index = loadIndex()

            guard index.pages.count > 1 else {
                throw PageError.cannotDeleteLastPage
            }
            guard let page = index.pages.first(where: { $0.id == id }) else {
                throw PageError.pageNotFound
            }

            // v2.4.1: truly delete the page's slot groups (move data to .trash)
            // P2-3 (v2.10.16): 仅先做索引层移除，真正的目录移动推迟到 saveIndex 成功之后，
            // 避免「目录已移走但索引写盘失败」造成孤儿数据 / 悬挂索引。
            let groupsInPage = index.specialSlots.filter { $0.pageId == id }
            if !groupsInPage.isEmpty {
                index.specialSlots.removeAll { $0.pageId == id }
            }

            // If deleting current page, switch to another
            if index.currentPageId == id {
                index.currentPageId = index.pages.first(where: { $0.id != id })?.id ?? "default_page"
            }

            index.pages.removeAll { $0.id == id }

            // v2.9.41 (Problem B): re-point the slot-group selection pointers to a
            // valid group on the (possibly new) current page BEFORE saving. Deleting
            // a page removes its groups, so currentSpecialSlotId / selectedSpecialSlotId
            // / activeHotkeySpecialSlotId could otherwise be left dangling — which is
            // exactly the inconsistency that made a subsequent command's init-time
            // repair fire a "repair event". Fixing it here, inside the delete
            // transaction, keeps the on-disk state self-consistent so no later repair
            // is needed. Mirrors the post-conditions checked by repair (steps 5/6).
            let currentPageGroups = index.specialSlots
                .filter { $0.pageId == index.currentPageId }
                .sorted { $0.order != $1.order ? $0.order < $1.order : $0.id < $1.id }
            if !currentPageGroups.contains(where: { $0.id == index.currentSpecialSlotId }) {
                index.currentSpecialSlotId = currentPageGroups.first?.id
                    ?? index.specialSlots.first?.id ?? "default"
            }
            if let selectedId = index.selectedSpecialSlotId,
               !currentPageGroups.contains(where: { $0.id == selectedId }) {
                index.selectedSpecialSlotId = index.currentSpecialSlotId
            }
            if let activeId = index.activeHotkeySpecialSlotId,
               !currentPageGroups.contains(where: { $0.id == activeId }) {
                index.activeHotkeySpecialSlotId = index.currentSpecialSlotId
            }

            // P2-12 (v2.10.6): 删页会连带删除该页下所有组，需一并清理指向这些被删组的
            // 自动存储/自动粘贴读写游标及其 Prev 历史，避免悬空游标丢失续传语义、以及
            // 残留 Prev 让「回退」还原到已不存在的组。命中即重置为 nil（下次从头开始）。
            let deletedGroupIds = Set(groupsInPage.map { $0.id })
            if let c = index.autoStoreCursor, deletedGroupIds.contains(c.groupId) { index.autoStoreCursor = nil }
            if let c = index.autoStoreCursorPrev, deletedGroupIds.contains(c.groupId) { index.autoStoreCursorPrev = nil }
            if let c = index.autoPasteCursor, deletedGroupIds.contains(c.groupId) { index.autoPasteCursor = nil }
            if let c = index.autoPasteCursorPrev, deletedGroupIds.contains(c.groupId) { index.autoPasteCursorPrev = nil }

            try commitSpaceDeletion(index, origin: page, page: page, groups: groupsInPage)
            NSLog("[ClipSlots] Page deleted: \(id)")

            // P2-3 (v2.10.9): evict each deleted group's cached SlotStorage and
            // notify the GUI to purge connection state for every removed group.
            for group in groupsInPage {
                evictStorageCacheAndNotifyGroupDeletion(groupId: group.id)
            }

            // v2.9.5 (Feature #1): prune old trash after page delete too.
            cleanupTrash()
        }
    }

    public func switchToPage(id: String) throws {
        try storageLock.withLock {
            var index = loadIndex()
            guard index.pages.contains(where: { $0.id == id }) else {
                throw PageError.pageNotFound
            }

            index.currentPageId = id

            // Switch to the first slot group in this page.
            // v2.9.44: REMOVED the `else` branch that auto-created a "默认槽位组"
            // when no groups were found. That backfill was the true source of the
            // "extra default group" bug: `create-page --group-name` already creates
            // the first group atomically with the correct name, but if the GUI
            // called switchToPage in the brief window before the CLI write was
            // flushed (or immediately after, with a stale read), `groupsInPage`
            // could transiently appear empty and this branch would silently inject
            // a second "默认槽位组". Removing the branch is safe because:
            //   1. `createPage` always creates a group synchronously (since v2.9.33),
            //      so a page with zero groups should never exist in normal operation.
            //   2. If a page genuinely has no groups (corrupt data), leaving the
            //      selection pointers nil is far less harmful than injecting a
            //      phantom group — the UI can handle nil selection gracefully.
            let groupsInPage = index.specialSlots.filter { $0.pageId == id }
            if let firstGroup = groupsInPage.sorted(by: { $0.order != $1.order ? $0.order < $1.order : $0.id < $1.id }).first {
                index.currentSpecialSlotId = firstGroup.id
                index.selectedSpecialSlotId = firstGroup.id
                index.activeHotkeySpecialSlotId = firstGroup.id
            }
            // No else: do NOT auto-create "默认槽位组" here. See comment above.

            try saveIndex(index)
            NSLog("[ClipSlots] Switched to page: \(id)")
        }
    }

    // MARK: - Child Slot Operations

    private var storageCache: [String: SlotStorage] = [:]
    /// v2.10.3 (P0 fix): in-process lock guarding `storageCache`. `slotStorage(for:)`
    /// is entered concurrently by the main-thread UI, the FSEvents watcher callback,
    /// and CLI-triggered tasks; Swift `Dictionary` is not thread-safe, so unguarded
    /// reads/writes could randomly crash or corrupt the cache. This is distinct from
    /// the cross-process `storageLock` (flock) — here we need an intra-process thread lock.
    private let storageCacheLock = NSLock()

    /// Global search uses a bounded persistent text cache without populating the
    /// live per-group storage cache. UI edits still use slotStorage(for:).
    public func searchCandidates(in specialSlotId: String, slotCount: Int, query: String,
                                 isCancelled: () -> Bool = { false }) -> [Int: SlotContent] {
        SlotStorage.searchCandidates(slotsDir: specialSlotDirectory(for: specialSlotId),
                                     slotCount: slotCount, query: query, isCancelled: isCancelled)
    }

    public func searchCandidatesResult(in specialSlotId: String, slotCount: Int, query: String,
                                       includeEmpty: Bool = false,
                                       isCancelled: () -> Bool = { false }) -> SlotSearchReadResult {
        SlotStorage.searchCandidatesResult(slotsDir: specialSlotDirectory(for: specialSlotId),
                                            slotCount: slotCount, query: query, includeEmpty: includeEmpty,
                                            isCancelled: isCancelled)
    }

    public func slotStorage(for specialSlotId: String) -> SlotStorage {
        storageCacheLock.lock()
        defer { storageCacheLock.unlock() }
        if let cached = storageCache[specialSlotId] {
            return cached
        }
        let dir = specialSlotDirectory(for: specialSlotId)
        let storage = SlotStorage(slotsDir: dir)
        storageCache[specialSlotId] = storage
        return storage
    }

    /// P2-3 (v2.10.9): on group/page delete, evict the per-group SlotStorage from
    /// `storageCache` (group IDs are UUIDs and never reused, so a retained entry
    /// leaks memory for the process lifetime) and notify listeners to purge stale
    /// connection state. SlotConnectionStorage lives in the GUI target and CANNOT
    /// be imported from ClipSlotsKit, so cross-module signalling is done via
    /// NotificationCenter; the GUI observer performs the actual connection cleanup.
    /// 迁移专用：把某个组的存储句柄从缓存里踢掉（v2.14.0）。
    ///
    /// `CanvasPrivateStoreMigration` 把组目录整棵搬到另一个库之后，本实例缓存里那个 `SlotStorage`
    /// 还指着已经不存在的老路径。谁再拿到它写一笔，就会在 `special_slots/<组>/` 下凭空重建出目录 ——
    /// 等于把刚搬走的组又"复活"在槽位库里。
    public func evictGroupStorageCacheAfterMigration(groupId: String) {
        evictStorageCacheAndNotifyGroupDeletion(groupId: groupId)
    }

    private func evictStorageCacheAndNotifyGroupDeletion(groupId: String) {
        storageCacheLock.lock()
        let evicted = storageCache.removeValue(forKey: groupId)
        storageCacheLock.unlock()
        // DS-3 / CR-3 (v2.10.30): evicting from the cache only stops NEW lookups from
        // reusing this instance; it does nothing about references already captured by the
        // UI / watcher / an in-flight task before the delete. Mark the evicted instance
        // invalidated so any such lingering reference refuses future writes and can never
        // physically recreate the deleted group's slot directory (phantom-group resurrection).
        evicted?.invalidate()
        NotificationCenter.default.post(
            name: Notification.Name("ClipSlotsSpecialSlotGroupDeleted"),
            object: nil,
            userInfo: ["groupId": groupId])
    }

    // MARK: Explicit API — all callers must pass specialSlotId

    public func get(_ slot: Int, in specialSlotId: String) -> SlotContent {
        slotStorage(for: specialSlotId).get(slot)
    }

    /// P1-01 (v2.10.45): UNKNOWN-aware variant of `get(_:in:)`. Returns nil ONLY in the
    /// degraded UNKNOWN state (cross-process lock busy AND slot never cached). Read-modify-write
    /// callers that carry over attachments MUST use this and abort the write on nil rather than
    /// overwrite the disk with an empty placeholder (which drops externalized `.bin` bytes).
    public func getOrUnknown(_ slot: Int, in specialSlotId: String) -> SlotContent? {
        if SlotMoveDiskTransaction.hasPending {
            do {
                try storageLock.withLock { try SlotMoveDiskTransaction.recover() }
                invalidateContentCaches()
            } catch { return nil }
        }
        return slotStorage(for: specialSlotId).getOrUnknown(slot)
    }

    /// Read-only enumeration. Busy storage is an error, never an apparently empty library.
    public func batchGenerationGroups(slotCount: Int, groupIDs: Set<String>? = nil) throws -> [BatchGenerationGroup] {
        let index = try storageLock.withLock {
            guard !storageLock.isDegraded else { throw AgentCanvasError.busy }
            let index = loadIndex()
            guard !lastLoadDecodeFailed else { throw AgentCanvasError.unavailable }
            return index
        }
        return try index.pages.sorted { ($0.order, $0.id) < ($1.order, $1.id) }.flatMap { page in
            try index.specialSlots.filter {
                $0.pageId == page.id && !Self.isReservedGroupId($0.id) && (groupIDs?.contains($0.id) ?? true)
            }
                .sorted { ($0.order, $0.id) < ($1.order, $1.id) }.map { group in
                    let groupStorage = try storageLock.withLock {
                        guard loadIndex().specialSlots.contains(where: {
                            $0.id == group.id && $0.createdAt == group.createdAt && $0.pageId == page.id
                        }) else { throw AgentCanvasError.unavailable }
                        return slotStorage(for: group.id)
                    }
                    let snapshot = try groupStorage.batchGenerationSnapshot(slotCount: slotCount)
                    let sources = snapshot.keys.sorted().compactMap { slot -> BatchGenerationSource? in
                        guard let content = snapshot[slot], !content.isEmpty else { return nil }
                        return .init(pageID: page.id, pageName: page.name, group: group, slot: slot, content: content)
                    }
                    return BatchGenerationGroup(page: page, group: group, sources: sources)
                }
        }
    }

    public func batchSourceIsCurrent(_ source: BatchGenerationSource) throws -> Bool {
        try storageLock.withLock {
            guard !storageLock.isDegraded else { throw AgentCanvasError.busy }
            guard loadIndex().specialSlots.contains(where: {
                $0.id == source.groupID && $0.createdAt == source.groupCreatedAt && $0.pageId == source.pageID
            }), let content = getOrUnknown(source.slot, in: source.groupID) else { return false }
            return BatchGenerationSource.revision(of: content) == source.revision && source.filesAreCurrent
        }
    }

    /// Compare and append under the GUI/CLI storage lock. Never reconstruct a deleted
    /// group, overwrite a newer body, or append the same output twice after a crash.
    public func appendBatchOutput(_ attachment: SlotContent.SlotAttachment,
                                  source: BatchGenerationSource) throws -> SlotContent {
        try storageLock.withLock(timeout: 0.15) {
            guard !storageLock.isDegraded else { throw AgentCanvasError.busy }
            guard source.slot > 0, loadIndex().specialSlots.contains(where: {
                $0.id == source.groupID && $0.createdAt == source.groupCreatedAt && $0.pageId == source.pageID
            }), var current = getOrUnknown(source.slot, in: source.groupID) else {
                throw AgentCanvasError.unavailable
            }
            if let saved = current.attachments.first(where: { $0.id == attachment.id }),
               let path = saved.storagePath, FileManager.default.fileExists(atPath: path) { return current }
            guard BatchGenerationSource.revision(of: current) == source.revision,
                  source.filesAreCurrent else { throw AgentCanvasError.conflict }
            current.attachments.append(attachment)
            current.contentId = UUID().uuidString
            current.updatedAt = Date().timeIntervalSince1970
            guard set(source.slot, content: current, in: source.groupID),
                  let saved = getOrUnknown(source.slot, in: source.groupID) else {
                throw AgentCanvasError.writeFailed
            }
            return saved
        }
    }

    /// Merge against the latest body and attachments under the cross-process lock.
    /// The group is fixed by the drop/paste receiver, never by current navigation.
    public func appendTransferredAttachments(_ additions: [SlotContent.SlotAttachment],
                                             slot: Int, groupID: String) throws -> SlotContent {
        try storageLock.withLock(timeout: 0.15) {
            guard !storageLock.isDegraded else { throw AgentCanvasError.busy }
            guard !additions.isEmpty, slot >= 1,
                  slot <= (Self.isReservedGroupId(groupID) ? Self.unfiledCapacity : 10),
                  loadIndex().specialSlots.contains(where: { $0.id == groupID }),
                  var current = getOrUnknown(slot, in: groupID) else { throw AgentCanvasError.unavailable }
            for attachment in additions where attachment.type == .image || attachment.type == .file {
                guard !(attachment.data?.isEmpty ?? true)
                        || attachment.localFileReferencePath.map({
                            (try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                        }) == true else { throw AgentCanvasError.unavailable }
            }
            current.attachments.append(contentsOf: additions)
            current.contentId = UUID().uuidString
            current.updatedAt = Date().timeIntervalSince1970
            guard set(slot, content: current, in: groupID),
                  let saved = getOrUnknown(slot, in: groupID) else { throw AgentCanvasError.writeFailed }
            return saved
        }
    }

    public func moveFile(_ source: SlotFileMove, from sourceStorage: SpecialSlotStorage,
                         to slot: Int, groupID: String, destination: SlotFileMoveDestination,
                         checkpoint: ((Int) throws -> Void)? = nil) throws -> SlotContent {
        try storageLock.withCancellableLock(timeout: 0.15, isCancelled: { false }) {
            guard !storageLock.isDegraded else { throw AgentCanvasError.busy }
            try SlotMoveDiskTransaction.recover()
            guard sourceStorage.loadIndex().specialSlots.contains(where: {
                $0.id == source.groupID && $0.pageId == source.pageID && $0.createdAt == source.groupCreatedAt
            }), loadIndex().specialSlots.contains(where: { $0.id == groupID }),
                  source.slot >= 1, source.slot <= (Self.isReservedGroupId(source.groupID) ? Self.unfiledCapacity : 10),
                  slot >= 1, slot <= (Self.isReservedGroupId(groupID) ? Self.unfiledCapacity : 10),
                  var original = sourceStorage.getOrUnknown(source.slot, in: source.groupID),
                  var target = getOrUnknown(slot, in: groupID) else { throw AgentCanvasError.unavailable }
            let same = storageRoot == sourceStorage.storageRoot && source.groupID == groupID && source.slot == slot
            let additions: [SlotContent.SlotAttachment]
            var textBody: SlotContent?
            if let bundle = source.attachmentBundle {
                guard destination == .attachments else {
                    throw AgentOperationError("整组附件只能拖到附件按钮或附件区域。")
                }
                guard source.body == nil, source.attachment == nil, !bundle.isEmpty,
                      Set(bundle.map(\.id)).count == bundle.count,
                      bundle.allSatisfy({ original.attachments.contains($0) }) else {
                    throw AgentCanvasError.conflict
                }
                if same { return target }
                additions = bundle
                let movedIDs = Set(bundle.map(\.id))
                original.attachments.removeAll { movedIDs.contains($0.id) }
            } else if let attachment = source.attachment {
                guard original.attachments.contains(attachment) else { throw AgentCanvasError.conflict }
                if same && destination == .attachments { return target }
                additions = [attachment]
                original.attachments.removeAll { $0.id == attachment.id }
            } else if let expected = source.body {
                guard AgentSlotBody(original) == AgentSlotBody(expected) else { throw AgentCanvasError.conflict }
                if same && destination == .body { return target }
                if SlotFileMove.isTextBody(original) {
                    additions = SlotFileMove.bodyAttachments(in: original)
                    textBody = expected
                    original.items = []
                    original.htmlSource = nil
                } else {
                    additions = SlotFileMove.files(in: original)
                    let removed = Set(original.items.indices.filter {
                        !SlotFileMove.files(in: SlotContent(items: [original.items[$0]])).isEmpty
                    })
                    original.items = original.items.enumerated().filter { !removed.contains($0.offset) }.map(\.element)
                }
                original.managedBodyFiles = nil
            } else { throw AgentCanvasError.unavailable }
            guard !additions.isEmpty, source.fileVersions.allSatisfy({
                SlotFileMove.isCurrent(path: $0.key, expected: $0.value)
            }) else { throw AgentCanvasError.conflict }
            for file in additions where file.type == .file || file.type == .image {
                guard !(file.data?.isEmpty ?? true) || (file.storagePath ?? file.localFileReferencePath).map({
                    (try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                }) == true else { throw AgentCanvasError.unavailable }
            }
            if same { target = original }
            if destination == .attachments {
                guard !additions.contains(where: { file in target.attachments.contains { $0.id == file.id } })
                else { throw AgentCanvasError.conflict }
                target.attachments.append(contentsOf: additions)
            } else {
                // Never silently replace a populated body when dropping a file.
                guard target.items.isEmpty, target.htmlSource?.isEmpty != false else {
                    throw AgentOperationError("目标槽位已有内容，请拖到附件按钮或选择空槽位。")
                }
                var managed: [String: SlotContent.SlotAttachment] = [:]
                target.items = try additions.map { file in
                    switch file.type {
                    case .image, .file:
                        let path = file.storagePath ?? file.localFileReferencePath
                            ?? storageRoot.appendingPathComponent("pending-\(file.id)-\(file.name)").path
                        let url = URL(fileURLWithPath: path)
                        managed[url.absoluteString] = file
                        return [PasteboardItem(type: UTType.fileURL.identifier, data: Data(url.absoluteString.utf8))]
                    case .text:
                        guard let data = file.resolveData() else { throw AgentCanvasError.unavailable }
                        return [PasteboardItem(type: UTType.utf8PlainText.identifier, data: data)]
                    case .url:
                        guard let url = file.url else { throw AgentCanvasError.unavailable }
                        return [PasteboardItem(type: UTType.url.identifier, data: Data(url.utf8))]
                    case .reference: throw AgentCanvasError.unavailable
                    }
                }
                target.managedBodyFiles = managed.isEmpty ? nil : managed
                if let textBody {
                    target.items = textBody.items
                    target.htmlSource = textBody.htmlSource
                }
            }
            target.contentId = UUID().uuidString
            target.updatedAt = Date().timeIntervalSince1970
            original.contentId = UUID().uuidString
            original.updatedAt = target.updatedAt
            let liveTarget = storageRoot.appendingPathComponent(groupID).appendingPathComponent(String(slot))
            let liveSource = sourceStorage.storageRoot.appendingPathComponent(source.groupID)
                .appendingPathComponent(String(source.slot))
            let changes = same ? [(live: liveTarget, content: target)]
                : [(live: liveTarget, content: target), (live: liveSource, content: original)]
            defer {
                slotStorage(for: groupID).invalidateCache()
                sourceStorage.slotStorage(for: source.groupID).invalidateCache()
            }
            try SlotMoveDiskTransaction.commit(changes, checkpoint: checkpoint)
            slotStorage(for: groupID).invalidateCache()
            sourceStorage.slotStorage(for: source.groupID).invalidateCache()
            guard let saved = getOrUnknown(slot, in: groupID) else { throw AgentCanvasError.writeFailed }
            return saved
        }
    }

    public func editorSnapshot(_ slot: Int, in groupID: String) throws -> SlotEditorSnapshot {
        try storageLock.withLock(timeout: 0.15) {
            guard !storageLock.isDegraded else { throw AgentCanvasError.busy }
            let index = loadIndex()
            guard let group = index.specialSlots.first(where: { $0.id == groupID }),
                  slot >= 1, slot <= (Self.isReservedGroupId(groupID) ? Self.unfiledCapacity : 10),
                  var content = getOrUnknown(slot, in: groupID) else { throw AgentCanvasError.unavailable }
            content.label = getLabel(slot, in: groupID)
            return SlotEditorSnapshot(slot: slot, group: group,
                pageName: index.pages.first(where: { $0.id == group.pageId })?.name ?? "画布",
                content: content)
        }
    }

    /// Prepare every affected slot before exchanging any live directory. The
    /// existing durable transaction rolls back all slots after a failed rename.
    public func restoreUndoSnapshot(_ snapshot: SlotUndoSnapshot,
                                    archive: SlotUndoMediaArchive = .shared,
                                    historyData: Data? = nil,
                                    checkpoint: ((Int) throws -> Void)? = nil) throws -> [Int: SlotContent] {
        if snapshot.labelsOnly == true {
            guard let affected = snapshot.affectedSlots, affected.count == 1, let slot = affected.first else {
                throw AgentCanvasError.conflict
            }
            try writeTitle(slot, label: snapshot.labels[slot], in: snapshot.groupId,
                           historyData: historyData, checkpoint: checkpoint)
            return [slot: get(slot, in: snapshot.groupId)]
        }
        return try storageLock.withLock(timeout: 0.15) {
            guard !storageLock.isDegraded else { throw AgentCanvasError.busy }
            try SlotMoveDiskTransaction.recover()
            guard loadIndex().specialSlots.contains(where: { $0.id == snapshot.groupId }) else {
                throw AgentCanvasError.unavailable
            }
            let capacity = Self.isReservedGroupId(snapshot.groupId) ? Self.unfiledCapacity : 10
            let affected = snapshot.affectedSlots ?? snapshot.slots.keys.sorted()
            guard !affected.isEmpty, Set(affected).count == affected.count,
                  affected.allSatisfy({ (1...capacity).contains($0) && snapshot.slots[$0] != nil }) else {
                throw AgentCanvasError.conflict
            }
            let sealed = snapshot.mediaArchiveID == nil
                ? try archive.seal(snapshot, storageRoot: baseDir, recoverLegacy: true) : snapshot
            defer { if snapshot.mediaArchiveID == nil { archive.releasePending(sealed.mediaArchiveID) } }
            let prepared = try archive.preparedForRestore(sealed)
            let changes = try affected.sorted().map { slot -> (live: URL, content: SlotContent) in
                var content = prepared.slots[slot]!
                if snapshot.thumbnailOnly == true {
                    guard var live = getOrUnknown(slot, in: snapshot.groupId) else { throw AgentCanvasError.busy }
                    live.manualThumbnailId = content.manualThumbnailId
                    live.pendingManualThumbnailData = content.pendingManualThumbnailData
                    live.contentId = UUID().uuidString
                    live.updatedAt = Date().timeIntervalSince1970
                    live.label = getLabel(slot, in: snapshot.groupId)
                    content = live
                } else {
                    content.label = prepared.labels[slot]
                    if snapshot.preservesAttachments == true {
                        guard let live = getOrUnknown(slot, in: snapshot.groupId) else { throw AgentCanvasError.busy }
                        content.attachments = live.attachments
                    }
                }
                return (specialSlotDirectory(for: snapshot.groupId).appendingPathComponent(String(slot)), content)
            }
            let storage = slotStorage(for: snapshot.groupId)
            defer { storage.invalidateCache() }
            let metadata = historyData.map { [(live: ClipSlotsPaths.undoDir.appendingPathComponent("history.json"), data: $0)] } ?? []
            try SlotMoveDiskTransaction.commit(changes, checkpoint: checkpoint, replacingLabels: true,
                                                metadataFiles: metadata) { staged, expected in
                let reader = SlotStorage(moveStagingDirectory: staged.deletingLastPathComponent())
                var cold = reader.get(1)
                cold.label = reader.getLabel(1)
                if snapshot.thumbnailOnly == true {
                    guard cold.manualThumbnailId == expected.manualThumbnailId,
                          cold.attachments.map(\.id) == expected.attachments.map(\.id),
                          cold.managedBodyFiles?.count == expected.managedBodyFiles?.count,
                          cold.items.count == expected.items.count else { throw AgentCanvasError.writeFailed }
                } else if snapshot.preservesAttachments == true {
                    guard cold.attachments.map(\.id) == expected.attachments.map(\.id) else {
                        throw AgentCanvasError.writeFailed
                    }
                    var body = cold, original = expected
                    body.attachments = []
                    original.attachments = []
                    try archive.validateRestored(body, expected: original)
                } else {
                    try archive.validateRestored(cold, expected: expected)
                }
                if let id = expected.manualThumbnailId, let bytes = expected.pendingManualThumbnailData {
                    guard try Data(contentsOf: staged.appendingPathComponent("attachments/\(id).bin")) == bytes else {
                        throw AgentCanvasError.writeFailed
                    }
                }
            }
            storage.invalidateCache()
            touchSpecialSlot(id: snapshot.groupId)
            return Dictionary(uniqueKeysWithValues: affected.map { ($0, storage.get($0)) })
        }
    }

    /// Commit both editor drafts in one checked write. Live labels and thumbnails
    /// survive; concurrent body/attachment changes and deleted/recreated groups fail.
    public func exchangeEditorContent(_ snapshot: SlotEditorSnapshot,
                                      body: AgentSlotBody,
                                      attachments: [SlotContent.SlotAttachment],
                                      markdownEdit: SlotMarkdownEdit? = nil) throws -> SlotContent {
        try storageLock.withLock(timeout: 0.15) {
            guard !storageLock.isDegraded else { throw AgentCanvasError.busy }
            guard snapshot.slot >= 1,
                  snapshot.slot <= (Self.isReservedGroupId(snapshot.group.id) ? Self.unfiledCapacity : 10),
                  loadIndex().specialSlots.contains(where: {
                $0.id == snapshot.group.id && $0.pageId == snapshot.group.pageId
                    && $0.createdAt == snapshot.group.createdAt
            }), var current = getOrUnknown(snapshot.slot, in: snapshot.group.id) else {
                throw AgentCanvasError.unavailable
            }
            guard AgentSlotBody(current) == AgentSlotBody(snapshot.content),
                  current.attachments == snapshot.content.attachments else { throw AgentCanvasError.conflict }
            if let markdownEdit {
                try markdownEdit.document.validateSource(in: current)
                current = try markdownEdit.document.replacingBody(in: current, text: markdownEdit.text)
            } else {
                current.items = body.items
                current.htmlSource = body.htmlSource
            }
            current.attachments = attachments
            current.contentId = UUID().uuidString
            current.updatedAt = Date().timeIntervalSince1970
            guard set(snapshot.slot, content: current, in: snapshot.group.id),
                  let saved = getOrUnknown(snapshot.slot, in: snapshot.group.id) else {
                throw AgentCanvasError.writeFailed
            }
            return saved
        }
    }

    /// A picker only fills the captured empty body. Latest attachments, label and
    /// cover survive; a changed body or deleted/recreated group is never replaced.
    public func importFileIntoEmptyBody(_ url: URL, snapshot: SlotEditorSnapshot,
                                       cancellation: FileImportCancellation = FileImportCancellation(),
                                       preferClone: Bool = true,
                                       progress: ((Int64, Int64) throws -> Void)? = nil)
        throws -> (before: SlotContent, after: SlotContent) {
        guard snapshot.content.hasEmptyBody, url.isFileURL else { throw AgentCanvasError.conflict }
        let data = Data(url.absoluteString.utf8)
        var body = SlotContent(items: [[PasteboardItem(type: "public.file-url", data: data),
                                       PasteboardItem(type: "public.url", data: data)]])
        body.manageBodyFile(url)
        let prepared = try PreparedSlotBody(content: body, storageRoot: storageRoot,
                                            cancellation: cancellation, preferClone: preferClone,
                                            progress: progress)
        return try commitImportedBody(body, snapshot: snapshot, prepared: prepared)
    }

    /// All expensive source I/O has finished. Re-read the target under the lock,
    /// retain its latest attachments/metadata, and reject stale or deleted targets.
    public func commitImportedBody(_ body: SlotContent, snapshot: SlotEditorSnapshot,
                                   prepared: PreparedSlotBody, label: String? = nil)
        throws -> (before: SlotContent, after: SlotContent) {
        try storageLock.withLock(timeout: 0.15) {
            try prepared.cancellation.check()
            guard !storageLock.isDegraded else { throw AgentCanvasError.busy }
            guard snapshot.slot >= 1,
                  snapshot.slot <= (Self.isReservedGroupId(snapshot.group.id) ? Self.unfiledCapacity : 10),
                  loadIndex().specialSlots.contains(where: {
                      $0.id == snapshot.group.id && $0.pageId == snapshot.group.pageId
                          && $0.createdAt == snapshot.group.createdAt
                  }), var current = getOrUnknown(snapshot.slot, in: snapshot.group.id) else {
                throw AgentCanvasError.unavailable
            }
            guard AgentSlotBody(current) == AgentSlotBody(snapshot.content),
                  current.managedBodyFiles == snapshot.content.managedBodyFiles else {
                throw AgentOperationError("准备文件期间槽位内容已改变，请重试。")
            }
            current.label = getLabel(snapshot.slot, in: snapshot.group.id)
            let before = current
            current.items = body.items
            current.htmlSource = body.htmlSource
            current.managedBodyFiles = body.managedBodyFiles
            if let label { current.label = label }
            current.contentId = UUID().uuidString
            current.updatedAt = Date().timeIntervalSince1970
            guard set(snapshot.slot, content: current, in: snapshot.group.id,
                      replacingLabel: label != nil, preparedBody: prepared),
                  let saved = getOrUnknown(snapshot.slot, in: snapshot.group.id) else {
                throw AgentCanvasError.writeFailed
            }
            return (before, saved)
        }
    }

    /// Compare and exchange under the same lock used by GUI and CLI writes.
    /// The body snapshot includes rich pasteboard formats; unrelated live metadata survives.
    public func exchangeModelQuestion(_ slot: Int, in groupID: String,
                                      expectedRevision: String, text: String) throws -> SlotContent {
        try storageLock.withLock(timeout: 0.15) {
            guard !storageLock.isDegraded, let current = getOrUnknown(slot, in: groupID) else {
                throw AgentCanvasError.busy
            }
            guard BatchGenerationSource.revision(of: current) == expectedRevision else {
                throw AgentCanvasError.conflict
            }
            return try exchangeAgentBody(slot, in: groupID, expected: AgentSlotBody(current),
                                         replacement: AgentSlotBody(text: text))
        }
    }

    public func exchangeAgentBody(_ slot: Int, in groupID: String,
                                  expected: AgentSlotBody, replacement: AgentSlotBody) throws -> SlotContent {
        try storageLock.withLock(timeout: 0.15) {
            guard !storageLock.isDegraded else { throw AgentCanvasError.busy }
            guard slot >= 1, slot <= (Self.isReservedGroupId(groupID) ? Self.unfiledCapacity : 10),
                  loadIndex().specialSlots.contains(where: { $0.id == groupID }),
                  var current = getOrUnknown(slot, in: groupID) else { throw AgentCanvasError.unavailable }
            guard AgentSlotBody(current) == expected else { throw AgentCanvasError.conflict }
            current.items = replacement.items
            current.htmlSource = replacement.htmlSource
            current.contentId = UUID().uuidString
            current.updatedAt = Date().timeIntervalSince1970
            current.timestamp = Date()
            guard set(slot, content: current, in: groupID) else { throw AgentCanvasError.writeFailed }
            return current
        }
    }

    /// v2.11.0「槽位缩略图手动上传」：某槽位手动缩略图字节文件的 URL；未设置或字节缺失返回 nil。
    /// 供 GUI 的 ThumbnailProvider（卡片主预览）与轮盘扇区按需解码使用。
    public func manualThumbnailURL(_ slot: Int, in specialSlotId: String) -> URL? {
        slotStorage(for: specialSlotId).manualThumbnailURL(slot: slot)
    }

    /// PERF (switch lag): cheap emptiness probe that avoids loading a slot's full payload.
    /// Prefer this over `get(_:in:).isEmpty` on hot paths (auto-mode cursor previews,
    /// auto-advance scans) where only emptiness — not the content — is needed.
    public func isEmpty(_ slot: Int, in specialSlotId: String) -> Bool {
        slotStorage(for: specialSlotId).isSlotEmpty(slot)
    }

    @discardableResult
    public func set(_ slot: Int, content: SlotContent, in specialSlotId: String, replacingLabel: Bool = false,
                    preparedBody: PreparedSlotBody? = nil, attachmentSources: [UUID: URL] = [:]) -> Bool {
        var content = content
        content.timestamp = Date()
        // P2-14 (v2.10.6): 内容写入本身此前不持跨进程锁，仅随后的 touchSpecialSlot 持锁，
        // GUI 自动存储与 CLI 同时写同一槽位时 SlotStorage 层的删除重建可能交错。此处把
        // 内容写入与索引 touch 一并纳入同一 storageLock.withLock 保护。set() 本身未持锁，
        // 且 touch 逻辑已内联到本作用域（不再调用 touchSpecialSlot），故不会重入死锁。
        // P2-4 (v2.10.16): 超时不再用 `try?` 静默吞掉。对齐 ST-4，超时路径记日志并向调用方返回
        // false（失败态），让 GUI/CLI 能感知「存储繁忙」而非误以为写入成功。
        // P1-C (v2.10.18): 覆盖前备份（整目录快照）移回 storageLock 临界区执行——v2.10.17 移出锁
        // 曾为了规避 I/O 阻塞，但导致了并发下的快照撕裂风险。改为锁内执行以确保原子性。
        do {
            return try storageLock.withLock {
                try SlotMoveDiskTransaction.recover()
                // STG-2 (v2.10.32): validate the target group is still in the index INSIDE the lock
                // before writing. A caller holding only a groupId string (e.g. CLI resolveGroup that
                // resolved the id before entering the lock — TOCTOU) could otherwise write to a group
                // that was concurrently deleted, causing slotStorage(for:) to build a fresh
                // (non-invalidated) instance and re-materialize special_slots/<deletedId>/ as an
                // orphan/phantom directory not referenced by any index. Reject the write instead.
                guard loadIndex().specialSlots.contains(where: { $0.id == specialSlotId }) else {
                    NSLog("[ClipSlots] STG-2: refusing set() to group '\(specialSlotId)' not present in index (deleted/ghost); write skipped")
                    return false
                }
                backupSlotBeforeOverwriteIfNeeded(slot: slot, in: specialSlotId)
                let result = slotStorage(for: specialSlotId).set(slot, content: content,
                    replacingLabel: replacingLabel, preparedBody: preparedBody, attachmentSources: attachmentSources)
                if result {
                    var index = loadIndex()
                    if let idx = index.specialSlots.firstIndex(where: { $0.id == specialSlotId }) {
                        index.specialSlots[idx].updatedAt = Date()
                        try? saveIndex(index)
                    }
                }
                return result
            }
        } catch {
            NSLog("[ClipSlots] set(slot:\(slot) in:\(specialSlotId)) 获取存储锁失败，写入未执行：\(ApplicationDiagnostics.error(error))")
            return false
        }
    }

    /// P1-C (v2.10.18): 覆盖写入前，把被覆盖槽位的「非空」旧内容整目录快照进 .trash，使覆盖写入也拥有
    /// 30 天回滚窗口（对齐 delete 的软删除），防止 AI 批量 write 时旧内容被永久覆盖。
    ///
    /// 相比 v2.10.17，本版本将备份操作移回了 storageLock 临界区，解决了并发写下备份撕裂或丢失的 P1。
    /// 依然保留毫秒精度去重逻辑，确保同秒内多次覆盖均有独立备份。
    ///
    /// 磁盘布局：单个槽位就是一个独立目录 baseDir/<specialSlotId>/<slot>/（含主体 + 全部附件），
    /// 整目录一次 copyItem 即可涵盖主体与附件。备份失败仅 NSLog、不阻断写入成功。
    private func backupSlotBeforeOverwriteIfNeeded(slot: Int, in specialSlotId: String) {
        backupSlotDirToTrash(slot: slot, in: specialSlotId, namePrefix: "slot_overwritten")
    }

    /// P1-1 / P1-3 (v2.10.34): 把指定槽位的「非空」旧内容整目录快照进 .trash，供【覆盖写】与【单槽
    /// clear】复用，使二者都拥有 30 天回滚窗口（对齐 delete 的软删除）。`namePrefix` 决定回收站条目
    /// 前缀（覆盖→`slot_overwritten`，清空→`slot_cleared`）；末段为 Double 秒时间戳，供 trashEntryDate()
    /// 统一识别与清理。必须在 storageLock 临界区内调用。备份失败仅 NSLog、不阻断调用方的破坏性操作。
    ///
    /// P1-3 (v2.10.34): 判空改用轻量 `SlotStorage.isSlotEmpty()`（只 stat / 枚举目录，不读 blob），不再
    /// 用 `get()` 把该槽所有 item_*/*.bin 与内联 base64 附件全量 Data(contentsOf:) 读进内存——后者仅为
    /// 拿一个 isEmpty 布尔，却对含大图 / 大内联附件的槽位每次覆盖 / 清空都产生一次与负载等大的瞬时
    /// 分配，批量覆盖大图时叠加内存尖峰。真正的备份是对【目录】做 cloneOrCopyItem，本不需要内容字节。
    private func backupSlotDirToTrash(slot: Int, in specialSlotId: String, namePrefix: String) {
        // 仅备份非空槽位（空槽不产生备份，避免污染回收站）。
        guard !slotStorage(for: specialSlotId).isSlotEmpty(slot) else { return }
        let slotDir = specialSlotDirectory(for: specialSlotId)
            .appendingPathComponent(String(slot))
        guard FileManager.default.fileExists(atPath: slotDir.path) else { return }
        let trashDir = baseDir.appendingPathComponent(".trash")
        try? FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
        // 命名 <prefix>_<specialSlotId>_<slot>_<秒.毫秒>：时间戳位于末段，与既有
        // deleted_<id>_<ts> / page_deleted_<id>_<ts> / slot_overwritten_<...> 命名风格一致，
        // 且末段为 Double 可被 trashEntryDate() 识别。
        var ts = Date().timeIntervalSince1970
        func target(_ ts: TimeInterval) -> URL {
            trashDir.appendingPathComponent(
                "\(namePrefix)_\(specialSlotId)_\(slot)_\(String(format: "%.3f", ts))")
        }
        var trashTarget = target(ts)
        while FileManager.default.fileExists(atPath: trashTarget.path) {
            ts += 0.001   // 同毫秒碰撞：递增 1ms 直至路径空闲，保证唯一且时间戳仍准确可解析。
            trashTarget = target(ts)
        }
        // A-5 (v2.10.31): use clonefile(2) copy-on-write instead of a physical copyItem.
        // The backup runs INSIDE the cross-process storageLock; a physical copy of a slot
        // holding a large file (hundreds of MB) blocked GUI/CLI/FSEvents for seconds on
        // every overwrite. `cloneOrCopyItem` clones in constant time on APFS and only falls
        // back to copyItem on filesystems without clone support.
        guard cloneOrCopyItem(at: slotDir, to: trashTarget) else {
            NSLog("[ClipSlots] 备份槽位旧内容到 .trash 失败（不阻断操作）"
                + " prefix=\(namePrefix) slot=\(slot) group=\(specialSlotId)")
            return
        }
        // P1-C: 备份路径上也适时触发一次清理，避免 GUI 长会话「只写不删」时 .trash 无界堆积到
        // 下一次删组/删页/启动才收敛。放到后台队列执行，不拖慢写入热路径。
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.cleanupTrash()
        }
    }

    @discardableResult
    public func clear(_ slot: Int, in specialSlotId: String) -> Bool {
        // P2-4 (v2.10.9): perform the content clear AND the index touch inside a
        // SINGLE withLock (mirroring set() in v2.10.8) so updatedAt and content can
        // never briefly disagree across an interleaving window. The touch is inlined
        // here (not via touchSpecialSlot) to keep both mutations in one lock scope.
        //
        // P2-4 (v2.10.16): 锁超时不再用 `try?` 静默吞掉——对齐 ST-4，超时记日志并返回 false，
        // 让调用方（GUI/CLI）能感知「清空」未生效，而非误以为成功。
        do {
            return try storageLock.withLock { () -> Bool in
                // STG-2 / P1-5 (v2.10.34): reject clear() on a group no longer in the index (deleted/ghost).
                // 此前只从闭包 return（Void），函数体随后仍无条件返回 true —— 被并发删除的 ghost 组上
                // clear 实际什么都没做却回报成功，与 set() 的 `return false` 语义不一致，会误导 CLI/AI。
                // 现让闭包返回 Bool，命中 ghost 组返回 false，如实反馈「未生效」。
                guard loadIndex().specialSlots.contains(where: { $0.id == specialSlotId }) else {
                    NSLog("[ClipSlots] STG-2: refusing clear() on group '\(specialSlotId)' not present in index (deleted/ghost); skipped")
                    return false
                }
                // P1-1 (v2.10.34): 单槽 clear 也接入 .trash 软删除备份（清空前对非空槽整目录快照进 .trash）。
                // `clip clear <slot>` 是无二次确认、AI 可直接调用的破坏性命令，此前是唯一未接入任何软删除
                // 的破坏性路径（覆盖写 / 清空整组 / 删组 / 删页均已备份），属契约违背式的永久丢失。补齐后
                // 拥有与它们一致的 30 天回滚窗口。备份失败仅 NSLog、不阻断清空。
                backupSlotDirToTrash(slot: slot, in: specialSlotId, namePrefix: "slot_cleared")
                slotStorage(for: specialSlotId).clear(slot)
                var index = loadIndex()
                if let idx = index.specialSlots.firstIndex(where: { $0.id == specialSlotId }) {
                    index.specialSlots[idx].updatedAt = Date()
                    try? saveIndex(index)
                }
                return true
            }
        } catch {
            NSLog("[ClipSlots] clear(slot:\(slot) in:\(specialSlotId)) 获取存储锁失败，清空未执行：\(ApplicationDiagnostics.error(error))")
            return false
        }
    }

    public func clearAllSlots(in specialSlotId: String) throws {
        if role == .canvasPrivate, specialSlotId == Self.unfiledGroupId {
            slotStorage(for: specialSlotId).finishPendingWritesBeforeMovingDirectory()
            try withCanvasProjectPrivateGroupDeletion(id: specialSlotId) { _ in }
            return
        }
        // P2-4 (v2.10.9): content wipe + index touch in ONE withLock (see clear()).
        try storageLock.withLock {
            // STG-2 (v2.10.66): mirror the guard already present in set()/clear()/setLabel().
            // clearAllSlots was the sole destructive entry lacking it. A caller (e.g. overwrite
            // import / "clear whole group") holding a groupId that was concurrently deleted by
            // another process (CLI delete-group) would otherwise fall through to
            // slotStorage(for:).clearAll(), whose non-invalidated instance recreates
            // special_slots/<deletedId>/ as an orphan/phantom directory not referenced by any
            // index — the exact "phantom group revival" the STG-2 invariant forbids. Reject it.
            guard loadIndex().specialSlots.contains(where: { $0.id == specialSlotId }) else {
                NSLog("[ClipSlots] STG-2: refusing clearAllSlots() on group '\(specialSlotId)' not present in index (deleted/ghost); skipped")
                return
            }
            // PK-1 (v2.10.30): overwrite-import and "clear whole group" previously routed
            // straight to SlotStorage.clearAll(), which physically removes the group's slot
            // directory with NO .trash backup — an unrecoverable data loss (e.g. importing a
            // .clipslotspack in overwrite mode wiped the entire target group forever). Snapshot
            // the whole group directory into .trash first (soft delete, 30-day recovery),
            // matching delete-group / overwrite-write semantics. A failed backup must
            // preserve the live contents, including the default project's private group.
            try backupGroupBeforeClearIfNeeded(specialSlotId: specialSlotId)
            // A-3 (v2.10.31): the group was just snapshotted above, so tell the low-level wipe
            // to skip its own (now defensive-only) `.trash` snapshot and avoid a duplicate entry.
            try slotStorage(for: specialSlotId).clearAll(backupToTrash: false)
            var index = loadIndex()
            if let idx = index.specialSlots.firstIndex(where: { $0.id == specialSlotId }) {
                index.specialSlots[idx].updatedAt = Date()
                try? saveIndex(index)
            }
        }
    }

    /// PK-1 (v2.10.30): snapshot an entire slot group's data directory into `.trash` before a
    /// destructive clearAll (overwrite import / clear-all-slots). Mirrors
    /// `backupSlotBeforeOverwriteIfNeeded` but at group granularity. Only backs up a group that
    /// actually has slot data on disk (skips empty groups to avoid polluting `.trash`). Must be
    /// called INSIDE `storageLock.withLock` so the snapshot is atomic w.r.t. concurrent writes.
    private func backupGroupBeforeClearIfNeeded(specialSlotId: String) throws {
        let groupDir = specialSlotDirectory(for: specialSlotId)
        guard FileManager.default.fileExists(atPath: groupDir.path) else { return }
        // Only back up if the group has at least one numeric slot dir (real content); a bare /
        // freshly-created group dir is not worth a .trash entry.
        let hasSlotData = try FileManager.default.contentsOfDirectory(
            at: groupDir, includingPropertiesForKeys: nil)
            .contains(where: { Int($0.lastPathComponent) != nil })
        guard hasSlotData else { return }
        let trashDir = baseDir.appendingPathComponent(".trash")
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
        // 命名 group_cleared_<specialSlotId>_<秒.毫秒>：末段为 Double 时间戳，可被 trashEntryDate() 识别、
        // 参与统一的保留期/条数清理。
        var ts = Date().timeIntervalSince1970
        func target(_ ts: TimeInterval) -> URL {
            trashDir.appendingPathComponent(
                "group_cleared_\(specialSlotId)_\(String(format: "%.3f", ts))")
        }
        var trashTarget = target(ts)
        while FileManager.default.fileExists(atPath: trashTarget.path) {
            ts += 0.001
            trashTarget = target(ts)
        }
        do {
            // A-2 (v2.10.31): clonefile(2) copy-on-write instead of physical copyItem — this
            // runs inside storageLock and a big group (e.g. 500MB) previously blocked all other
            // processes for seconds. Clone keeps the group dir in place (so SlotStorage.clearAll's
            // remove/recreate is unaffected) yet completes in constant time on APFS.
            guard cloneOrCopyItem(at: groupDir, to: trashTarget) else {
                throw CanvasPrivateGroupDeletionFailure(message: "清空整组前备份失败，原内容已保留",
                    recoveryPaths: [], rollbackErrors: [])
            }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.cleanupTrash()
            }
        }
    }

    public func getLabel(_ slot: Int, in specialSlotId: String) -> String? {
        slotStorage(for: specialSlotId).getLabel(slot)
    }

    @discardableResult
    public func setLabel(_ slot: Int, label: String?, in specialSlotId: String) -> Bool {
        do {
            try writeTitle(slot, label: label, in: specialSlotId)
            return true
        } catch {
            NSLog("[ClipSlots] setLabel(slot:\(slot) in:\(specialSlotId)) 获取存储锁失败，标签未更新：\(ApplicationDiagnostics.error(error))")
            return false
        }
    }

    /// One durable transaction commits the title, group timestamp, and optional history.
    /// Empty title files represent no custom label, avoiding a non-atomic remove step.
    public func writeTitle(_ slot: Int, label: String?, in groupID: String,
                           historyData: Data? = nil,
                           checkpoint: ((Int) throws -> Void)? = nil) throws {
        try storageLock.withLock(timeout: 0.15) {
            guard !storageLock.isDegraded else { throw AgentCanvasError.busy }
            var index = loadIndex()
            guard index.schemaVersion >= 2, !lastLoadDecodeFailed else {
                throw SpecialSlotStorageError.refusingToOverwriteWithEmptyIndex
            }
            guard let groupIndex = index.specialSlots.firstIndex(where: { $0.id == groupID }),
                  slot >= 1, slot <= (Self.isReservedGroupId(groupID) ? Self.unfiledCapacity : 10) else {
                throw AgentCanvasError.unavailable
            }
            let directory = specialSlotDirectory(for: groupID).appendingPathComponent(String(slot))
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("label.txt")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory), isDirectory.boolValue {
                throw AgentCanvasError.writeFailed
            }
            let normalized = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if historyData == nil, (getLabel(slot, in: groupID) ?? "") == normalized { return }
            index.specialSlots[groupIndex].updatedAt = Date()
            var files = [(live: file, data: Data(normalized.utf8)),
                         (live: baseDir.appendingPathComponent("index.json"), data: try JSONEncoder().encode(index))]
            if let historyData {
                let history = ClipSlotsPaths.undoDir.appendingPathComponent("history.json")
                try FileManager.default.createDirectory(at: history.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                files.append((live: history, data: historyData))
            }
            try SlotMoveDiskTransaction.commit([], checkpoint: checkpoint, metadataFiles: files)
            slotStorage(for: groupID).invalidateCache()
            SlotSearchChangeMonitor.shared.didWrite(group: specialSlotDirectory(for: groupID), slot: slot)
        }
    }

    public func snapshot(in specialSlotId: String) -> [Int: SlotContent] {
        slotStorage(for: specialSlotId).snapshot()
    }

    /// v2.9.15 (fix): invalidate the in-memory SlotContent caches of every open
    /// per-group SlotStorage so the next read re-loads from disk. Call this when an
    /// EXTERNAL process (the `clipslots` CLI) may have changed slot bodies on disk;
    /// otherwise the GUI keeps serving stale cached content (labels updated but body
    /// stuck at "空槽位 0 B", because getLabel reads disk directly while get() is
    /// cached). Invalidating ALL cached groups — not just the active one — also fixes
    /// the case where the user later switches to a group the CLI wrote to.
    public func invalidateContentCaches() {
        storageCacheLock.lock()
        let storages = Array(storageCache.values)
        storageCacheLock.unlock()
        for storage in storages {
            storage.invalidateCache()
        }
    }

    // MARK: - Source Update

    public func updateCurrentSpecialSlotSource(sourceType: SpecialSlotSourceType, sourcePath: String?,
                                              groupID: String? = nil) throws {
        try storageLock.withLock {
            var index = loadIndex()
            guard let idx = index.specialSlots.firstIndex(where: { $0.id == (groupID ?? index.currentSpecialSlotId) }) else {
                throw SpecialSlotError.specialSlotNotFound
            }
            index.specialSlots[idx].sourceType = sourceType
            index.specialSlots[idx].sourcePath = sourcePath
            index.specialSlots[idx].updatedAt = Date()
            try saveIndex(index)
        }
    }

    // MARK: - Settings

    public func updateSettings(_ transform: (inout SpecialSlotSettings) -> Void) throws {
        try storageLock.withLock {
            var index = loadIndex()
            transform(&index.settings)
            try saveIndex(index)
        }
    }

    // MARK: - Space Trash

    private var trashDirectory: URL { baseDir.appendingPathComponent(".trash", isDirectory: true) }

    private func commitSpaceDeletion(_ index: SpecialSlotIndex, origin: SlotPage, page: SlotPage?,
                                     groups: [SpecialSlot]) throws {
        let fm = FileManager.default
        let now = Date()
        let id = "space_\(UUID().uuidString)_\(Int(now.timeIntervalSince1970))"
        let archive = trashDirectory.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: archive, withIntermediateDirectories: true)
        let folders = groups.map(\.id).filter { fm.fileExists(atPath: specialSlotDirectory(for: $0).path) }
        let entry = SpaceTrashEntry(id: id, removedAt: now, page: page, originPage: origin, groups: groups,
                                    directoryIDs: Set(folders))
        do {
            try JSONEncoder().encode(entry).write(to: archive.appendingPathComponent("entry.json"), options: .atomic)
            try saveIndex(index)
        } catch {
            try? fm.removeItem(at: archive)
            throw error
        }
        // The record is durable before the index changes. A failed or interrupted
        // move leaves the original directory available for restoration.
        for group in groups {
            let live = specialSlotDirectory(for: group.id)
            guard fm.fileExists(atPath: live.path) else { continue }
            do { try fm.moveItem(at: live, to: archive.appendingPathComponent(group.id, isDirectory: true)) }
            catch { NSLog("[ClipSlots] Recovery directory move failed; original retained: \(ApplicationDiagnostics.error(error))") }
        }
    }

    public func spaceTrashEntries() -> [SpaceTrashEntry] {
        guard role == .main else { return [] }
        let index = loadIndex()
        let files = (try? FileManager.default.contentsOfDirectory(at: trashDirectory,
            includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return files.compactMap { url in
            guard let entry = spaceTrashRecord(url.lastPathComponent),
                  !spaceTrashEntryIsLive(entry, in: index)
            else { return nil }
            return entry
        }.sorted { ($0.removedAt, $0.id) > ($1.removedAt, $1.id) }
    }

    private func spaceTrashEntryIsLive(_ entry: SpaceTrashEntry, in index: SpecialSlotIndex) -> Bool {
        entry.groups.contains { group in index.specialSlots.contains { $0.id == group.id } }
            || (entry.page.map { page in index.pages.contains { $0.id == page.id } } ?? false)
    }

    /// Old archives contain raw slot folders but no page/group descriptors.
    /// Leave them in place so they can be inspected without guessing ownership.
    public func legacySpaceTrashLocation() -> URL? {
        guard role == .main,
              let names = try? FileManager.default.contentsOfDirectory(atPath: trashDirectory.path),
              names.contains(where: { name in
                  ["deleted_", "page_deleted_", "slot_cleared_", "group_cleared_", "slot_overwritten_"]
                      .contains(where: { name.hasPrefix($0) })
              }) else { return nil }
        return trashDirectory
    }

    public func restoreSpaceTrashEntry(id: String, allowedPageIDs: Set<String>) throws {
        try storageLock.withLock {
            guard role == .main, let entry = spaceTrashRecord(id), allowedPageIDs.contains(entry.pageID)
            else { throw SpaceTrashError.unavailable }
            var index = loadIndex()
            guard index.schemaVersion >= 2,
                  entry.groups.allSatisfy({ group in !index.specialSlots.contains { $0.id == group.id } })
            else { throw SpaceTrashError.conflict }
            if var page = entry.page {
                guard !index.pages.contains(where: { $0.id == page.id }) else { throw SpaceTrashError.conflict }
                page.name = restoredName(page.name, among: index.pages.map(\.name))
                var pages = index.pages.sorted { ($0.order, $0.id) < ($1.order, $1.id) }
                pages.insert(page, at: min(max(0, page.order), pages.count))
                for offset in pages.indices { pages[offset].order = offset }
                index.pages = pages
                index.specialSlots.append(contentsOf: entry.groups)
            } else {
                guard var group = entry.groups.first, index.pages.contains(where: { $0.id == group.pageId })
                else { throw SpaceTrashError.originalPageMissing }
                var siblings = index.specialSlots.filter { $0.pageId == group.pageId }
                    .sorted { ($0.order, $0.id) < ($1.order, $1.id) }
                guard siblings.count < index.settings.maxSpecialSlots else { throw SpaceTrashError.pageFull }
                group.name = restoredName(group.name, among: siblings.map(\.name))
                if !siblings.contains(where: { $0.id == group.parentGroupId }) { group.parentGroupId = nil }
                siblings.insert(group, at: min(max(0, group.order), siblings.count))
                for offset in siblings.indices { siblings[offset].order = offset }
                index.specialSlots.removeAll { $0.pageId == group.pageId }
                index.specialSlots.append(contentsOf: siblings)
            }

            let fm = FileManager.default
            let archive = trashDirectory.appendingPathComponent(id, isDirectory: true)
            var moves: [(archived: URL, live: URL)] = []
            do {
                for group in entry.groups {
                    let archived = archive.appendingPathComponent(group.id, isDirectory: true)
                    let live = specialSlotDirectory(for: group.id)
                    if fm.fileExists(atPath: archived.path) {
                        guard !fm.fileExists(atPath: live.path) else { throw SpaceTrashError.conflict }
                        try fm.moveItem(at: archived, to: live)
                        moves.append((archived, live))
                    } else if entry.directoryIDs.contains(group.id) {
                        guard fm.fileExists(atPath: live.path) else { throw SpaceTrashError.unavailable }
                    } else if fm.fileExists(atPath: live.path) {
                        throw SpaceTrashError.conflict
                    }
                }
                try saveIndex(index)
            } catch {
                // If a rollback is interrupted the recovery record still points
                // to the original IDs; it can recover any folders already moved.
                for move in moves.reversed() { try? fm.moveItem(at: move.live, to: move.archived) }
                throw error
            }
            for group in entry.groups { evictStorageCacheAndNotifyGroupDeletion(groupId: group.id) }
            try? fm.removeItem(at: archive)
        }
    }

    public func purgeSpaceTrashEntry(id: String, allowedPageIDs: Set<String>) throws {
        try storageLock.withLock {
            guard role == .main, !storageLock.isDegraded,
                  let entry = spaceTrashRecord(id), allowedPageIDs.contains(entry.pageID)
            else { throw SpaceTrashError.unavailable }
            // Do not use the fallback index for an irreversible operation.
            let index = try queue.sync { try decoder.decode(SpecialSlotIndex.self, from: Data(contentsOf: indexURL)) }
            guard index.schemaVersion >= 2, !spaceTrashEntryIsLive(entry, in: index)
            else { throw SpaceTrashError.conflict }
            let archive = trashDirectory.appendingPathComponent(id, isDirectory: true)
            let fm = FileManager.default
            for directory in [trashDirectory, archive] {
                let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink == false else { throw SpaceTrashError.conflict }
            }
            if entry.directoryIDs.contains(where: {
                !fm.fileExists(atPath: archive.appendingPathComponent($0).path)
                    && fm.fileExists(atPath: specialSlotDirectory(for: $0).path)
            }) {
                // A previously interrupted soft deletion may still have files in
                // the original directory. Restore can recover them; purge never removes live paths.
                throw SpaceTrashError.incompleteArchive
            }
            // Keep the record discoverable if removal fails partway through.
            for group in entry.groups {
                let folder = archive.appendingPathComponent(group.id, isDirectory: true)
                if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
            }
            try fm.removeItem(at: archive)
        }
    }

    private func spaceTrashRecord(_ id: String) -> SpaceTrashEntry? {
        let parts = id.split(separator: "_")
        guard parts.count == 3, parts[0] == "space", UUID(uuidString: String(parts[1])) != nil,
              Int(parts[2]) != nil else { return nil }
        let url = trashDirectory.appendingPathComponent(id, isDirectory: true).appendingPathComponent("entry.json")
        guard let data = try? Data(contentsOf: url), let entry = try? JSONDecoder().decode(SpaceTrashEntry.self, from: data),
              entry.id == id, entry.page == nil || entry.page?.id == entry.pageID,
              entry.page != nil || entry.groups.count == 1,
              entry.directoryIDs.isSubset(of: Set(entry.groups.map(\.id))),
              Set(entry.groups.map(\.id)).count == entry.groups.count,
              entry.groups.allSatisfy({ $0.pageId == entry.pageID && !Self.isReservedGroupId($0.id)
                  && !$0.id.isEmpty && !$0.id.hasPrefix(".") && !$0.id.contains("/") })
        else { return nil }
        return entry
    }

    private func restoredName(_ title: String, among existing: [String]) -> String {
        guard existing.contains(title) else { return title }
        for ordinal in 2...(existing.count + 2) {
            let suffix = " (\(ordinal))"
            let candidate = String(title.prefix(max(1, 30 - suffix.count))) + suffix
            if !existing.contains(candidate) { return candidate }
        }
        return title
    }

    // MARK: - Trash Auto-Cleanup (v2.9.5, Feature #1)

    /// Retention policy for `.trash` entries produced by delete-group / delete-page.
    /// An entry is removed when it is older than `trashRetentionDays`; after that,
    /// if more than `trashMaxEntries` still remain, the oldest surplus entries are
    /// removed too. Bounding BOTH age and count keeps the trash from growing without
    /// limit while still giving the user a generous recovery window.
    public static let trashRetentionDays = 30
    // v2.10.16: 回收站上限从 50 提升到 200。随着 write 覆盖也开始把旧内容备份进 .trash
    // （见 set() 的覆盖前备份），删除类操作产生的条目会更多，200 条给回滚留更充裕的空间。
    public static let trashMaxEntries = 200

    /// Extract the unix-second timestamp embedded in a trash entry directory name
    /// ("deleted_<id>_<ts>" / "page_deleted_<id>_<ts>"). Falls back to the entry's
    /// filesystem modification date, then `.distantPast` for un-parseable names.
    private func trashEntryDate(_ url: URL) -> Date {
        let name = url.lastPathComponent
        if let tsStr = name.split(separator: "_").last, let ts = TimeInterval(tsStr) {
            return Date(timeIntervalSince1970: ts)
        }
        if let mod = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date {
            return mod
        }
        return .distantPast
    }

    /// Prune stale entries from `.trash`. Never throws — a cleanup failure must not
    /// break the delete that triggered it. Runs on delete and at startup.
    public func cleanupTrash(retentionDays: Int = SpecialSlotStorage.trashRetentionDays,
                             maxEntries: Int = SpecialSlotStorage.trashMaxEntries) {
        // A GUI restore and a CLI startup may run together. Never prune a
        // recovery record while another process is moving its live folders.
        try? storageLock.withCancellableLock(timeout: 0.5, isCancelled: { false }) {
            pruneTrash(retentionDays: retentionDays, maxEntries: maxEntries)
        }
    }

    private func pruneTrash(retentionDays: Int, maxEntries: Int) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: trashDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return
        }

        // 1. Age-based pruning: drop anything older than the retention window.
        // P2-14 (v2.10.8): tolerate "already gone". Two processes (GUI + CLI, or two
        // CLI calls) can run cleanup concurrently and race on the SAME trash entry;
        // guard fileExists before removing and keep `try?` so a concurrent delete that
        // wins the race (NSFileNoSuchFileError) is ignored rather than surfacing a
        // pointless I/O error.
        let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86_400)
        var survivors: [(url: URL, date: Date)] = []
        var removed = 0
        for url in entries {
            let date = trashEntryDate(url)
            if date < cutoff {
                if fm.fileExists(atPath: url.path) {
                    try? fm.removeItem(at: url)
                }
                removed += 1
            } else {
                survivors.append((url, date))
            }
        }

        // 2. Count-based pruning: keep only the newest `maxEntries` survivors.
        if survivors.count > maxEntries {
            let sorted = survivors.sorted { $0.date > $1.date } // newest first
            for entry in sorted.dropFirst(maxEntries) {
                if fm.fileExists(atPath: entry.url.path) {
                    try? fm.removeItem(at: entry.url)
                }
                removed += 1
            }
        }

        if removed > 0 {
            NSLog("[ClipSlots] Trash auto-cleanup: removed \(removed) stale entr\(removed == 1 ? "y" : "ies")")
        }
    }

    // MARK: - Utilities

    private func specialSlotDirectory(for id: String) -> URL {
        baseDir.appendingPathComponent(id, isDirectory: true)
    }

    private func touchSpecialSlot(id: String) {
        // v2.9.4 (#4): touchSpecialSlot is non-throwing; swallow a lock timeout
        // via try? so a busy lock degrades to "not touched" rather than crashing.
        try? storageLock.withLock {
            var index = loadIndex()
            if let idx = index.specialSlots.firstIndex(where: { $0.id == id }) {
                index.specialSlots[idx].updatedAt = Date()
                try? saveIndex(index)
            }
        }
    }
}
