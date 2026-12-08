import Foundation

/// 项目索引的落盘存储（v2.13.0）。
///
/// 范式对齐 `CanvasStorage`：内存缓存 + `NSLock`、跨进程 `StorageLock` 保护落盘、`.atomic` 原子写、
/// 写前字节比对跳过无变化 IO。
///
/// 与画布文档的一处**关键差异**：画布文档坏了可以丢弃重建（派生资产），但项目索引坏了等于
/// **用户所有画布一起失踪** —— 画布文件还在盘上，只是没人知道它们的存在。所以这里解码失败时
/// 不走"丢弃重来"，而是**扫描 `projects/` 目录把孤儿项目捞回来**（见 `recovered`）。
public final class CanvasProjectStorage {

    public static let shared = CanvasProjectStorage()

    private let cacheLock = NSLock()
    private var cache: CanvasProjectIndex?

    private let rootOverride: URL?

    public struct DeletionFailure: Error, LocalizedError {
        public enum Stage: Equatable, Sendable { case save, validation, documents, privateContents, index }
        public let stage: Stage
        public let message: String
        public let recoveryPaths: [URL]
        public let rollbackErrors: [String]
        public var requiresRecovery: Bool { !rollbackErrors.isEmpty }
        public var errorDescription: String? { message }

        public init(stage: Stage, message: String, recoveryPaths: [URL] = [], rollbackErrors: [String] = []) {
            self.stage = stage
            self.message = message
            self.recoveryPaths = recoveryPaths
            self.rollbackErrors = rollbackErrors
        }
    }

    public enum DeletionError: Error {
        case notFound, lastProject, staleIndex
        case failed(DeletionFailure)
    }

    public struct DeletionReceipt {
        public let project: CanvasProject
        public let index: CanvasProjectIndex
        public let documentTrashURL: URL?
        public let privateContentsTrashURLs: [URL]
    }

    public struct TrashEntry: Codable, Identifiable {
        public let id: String
        public let project: CanvasProject
        public let deletedAt: Date
        fileprivate let document: String?
        fileprivate let contents: [String]
        fileprivate let isolatedContents: Bool
    }

    public struct TrashFailure: Error, LocalizedError {
        public let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    public init(rootOverride: URL? = nil) {
        self.rootOverride = rootOverride
    }

    public var dataRoot: URL { rootOverride ?? ClipSlotsPaths.dataRoot }

    private var canvasDir: URL {
        (rootOverride ?? ClipSlotsPaths.dataRoot).appendingPathComponent("canvas", isDirectory: true)
    }

    private var indexURL: URL {
        canvasDir.appendingPathComponent("projects.json")
    }

    private var projectTrash: URL { canvasDir.appendingPathComponent(".trash", isDirectory: true) }
    private var trashRecords: URL { projectTrash.appendingPathComponent(".records", isDirectory: true) }
    private var privateRoot: URL { canvasDir.appendingPathComponent("private_slots", isDirectory: true) }
    private var privateTrash: URL { privateRoot.appendingPathComponent(".trash", isDirectory: true) }

    /// 各项目画布文档的根目录。
    public var projectsDir: URL {
        canvasDir.appendingPathComponent("projects", isDirectory: true)
    }

    /// v2.12.x 及更早版本那份唯一的画布文档。
    private var legacyDocURL: URL {
        canvasDir.appendingPathComponent("canvas.json")
    }

    // MARK: - 读

