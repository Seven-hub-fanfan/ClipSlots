import Foundation
import ClipSlotsKit
import CryptoKit

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let environment = ProcessInfo.processInfo.environment
precondition(environment["CLIPSLOTS_DATA_DIR"] == root.appendingPathComponent("data").path)
precondition(environment["CLIPSLOTS_CONFIG_PATH"] == root.appendingPathComponent("config.toml").path)
let fm = FileManager.default
let storage = SpecialSlotStorage.shared
var checks: [[String: Any]] = []
func record(_ name: String, _ body: () throws -> Bool) {
    do { checks.append(["case": name, "passed": try body()]) }
    catch { checks.append(["case": name, "passed": false, "error": error.localizedDescription]) }
}
func rejects(_ body: () throws -> Void) -> Bool {
    do { try body(); return false } catch { return true }
}
func importFile(_ url: URL, limit: Int = 10, append: Bool = false) throws -> PackImportResult {
    try PackImporter(maxChildSlots: limit).importPack(from: url,
        resolvePageConflict: { _ in append ? .append : .overwrite },
        resolveGroupConflict: { _, _ in .overwrite })
}
func contents(_ group: String) -> Bool {
    let content = storage.get(1, in: group)
    return content.items.first?.first?.data == Data("正文 100% %@ 中文".utf8) &&
        storage.getLabel(1, in: group) == "用户标题" &&
        content.attachments.count == 2 &&
        content.attachments[0].resolveData() == Data("附件完整性".utf8) &&
        content.attachments[1].resolveData() == Data()
}
func importTempDirectories() throws -> Set<String> {
    Set(try fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path)
        .filter { $0.hasPrefix("clipslotspack_in_") })
}

#if !BASELINE
func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
if let samples = environment["CLIPSLOTS_COMPRESSION_SAMPLES"] {
    let specs = try JSONDecoder().decode([[String: String]].self, from: Data(contentsOf: URL(fileURLWithPath: samples)))
    var results: [[String: Any]] = []
    let page = try storage.createPage(name: "Compression benchmark", withDefaultGroup: false).page
    let group = try storage.createSpecialSlot(name: "Real samples", pageId: page.id)
    let exporter = PackExporter(maxChildSlots: 1, appVersion: "2.17.192")
    for spec in specs {
        let path = URL(fileURLWithPath: spec["path"]!)
        let bytes = try Data(contentsOf: path)
        let originalHash = sha256(bytes)
        var content = SlotContent()
        content.attachments = [.init(name: spec["name"]!, type: .file, path: path.path)]
        precondition(storage.set(1, content: content, in: group.id))
        for level in PackCompressionLevel.allCases {
            let selection = PackExportSelection(pages: [.init(page: page, groups: [group])], compression: level)
            let destination = root.appendingPathComponent("\(spec["id"]!)-\(level.rawValue).clipslotspack")
            let start = Date()
            let result = try exporter.export(selection, to: destination)
            let elapsed = Date().timeIntervalSince(start)
            precondition(result.failedAttachments.isEmpty)
            let imported = try importFile(destination, limit: 1)
            storage.invalidateContentCaches()
            let restored = storage.get(1, in: group.id).attachments.first
            precondition(imported.errors.isEmpty && restored?.name == spec["name"]!)
            precondition(restored?.resolveData().map(sha256) == originalHash)
            let unchangedSourceHash = sha256(try Data(contentsOf: path))
            precondition(unchangedSourceHash == originalHash)
            results.append(["sample": spec["id"]!, "name": spec["name"]!, "mode": level.rawValue,
                "rawBytes": bytes.count, "archiveBytes": result.archiveBytes, "seconds": elapsed,
                "sourceSHA256": originalHash, "restoredSHA256": originalHash,
                "archive": destination.path, "lossless": true])
        }
    }
    let remaining = try importTempDirectories()
    precondition(remaining.isEmpty)
    try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
        .write(to: root.appendingPathComponent("benchmark.json"))
    print("Real-file compression benchmark: \(results.count) lossless round trips passed")
    exit(0)
}
#endif