    public func load() -> CanvasProjectIndex {
        cacheLock.lock()
        if let cached = cache {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        var loaded: CanvasProjectIndex? = nil
        var needsCommit = false
        if FileManager.default.fileExists(atPath: indexURL.path) {
            if let data = try? Data(contentsOf: indexURL) {
                loaded = try? JSONDecoder().decode(CanvasProjectIndex.self, from: data)
            }
            if loaded == nil {
                // 索引损坏：旁置备份，然后从目录结构把项目捞回来。**不能**直接回落到
                // `.initial` —— 那会让用户 5 个项目变成 1 个空的，而画布文件全都还在盘上。
                let corrupt = indexURL.appendingPathExtension("corrupt")
                try? FileManager.default.removeItem(at: corrupt)
                try? FileManager.default.moveItem(at: indexURL, to: corrupt)
                loaded = recovered()
                needsCommit = true
                NSLog("[ClipSlots][canvas] projects.json 损坏，已从目录结构恢复 \(loaded?.projects.count ?? 0) 个项目")
            }
        }

        let result = CanvasProjectIndex.normalized(loaded ?? migratedFromLegacy())
        // A fallback/recovered index is not cached until its first durable write succeeds.
        if loaded == nil || needsCommit {
            _ = save(result)
            return result
        }
        cacheLock.lock()
        if let cached = cache {
            cacheLock.unlock()
            return cached
        }
        cache = result
        cacheLock.unlock()
        return result
    }

    /// 没有索引时的初始状态：把 v2.12.x 那份唯一画布收成「默认项目」。
    ///
    /// 迁移用**拷贝**而不是移动：老文件留在原地当隐式备份。它只有几 KB，而"升级后画布空了"
    /// 是那种再也挽回不了用户信任的失败。
    private func migratedFromLegacy() -> CanvasProjectIndex {
        let index = CanvasProjectIndex.initial
        guard FileManager.default.fileExists(atPath: legacyDocURL.path) else { return index }
        let dest = docURL(projectId: CanvasProject.defaultId)
        guard !FileManager.default.fileExists(atPath: dest.path) else { return index }
        do {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: legacyDocURL, to: dest)
            NSLog("[ClipSlots][canvas] 已把 v2.12 的单画布迁移成默认项目（原文件保留为备份）")
        } catch {
            NSLog("[ClipSlots][canvas] 迁移旧画布失败（按空画布继续）：\(ApplicationDiagnostics.error(error))")
        }
        return index
    }

    /// 索引丢了但画布文件还在时，从 `projects/<id>/canvas.json` 反推项目列表。
    ///
    /// 名字已经无从得知（名字只存在索引里），用 id 前 8 位凑一个可辨认的占位名，让用户至少能
    /// 打开画布看见自己的东西，然后自己改名。
    private func recovered() -> CanvasProjectIndex {
        let fm = FileManager.default
        guard let ids = try? fm.contentsOfDirectory(atPath: projectsDir.path) else {
            return CanvasProjectIndex.initial
        }
        var projects: [CanvasProject] = []
        for id in ids.sorted() {
            guard !id.hasPrefix("."),
                  fm.fileExists(atPath: docURL(projectId: id).path) else { continue }
            let name = id == CanvasProject.defaultId
                ? CanvasProject.defaultName
                : "恢复的项目 \(id.prefix(8))"
            projects.append(CanvasProject(id: id, name: name))
        }
        guard !projects.isEmpty else { return CanvasProjectIndex.initial }
        return CanvasProjectIndex(projects: projects, activeProjectId: projects[0].id)
    }

    // MARK: - 写

    @discardableResult
    public func save(_ raw: CanvasProjectIndex) -> Bool {
        do {
            return try StorageLock.shared.withLock {
                try saveCommitting(raw)
                return true
            }
        } catch {
            return false
        }
    }

    /// The cache represents a committed index, never an attempted write.
    private func saveCommitting(_ raw: CanvasProjectIndex) throws {
        let index = CanvasProjectIndex.normalized(raw)
        let data = try JSONEncoder().encode(index)
        try FileManager.default.createDirectory(at: canvasDir, withIntermediateDirectories: true)
        if (try? Data(contentsOf: indexURL)) != data {
            try data.write(to: indexURL, options: .atomic)
        }
        cacheLock.lock()
        cache = index
        cacheLock.unlock()
    }

    public func invalidateCache() {
        cacheLock.lock()
        cache = nil
        cacheLock.unlock()
    }

    // MARK: - 路径

    /// 某个项目的画布文档路径。
    public func docURL(projectId: String) -> URL {
        projectsDir
            .appendingPathComponent(projectId, isDirectory: true)
            .appendingPathComponent("canvas.json")
    }