let page = try storage.createPage(name: "Transfer", withDefaultGroup: false).page
let group = try storage.createSpecialSlot(name: "Media", pageId: page.id)
try storage.updateGroupAppearances([(group.id, "star.fill", "#6B8A77")])
let empty = root.appendingPathComponent("empty.txt")
try Data().write(to: empty)
var content = SlotContent()
content.items = [[PasteboardItem(type: "public.utf8-plain-text", data: Data("正文 100% %@ 中文".utf8))]]
content.attachments = [.init(name: "资料.txt", type: .file, data: Data("附件完整性".utf8)),
                       .init(name: "empty.txt", type: .file, path: empty.path)]
precondition(storage.set(1, content: content, in: group.id))
precondition(storage.setLabel(1, label: "用户标题", in: group.id))
precondition(storage.setLabel(10, label: "Only label", in: group.id))
let freshGroup = storage.loadIndex().specialSlots.first { $0.id == group.id }!
let selection = PackExportSelection(pages: [.init(page: page, groups: [freshGroup])])
let exporter = PackExporter(maxChildSlots: 10, appVersion: "2.17.108")
let source = root.appendingPathComponent("source.clipslotspack")
var progress: [(Int, Int)] = []
let exported = try exporter.export(selection, to: source) { done, total, _ in progress.append((done, total)) }
record("zero-byte attachment exported") { exported.failedAttachments.isEmpty }
record("export progress counts label-only slot") { progress.contains { $0 == 2 && $1 == 2 } }
record("empty selection rejected") {
    rejects { try exporter.export(PackExportSelection(pages: []), to: source) }
}
record("existing destination remains valid after overwrite") {
    try exporter.export(selection, to: source)
    return try PackImporter(maxChildSlots: 10).readManifest(from: source).pages[0].slotCount == 2
}
let directory = root.appendingPathComponent("destination-directory.clipslotspack")
try fm.createDirectory(at: directory, withIntermediateDirectories: false)
try Data("preserve".utf8).write(to: directory.appendingPathComponent("sentinel"))
record("failed destination replacement preserves original") {
    let failed = rejects { try exporter.export(selection, to: directory) }
    return failed && fm.fileExists(atPath: directory.appendingPathComponent("sentinel").path)
}
let fixture = Process()
fixture.executableURL = URL(fileURLWithPath: "/usr/bin/env")
fixture.arguments = ["python3", CommandLine.arguments[2], root.path]
try fixture.run()
fixture.waitUntilExit()
precondition(fixture.terminationStatus == 0)