    /// Call after fencing document writes. The project index is the final visibility
    /// commit; a failed document/content move or index write restores the live paths.
    public func deleteProject(id: String, expected: CanvasProjectIndex,
                              privateStorage: SpecialSlotStorage) throws -> DeletionReceipt {
        guard let victim = expected.projects.first(where: { $0.id == id }) else {
            throw DeletionError.notFound
        }
        guard expected.canDelete(id) else { throw DeletionError.lastProject }
        guard privateStorage.role == .canvasPrivate, safeComponent(id),
              privateStorage.storageRoot.standardizedFileURL ==
                privateRoot.standardizedFileURL else {
            throw DeletionError.failed(.init(stage: .validation, message: "项目存储路径无效，未删除项目"))
        }
        // Manifest IO can acquire StorageLock, so drain it before taking that lock.
        privateStorage.slotStorage(for: victim.privateGroupId).finishPendingWritesBeforeMovingDirectory()
        return try StorageLock.shared.withLock {
            guard !StorageLock.shared.isDegraded else {
                throw DeletionError.failed(.init(stage: .validation, message: "存储锁不可用，未删除项目"))
            }
            let current: CanvasProjectIndex
            do {
                current = try JSONDecoder().decode(CanvasProjectIndex.self, from: Data(contentsOf: indexURL))
            } catch {
                throw DeletionError.failed(.init(stage: .validation, message: error.localizedDescription))
            }
            guard current.activeProjectId == expected.activeProjectId,
                  current.projects.sorted(by: { $0.id < $1.id }) == expected.projects.sorted(by: { $0.id < $1.id }) else {
                throw DeletionError.staleIndex
            }
            let next = CanvasProjectIndex.normalized(.init(
                projects: current.projects.filter { $0.id != id },
                activeProjectId: id == current.activeProjectId ? "" : current.activeProjectId))
            var documentTrash: URL?
            var stage = DeletionFailure.Stage.documents
            do {
                documentTrash = try moveProjectDocsToTrash(projectId: id)
                stage = .privateContents
                let trashID = UUID()
                return try privateStorage.withCanvasProjectPrivateGroupDeletion(
                    id: victim.privateGroupId, projectTrashID: trashID) { contentsTrash in
                    stage = .index
                    let entry = TrashEntry(id: trashID.uuidString, project: victim, deletedAt: Date(),
                        document: documentTrash?.lastPathComponent, contents: contentsTrash.map(\.lastPathComponent),
                        isolatedContents: true)
                    try writeTrashRecord(entry)
                    do { try saveCommitting(next) }
                    catch {
                        try? FileManager.default.removeItem(at: recordURL(entry.id))
                        throw error
                    }
                    return DeletionReceipt(project: victim, index: next,
                        documentTrashURL: documentTrash, privateContentsTrashURLs: contentsTrash)
                }
            } catch {
                var paths: [URL] = []
                var rollbackErrors: [String] = []
                if let failure = error as? SpecialSlotStorage.CanvasPrivateGroupDeletionFailure {
                    paths += failure.recoveryPaths
                    rollbackErrors += failure.rollbackErrors
                }
                if let documentTrash {
                    do {
                        try FileManager.default.moveItem(at: documentTrash,
                            to: projectsDir.appendingPathComponent(id, isDirectory: true))
                    } catch {
                        paths.append(documentTrash)
                        rollbackErrors.append(error.localizedDescription)
                    }
                }
                throw DeletionError.failed(.init(stage: stage, message: error.localizedDescription,
                    recoveryPaths: paths, rollbackErrors: rollbackErrors))
            }
        }
    }

    // MARK: - Project trash

    public func trashEntries() throws -> [TrashEntry] {
        try StorageLock.shared.withLock { try readTrash(live: committedIndex()) }
    }

    /// Resolve IDs again under the same lock as the live index. The caller never supplies file paths.
    @discardableResult
    public func restoreTrashEntry(id: String, privateStorage: SpecialSlotStorage) throws -> CanvasProjectIndex {
        privateStorage.slotStorage(for: SpecialSlotStorage.unfiledGroupId)
            .finishPendingWritesBeforeMovingDirectory()
        return try StorageLock.shared.withLock {
            let current = try committedIndex()
            guard !StorageLock.shared.isDegraded, privateStorage.role == .canvasPrivate,
                  privateStorage.storageRoot.standardizedFileURL.path == privateRoot.standardizedFileURL.path
            else { throw TrashFailure("无法锁定项目存储，请重试。") }
            let entry = try findTrashEntry(id, live: current)
            let fm = FileManager.default
            guard !fm.fileExists(atPath: purgeURL(id).path) else { throw TrashFailure("此项目已开始彻底删除。") }
            let project = entry.project
            let moves = try archivedPaths(entry).map { source -> (URL, URL) in
                if source.deletingLastPathComponent().path == projectTrash.path {
                    return (source, docURL(projectId: project.id).deletingLastPathComponent())
                }
                let dest = source.lastPathComponent.hasPrefix("undo_stash_")
                    ? privateRoot.appendingPathComponent(".canvas_undo") : privateRoot
                return (source, dest.appendingPathComponent(project.privateGroupId))
            }
            for (source, destination) in moves {
                guard isRealDirectory(source) else { throw TrashFailure("部分项目文件已不在回收站，未恢复项目。") }
                let parent = destination.deletingLastPathComponent()
                guard !fm.fileExists(atPath: parent.path) || isRealDirectory(parent) else {
                    throw TrashFailure("项目的原位置无效，未恢复项目。")
                }
                if fm.fileExists(atPath: destination.path) {
                    guard destination.lastPathComponent == SpecialSlotStorage.unfiledGroupId,
                          destination.deletingLastPathComponent().path == privateRoot.path,
                          isRealDirectory(destination), try fm.contentsOfDirectory(atPath: destination.path).isEmpty
                    else { throw TrashFailure("项目的原位置已有数据，未覆盖。") }
                }
            }
            let privateIndex = privateStorage.loadIndex()
            guard privateIndex.schemaVersion >= 2 else { throw TrashFailure("项目私有素材索引无法读取。") }
            var moved: [(URL, URL)] = [], removedEmpty: [URL] = [], createdGroup = false
            var restored = project
            restored.name = CanvasProject.uniqueName(base: project.name, existing: current.projects.map(\.name))
            var next = current
            next.projects.append(restored)
            do {
                for (source, destination) in moves {
                    try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: destination.path) {
                        // rmdir refuses to remove a directory if a writer has added content.
                        guard rmdir(destination.path) == 0 else { throw TrashFailure("项目原位置正在使用，请重试。") }
                        removedEmpty.append(destination)
                    }
                    try fm.moveItem(at: source, to: destination)
                    moved.append((source, destination))
                }
                createdGroup = !privateIndex.specialSlots.contains { $0.id == project.privateGroupId }
                try privateStorage.ensureReservedGroup(id: project.privateGroupId, name: project.privateGroupName)
                try saveCommitting(next)
            } catch {
                var rollbackFailed = false
                if createdGroup {
                    do { try privateStorage.saveIndex(privateIndex) } catch { rollbackFailed = true }
                }
                for (source, destination) in moved.reversed() {
                    do { try fm.moveItem(at: destination, to: source) } catch { rollbackFailed = true }
                }
                let group = privateRoot.appendingPathComponent(project.privateGroupId)
                if createdGroup && !moved.contains(where: { $0.1.path == group.path }) { _ = rmdir(group.path) }
                for dir in removedEmpty {
                    do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) } catch { rollbackFailed = true }
                }
                if rollbackFailed { throw TrashFailure("恢复未完成。部分文件未能归回回收站，请保留现有文件。") }
                throw error
            }
            try? fm.removeItem(at: recordURL(id))
            if entry.isolatedContents { _ = rmdir(archiveRoot(entry).path) }
            privateStorage.invalidateContentCaches()
            return next
        }
    }

    public func purgeTrashEntry(id: String) throws {
        try StorageLock.shared.withLock {
            let current = try committedIndex()
            guard !StorageLock.shared.isDegraded else { throw TrashFailure("无法锁定项目存储，请重试。") }
            let entry = try findTrashEntry(id, live: current)
            let fm = FileManager.default
            let stage = purgeURL(id)
            // Persist a legacy entry before detaching its only discoverable directory.
            try writeTrashRecord(entry)
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            guard isRealDirectory(stage) else { throw TrashFailure("回收目录无效。") }
            // A retry finishes any moves left by an interrupted purge. Nothing outside the
            // project archives is eligible, even if another project has the same name.
            let paths = try archivedPaths(entry)
            for (index, source) in paths.enumerated() where fm.fileExists(atPath: source.path) {
                guard isRealDirectory(source) else { throw TrashFailure("回收目录无效。") }
                try fm.moveItem(at: source, to: stage.appendingPathComponent(String(index)))
            }
            try fm.removeItem(at: stage)
            try fm.removeItem(at: recordURL(id))
            if entry.isolatedContents { _ = rmdir(archiveRoot(entry).path) }
        }
    }

    private func committedIndex() throws -> CanvasProjectIndex {
        if !FileManager.default.fileExists(atPath: indexURL.path) { return load() }
        return try JSONDecoder().decode(CanvasProjectIndex.self, from: Data(contentsOf: indexURL))
    }

    private func recordURL(_ id: String) -> URL { trashRecords.appendingPathComponent(id + ".json") }
    private func purgeURL(_ id: String) -> URL { trashRecords.appendingPathComponent(".purging-" + id) }

    private func writeTrashRecord(_ entry: TrashEntry) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: trashRecords, withIntermediateDirectories: true)
        guard isRealDirectory(trashRecords), isRealDirectory(projectTrash) else { throw TrashFailure("回收目录无效。") }
        try JSONEncoder().encode(entry).write(to: recordURL(entry.id), options: .atomic)
    }

    private func isRealDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink == false
    }

    private func safeComponent(_ value: String) -> Bool {
        !value.isEmpty && !value.hasPrefix(".") && !value.contains("/") && !value.contains("\\")
            && !value.utf8.contains(0)
    }

    private func archiveRoot(_ entry: TrashEntry) -> URL {
        entry.isolatedContents ? privateTrash.appendingPathComponent(".project-" + entry.id) : privateTrash
    }

    private func archivedPaths(_ entry: TrashEntry) throws -> [URL] {
        let group = entry.project.privateGroupId
        guard safeComponent(entry.id), safeComponent(entry.project.id),
              entry.document.map({ safeComponent($0) && $0.hasPrefix(entry.project.id + "-") }) ?? true,
              entry.contents.allSatisfy({ privateArchiveDate($0, group: group) != nil }),
              !entry.isolatedContents || UUID(uuidString: entry.id) != nil,
              isRealDirectory(canvasDir), isRealDirectory(projectTrash),
              entry.contents.isEmpty || (isRealDirectory(privateRoot) && isRealDirectory(privateTrash)
                && isRealDirectory(archiveRoot(entry))) else {
            throw TrashFailure("回收目录无效。")
        }
        return (entry.document.map { [projectTrash.appendingPathComponent($0)] } ?? [])
            + entry.contents.map { archiveRoot(entry).appendingPathComponent($0) }
    }

    private func findTrashEntry(_ id: String, live: CanvasProjectIndex) throws -> TrashEntry {
        guard safeComponent(id), let entry = try readTrash(live: live).first(where: { $0.id == id })
        else { throw TrashFailure("项目已不在回收站。") }
        return entry
    }

    private func privateArchiveDate(_ name: String, group: String) -> TimeInterval? {
        guard safeComponent(name) else { return nil }
        let prefix = group == SpecialSlotStorage.unfiledGroupId ? "group_cleared" : "deleted"
        for kind in [prefix, "undo_stash"] {
            let start = "\(kind)_\(group)_"
            if name.hasPrefix(start), let time = TimeInterval(name.dropFirst(start.count)), time.isFinite { return time }
        }
        return nil
    }

    private func readTrash(live: CanvasProjectIndex) throws -> [TrashEntry] {
        let fm = FileManager.default
        let active = Set(live.projects.map(\.id))
        let records: [TrashEntry]
        if fm.fileExists(atPath: trashRecords.path) {
            guard isRealDirectory(trashRecords), isRealDirectory(projectTrash) else { throw TrashFailure("回收目录无效。") }
            records = try fm.contentsOfDirectory(at: trashRecords, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                .compactMap { url in
                    guard url.pathExtension == "json",
                          let data = try? Data(contentsOf: url),
                          let entry = try? JSONDecoder().decode(TrashEntry.self, from: data),
                          safeComponent(entry.id), url.lastPathComponent == recordURL(entry.id).lastPathComponent
                    else { return nil }
                    return entry
                }
        } else { records = [] }
        let knownDocs = Set(records.compactMap(\.document))
        let knownContents = Set(records.filter { !$0.isolatedContents }.flatMap(\.contents))
        var result = records.filter { !active.contains($0.project.id) }
        if isRealDirectory(projectTrash) {
            let docs = try fm.contentsOfDirectory(at: projectTrash, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            let archives = isRealDirectory(privateRoot) && isRealDirectory(privateTrash)
                ? (try? fm.contentsOfDirectory(atPath: privateTrash.path)) ?? [] : []
            // Older versions stored no project title or receipt. Recognize only their
            // UUID/default directory format; never claim unrelated slot backups.
            let parsed: [(String, String, TimeInterval)] = docs.compactMap { url in
                let name = url.lastPathComponent
                let id = name.hasPrefix("default-") ? CanvasProject.defaultId : String(name.prefix(36))
                guard id == CanvasProject.defaultId || UUID(uuidString: id) != nil,
                      name.hasPrefix(id + "-"), isRealDirectory(url),
                      let stamp = name.dropFirst(id.count + 1).split(separator: "-").first.flatMap({ TimeInterval($0) }),
                      stamp.isFinite, stamp > 0 else { return nil }
                return (name, id, stamp)
            }
            for (name, id, stamp) in parsed where !active.contains(id) && !knownDocs.contains(name) {
                let date = Date(timeIntervalSince1970: stamp)
                let label = id == CanvasProject.defaultId ? CanvasProject.defaultName : "已删除的项目 \(id.prefix(8))"
                let project = CanvasProject(id: id, name: label, createdAt: date, updatedAt: date)
                let candidates = archives.filter { item in
                    guard !knownContents.contains(item), let time = privateArchiveDate(item, group: project.privateGroupId)
                    else { return false }
                    return time >= stamp && time < stamp + 1
                        && parsed.filter { $0.1 == id && time >= $0.2 && time < $0.2 + 1 }.count == 1
                }
                let contents = candidates.filter { candidate in
                    candidates.filter { $0.hasPrefix("undo_stash_") == candidate.hasPrefix("undo_stash_") }.count == 1
                }
                result.append(TrashEntry(id: "legacy-" + name, project: project, deletedAt: date,
                                         document: name, contents: contents, isolatedContents: false))
            }
        }
        return result.sorted { $0.deletedAt != $1.deletedAt ? $0.deletedAt > $1.deletedAt : $0.id < $1.id }
    }

    /// 删项目时把它的画布文档目录移进 `.trash`（软删除，与槽位删组同一套语义）。
    ///
    /// 刻意不用 `removeItem`：项目里可能攒了几十个节点的布局，误删一次是不可逆的。
    /// 槽位内容那边由调用方负责删它的私有组（同样进 `.trash`）。
    @discardableResult
    public func trashProjectDocs(projectId: String) -> Bool {
        do {
            _ = try StorageLock.shared.withLock { try moveProjectDocsToTrash(projectId: projectId) }
            return true
        } catch {
            NSLog("[ClipSlots][canvas] 删项目时移动画布文档失败：\(ApplicationDiagnostics.error(error))")
            return false
        }
    }

    private func moveProjectDocsToTrash(projectId: String) throws -> URL? {
        let fm = FileManager.default
        let dir = projectsDir.appendingPathComponent(projectId, isDirectory: true)
        guard fm.fileExists(atPath: dir.path) else { return nil }
        let trash = canvasDir.appendingPathComponent(".trash", isDirectory: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        guard isRealDirectory(canvasDir), isRealDirectory(projectsDir),
              isRealDirectory(trash), isRealDirectory(dir) else { throw TrashFailure("项目回收目录无效。") }
        let stamp = Int(Date().timeIntervalSince1970)
        var dest = trash.appendingPathComponent("\(projectId)-\(stamp)", isDirectory: true)
        var bump = 1
        while fm.fileExists(atPath: dest.path) {
            dest = trash.appendingPathComponent("\(projectId)-\(stamp)-\(bump)", isDirectory: true)
            bump += 1
        }
        try fm.moveItem(at: dir, to: dest)
        return dest
    }
}