var renamed: [URL] = []
for name in ["renamed.clipslotspack", "UPPER.CLIPSLOTSPACK", "中文 空格.clipslotspack",
             "no-extension", "renamed.zip", "scene [final].bin", "scene *.bin", "scene ?.bin",
             "-leading.bin", "emoji 🎨.bin", "percent%20 #.bin", "multi.part.final.dat",
             "改名\n换行.bin"] {
    let url = root.appendingPathComponent(name)
    try fm.copyItem(at: source, to: url)
    renamed.append(url)
    record("renamed roundtrip: \(name)") {
        let result = try importFile(url)
        return result.importedSlots == 2 && result.errors.isEmpty && contents(group.id)
    }
}
record("relative path roundtrip") {
    let url = URL(fileURLWithPath: "source.clipslotspack", relativeTo: root)
    return try importFile(url).importedSlots == 2 && contents(group.id)
}
record("moved nested directory roundtrip") {
    let destination = root.appendingPathComponent("folder/moved package.bin")
    try fm.copyItem(at: source, to: destination)
    return try importFile(destination).importedSlots == 2 && contents(group.id)
}
record("new group retains icon and color") {
    let before = Set(storage.loadIndex().specialSlots.map(\.id))
    _ = try importFile(source, append: true)
    let imported = storage.loadIndex().specialSlots.first { !before.contains($0.id) && $0.name == "Media" }
    return imported?.icon == "star.fill" && imported?.colorHex == "#6B8A77"
}
for name in ["legacy-slot-scan", "legacy-page-fallback", "legacy-no-thumbnail", "zip64"] {
    record(name) { try importFile(root.appendingPathComponent(name + ".bin")).importedSlots == 2 }
}
for name in ["corrupt-slot", "missing-attachment", "unsupported-version", "bad-count",
             "duplicate-page", "duplicate-slot", "bad-slot-number", "missing-thumbnail",
             "parent-path", "absolute-path", "newline-path", "case-collision",
             "file-directory-collision", "oversize-json", "symlink", "truncated", "crc-mismatch"] {
    record("reject and preserve: \(name)") {
        let ids = Set(storage.loadIndex().specialSlots.map(\.id))
        let original = storage.get(1, in: group.id).contentId
        let failed = rejects { _ = try importFile(root.appendingPathComponent(name + ".bin")) }
        return failed && ids == Set(storage.loadIndex().specialSlots.map(\.id)) &&
            original == storage.get(1, in: group.id).contentId
    }
}
record("smaller slot configuration rejects instead of truncating") {
    rejects { _ = try importFile(source, limit: 5) }
}
record("larger slot configuration compatible") { try importFile(source, limit: 20).importedSlots == 2 }
record("page skip preserves data") {
    let before = try importTempDirectories()
    let result = try PackImporter(maxChildSlots: 10).importPack(from: source,
        resolvePageConflict: { _ in .skip }, resolveGroupConflict: { _, _ in .skip })
    let after = try importTempDirectories()
    return result.importedSlots == 0 && contents(group.id) && after == before
}
record("group skip preserves data") {
    let before = try importTempDirectories()
    let result = try PackImporter(maxChildSlots: 10).importPack(from: source,
        resolvePageConflict: { _ in .overwrite }, resolveGroupConflict: { _, _ in .skip })
    let after = try importTempDirectories()
    return result.skippedGroups == 1 && result.importedSlots == 0 && contents(group.id) && after == before
}
record("long unicode attachment filename roundtrip") {
    var value = SlotContent()
    let name = String(repeating: "资料", count: 40) + ".txt"
    value.attachments = [.init(name: name, type: .file, data: Data("long filename".utf8))]
    guard storage.set(2, content: value, in: group.id) else { return false }
    let pack = root.appendingPathComponent("long-name.bin")
    try exporter.export(selection, to: pack)
    _ = try importFile(pack)
    let attachment = storage.get(2, in: group.id).attachments.first
    return attachment?.name == name && attachment?.resolveData() == Data("long filename".utf8)
}
#if !BASELINE
record("a clean library has no persistent extraction directory after importing") {
    !fm.fileExists(atPath: ClipSlotsPaths.dataRoot.appendingPathComponent("imported_attachments").path)
}
record("repeated imports remove extraction and leave the old import pool alone") {
    let pool = ClipSlotsPaths.dataRoot.appendingPathComponent("imported_attachments")
    try fm.createDirectory(at: pool, withIntermediateDirectories: true)
    let existing = pool.appendingPathComponent("existing-legacy-file.txt")
    let legacyBytes = Data("keep historical file".utf8)
    try legacyBytes.write(to: existing)
    let poolBefore = try fm.contentsOfDirectory(atPath: pool.path).sorted()
    let tempBefore = try importTempDirectories()
    let packBytes = try Data(contentsOf: source)
    // The originally exported empty file is no longer empty. Imported bytes
    // and paste must still come from the pack, not from this local path.
    try Data("changed after export".utf8).write(to: empty)
    defer { try? Data().write(to: empty) }
    for _ in 0..<3 {
        guard try importFile(source).importedSlots == 2, contents(group.id) else { return false }
        storage.invalidateContentCaches()
        let attachments = storage.get(1, in: group.id).attachments
        let managed = ClipSlotsPaths.specialSlots.appendingPathComponent(group.id)
            .appendingPathComponent("1/attachments").path
        guard attachments.count == 2, attachments.allSatisfy({
            $0.path == nil && $0.originalPath == nil &&
            $0.storageFileURL?.deletingLastPathComponent().path == managed
        }), let pasted = attachments[1].materializedFileURL(),
            pasted.lastPathComponent == "empty.txt", try Data(contentsOf: pasted).isEmpty else { return false }
    }
    return try fm.contentsOfDirectory(atPath: pool.path).sorted() == poolBefore &&
        Data(contentsOf: existing) == legacyBytes && Data(contentsOf: source) == packBytes &&
        importTempDirectories() == tempBefore
}
record("larger attachment and text bytes survive extraction cleanup and re-export") {
    let payload = root.appendingPathComponent("large-sample.bin")
    try Data("pack-media".utf8).write(to: payload)
    let handle = try FileHandle(forWritingTo: payload)
    try handle.truncate(atOffset: 24 * 1024 * 1024)
    try handle.close()
    var media = SlotContent()
    media.attachments = [
        .init(name: "large-sample.bin", type: .file, path: payload.path),
        .init(name: "notes.txt", type: .text, data: Data("内嵌文本".utf8))
    ]
    guard storage.set(4, content: media, in: group.id) else { return false }
    let largePack = root.appendingPathComponent("with-media.clipslotspack")
    let secondPack = root.appendingPathComponent("with-media-reexported.clipslotspack")
    let before = try importTempDirectories()
    try exporter.export(selection, to: largePack)
    _ = try importFile(largePack)
    try fm.removeItem(at: payload)
    let exportedAgain = try exporter.export(selection, to: secondPack)
    _ = try importFile(secondPack)
    storage.invalidateContentCaches()
    let stored = storage.get(4, in: group.id).attachments
    guard stored.count == 2, let bytes = stored[0].storageFileURL else { return false }
    let reopened = try FileHandle(forReadingFrom: bytes)
    defer { try? reopened.close() }
    let fileSize = try bytes.resourceValues(forKeys: [.fileSizeKey]).fileSize
    let header = try reopened.read(upToCount: 10)
    return try exportedAgain.failedAttachments.isEmpty && fileSize == 24 * 1024 * 1024 &&
        header == Data("pack-media".utf8) && stored[1].resolveTextString() == "内嵌文本" &&
        importTempDirectories() == before
}
record("missing required attachment source cannot replace existing slot data") {
    let before = storage.get(1, in: group.id)
    var replacement = SlotContent()
    let attachment = SlotContent.SlotAttachment(name: "missing.data", type: .file)
    replacement.attachments = [attachment]
    let missing = root.appendingPathComponent("absent.dat")
    guard !storage.set(1, content: replacement, in: group.id, attachmentSources: [attachment.id: missing]) else {
        return false
    }
    storage.invalidateContentCaches()
    return storage.get(1, in: group.id).contentId == before.contentId && contents(group.id)
}
record("multi-selection recognizes every renamed pack") {
    PackImportSelection.classify(renamed, maxChildSlots: 10).allSatisfy {
        if case .pack = $0 { return true }; return false
    }
}
record("mixed selection preserves order and ordinary files") {
    let items = PackImportSelection.classify([renamed[0], root.appendingPathComponent("ordinary.txt"),
        renamed[3], root.appendingPathComponent("ordinary.zip"), root.appendingPathComponent("folder"),
        root.appendingPathComponent("fake.clipslotspack"), root.appendingPathComponent("unsupported-version.bin")],
        maxChildSlots: 10)
    return items.map {
        switch $0 { case .pack: return "pack"; case .file: return "file"; case .invalid: return "invalid" }
    } == ["pack", "file", "pack", "file", "file", "invalid", "invalid"]
}
record("unrelated ZIP manifest remains an ordinary attachment") {
    let items = PackImportSelection.classify([root.appendingPathComponent("ordinary-manifest.zip")], maxChildSlots: 10)
    if case .file = items[0] { return true }
    return false
}
record("expansion budget rejects before writing") {
    rejects { try PackArchive.read(source, limits: .init(expandedBytes: 100)) }
}
record("entry budget rejects before writing") {
    rejects { try PackArchive.read(source, limits: .init(entries: 2)) }
}
record("default export chooses maximum compression") { selection.compression == .maximum }
let textBytes = Data((0..<7000).map { "槽位记录 \($0 % 127)：标题、正文与无损原文件，分组编号 \($0 % 19)。\n" }.joined().utf8)
var generator: UInt64 = 0x1234567890abcdef
let randomBytes = Data((0..<131072).map { _ -> UInt8 in
    generator ^= generator << 13; generator ^= generator >> 7; generator ^= generator << 17
    return UInt8(truncatingIfNeeded: generator)
})
var compressionContent = SlotContent()
compressionContent.attachments = [
    .init(name: "可压缩内容.zip", type: .file, data: textBytes),
    .init(name: "随机内容.bin", type: .file, data: randomBytes)
]
precondition(storage.set(5, content: compressionContent, in: group.id))
var compressionSizes: [PackCompressionLevel: Int64] = [:]
for level in PackCompressionLevel.allCases {
    record("\(level.rawValue) compression restores every attachment SHA-256") {
        let pack = root.appendingPathComponent("compression-\(level.rawValue).clipslotspack")
        let before = try importTempDirectories()
        var progress: [(Int, Int, String)] = []
        // Inherited CLI options must not silently change the selected compression.
        setenv("ZIPOPT", "-0", 1)
        defer { unsetenv("ZIPOPT") }
        let result = try exporter.export(.init(pages: selection.pages, compression: level), to: pack) {
            progress.append(($0, $1, $2))
        }
        compressionSizes[level] = result.archiveBytes
        let packageHash = sha256(try Data(contentsOf: pack))
        _ = try importFile(pack)
        storage.invalidateContentCaches()
        let attachments = storage.get(5, in: group.id).attachments
        let unpacked = attachments.compactMap { $0.resolveData().map(sha256) }
        let expected = [textBytes, randomBytes].map(sha256)
        let metadata = try PackImporter(maxChildSlots: 10).readManifest(from: pack)
        let size = try pack.resourceValues(forKeys: [.fileSizeKey]).fileSize
        return try unpacked == expected && attachments.map(\.name) == compressionContent.attachments.map(\.name) &&
            result.failedAttachments.isEmpty && result.archiveBytes == Int64(size ?? 0) &&
            metadata.version == "1.0" && importTempDirectories() == before &&
            sha256(Data(contentsOf: pack)) == packageHash &&
            progress.contains { $0.0 == 0 && $0.1 == 0 && $0.2.contains("压缩") }
    }
}
record("maximum compresses the text fixture more than fast") {
    guard let fast = compressionSizes[.fast], let maximum = compressionSizes[.maximum] else { return false }
    return maximum < fast
}
record("export staging is removed after success and destination failure") {
    let temporary = try fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path)
    let output = try fm.contentsOfDirectory(atPath: root.path)
    return !temporary.contains { $0.hasPrefix("clipslotspack_") } &&
        !output.contains { $0.hasPrefix(".clipslotspack_out_") }
}
#endif
// Force a late failure after overwriting the first group, then ensure the old
// bytes and label are restored and independent imported attachments are removed.
let second = try storage.createSpecialSlot(name: "Second", pageId: page.id)
precondition(storage.set(1, content: content, in: second.id))
let two = root.appendingPathComponent("two.clipslotspack")
try exporter.export(.init(pages: [.init(page: page, groups: [freshGroup, second])]), to: two)
try storage.deleteSpecialSlot(id: second.id)
try storage.updateSettings { $0.maxSpecialSlots = 1 }
var sentinel = SlotContent()
sentinel.items = [[PasteboardItem(type: "public.utf8-plain-text", data: Data("original".utf8))]]
precondition(storage.set(1, content: sentinel, in: group.id))
precondition(storage.setLabel(1, label: "original label", in: group.id))
let attachmentRoot = ClipSlotsPaths.dataRoot.appendingPathComponent("imported_attachments")
let filesBefore = Set((try? fm.contentsOfDirectory(atPath: attachmentRoot.path)) ?? [])
record("late overwrite failure rolls back content and attachments") {
    let tempBefore = try importTempDirectories()
    let failed = rejects { _ = try importFile(two) }
    let tempAfter = try importTempDirectories()
    return failed && storage.get(1, in: group.id).items.first?.first?.data == Data("original".utf8) &&
        storage.getLabel(1, in: group.id) == "original label" &&
        filesBefore == Set((try? fm.contentsOfDirectory(atPath: attachmentRoot.path)) ?? []) &&
        tempAfter == tempBefore
}
record("interrupted import preserves original backup") {
    let backup = ClipSlotsPaths.specialSlots.appendingPathComponent(".import_backup_\(group.id)_\(UUID().uuidString)")
    try fm.copyItem(at: ClipSlotsPaths.specialSlots.appendingPathComponent(group.id), to: backup)
    try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: backup.path)
    let failed = rejects { _ = try importFile(source) }
    return failed && fm.fileExists(atPath: backup.path) &&
        storage.get(1, in: group.id).items.first?.first?.data == Data("original".utf8)
}
let data = try JSONSerialization.data(withJSONObject: checks, options: [.prettyPrinted, .sortedKeys])
try data.write(to: root.appendingPathComponent("results.json"))
let failed = checks.filter { $0["passed"] as? Bool != true }
print("\(checks.count - failed.count)/\(checks.count) passed")
for item in failed { print(item) }
exit(failed.isEmpty ? 0 : 1)
