import Foundation
import ClipSlotsKit

func runSpaceTrashTests(_ t: TestRunner) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("space-trash-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let storage = SpecialSlotStorage(baseDirectory: root, role: .main)
    do {
        let page = try storage.createPage(name: "先删除的页面").page
        let original = try storage.createSpecialSlot(name: "带附件的组", pageId: page.id)
        let bytes = Data([2, 7, 9, 13])
        let attachment = SlotContent.SlotAttachment(name: "sample.bin", type: .file, data: bytes)
        var authored = SlotContent(text: "恢复正文和标签")
        authored.attachments = [attachment]
        t.check(storage.set(2, content: authored, in: original.id), "fixture writes slot data to the group")
        _ = storage.setLabel(2, label: "测试标签", in: original.id)
        try storage.deleteSpecialSlot(id: original.id)
        guard let groupArchive = storage.spaceTrashEntries().first else {
            t.check(false, "deletion records recoverable group metadata")
            return
        }
        t.equal(groupArchive.title, original.name, "Trash shows the deleted group’s original name")
        t.equal(groupArchive.page, nil, "group deletion is separate from the page")
        t.expectThrows("restore cannot cross the selected workspace’s page scope") {
            try storage.restoreSpaceTrashEntry(id: groupArchive.id, allowedPageIDs: ["different-page"])
        }
        try storage.deletePage(id: page.id)
        guard let pageArchive = storage.spaceTrashEntries().first(where: { $0.page?.id == page.id }) else {
            t.check(false, "deletion records recoverable page metadata")
            return
        }
        t.equal(storage.spaceTrashEntries().count, 2, "each delete has one entry, independently of group count")
        t.expectThrows("restore the original page before the deleted group") {
            try storage.restoreSpaceTrashEntry(id: groupArchive.id, allowedPageIDs: [page.id])
        }
        let activePage = storage.loadIndex().currentPageId
        let duplicatePage = try storage.createPage(name: page.name).page
        try storage.restoreSpaceTrashEntry(id: pageArchive.id, allowedPageIDs: [page.id])
        t.equal(storage.loadIndex().pages.first { $0.id == page.id }?.name, "\(page.name) (2)",
                "restoring a duplicate page retains both pages and the original ID")
        t.check(storage.loadIndex().pages.contains { $0.id == duplicatePage.id }, "an existing same-name page is untouched")
        t.equal(storage.loadIndex().currentPageId, activePage, "restoration does not change the current page")

        let live = root.appendingPathComponent(original.id)
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
        try Data([1]).write(to: live.appendingPathComponent("untracked"))
        t.expectThrows("an occupied destination must not be overwritten") {
            try storage.restoreSpaceTrashEntry(id: groupArchive.id, allowedPageIDs: [page.id])
        }
        t.check(FileManager.default.fileExists(atPath: live.appendingPathComponent("untracked").path),
                "restore conflict preserves the existing live file")
        try FileManager.default.removeItem(at: live)
        try storage.restoreSpaceTrashEntry(id: groupArchive.id, allowedPageIDs: [page.id])
        let restored = storage.get(2, in: original.id)
        t.equal(restored.plainText, authored.plainText, "restoration brings back the original slot text")
        t.equal(restored.attachments.first?.resolveData(), bytes, "restoration preserves exact externalized attachment bytes")
        t.equal(storage.getLabel(2, in: original.id), "测试标签", "restore preserves labels")
        t.check(storage.spaceTrashEntries().isEmpty, "restored records disappear from Trash")
        let old = root.appendingPathComponent(".trash/deleted_legacy_\(Int(Date().timeIntervalSince1970))")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        t.check(storage.legacySpaceTrashLocation() != nil && storage.spaceTrashEntries().isEmpty,
                "legacy data without metadata remains accessible as raw archives")

        let doomed = try storage.createPage(name: "同名页面").page
        let unaffected = try storage.createPage(name: "保留页面").page
        let doomedGroup = try storage.createSpecialSlot(name: "移除的文件", pageId: doomed.id)
        _ = storage.set(3, content: authored, in: doomedGroup.id)
        try storage.deletePage(id: doomed.id)
        guard let purge = storage.spaceTrashEntries().first(where: { $0.pageID == doomed.id }) else {
            t.check(false, "the page to purge is in Trash")
            return
        }
        let archive = old.deletingLastPathComponent().appendingPathComponent(purge.id)
        let archivedGroup = archive.appendingPathComponent(doomedGroup.id)
        let unmovedGroup = root.appendingPathComponent(doomedGroup.id)
        t.expectThrows("permanent deletion cannot cross the selected workspace’s page scope") {
            try storage.purgeSpaceTrashEntry(id: purge.id, allowedPageIDs: [unaffected.id])
        }
        try FileManager.default.moveItem(at: archivedGroup, to: unmovedGroup)
        t.expectThrows("purge does not delete a folder left at the original path by an interrupted soft delete") {
            try storage.purgeSpaceTrashEntry(id: purge.id, allowedPageIDs: [doomed.id])
        }
        t.check(FileManager.default.fileExists(atPath: unmovedGroup.path), "unmoved original data survives rejected purge")
        try FileManager.default.moveItem(at: unmovedGroup, to: archivedGroup)
        let indexBeforePurge = try Data(contentsOf: root.appendingPathComponent("index.json"))
        try storage.purgeSpaceTrashEntry(id: purge.id, allowedPageIDs: [doomed.id])
        t.check(!FileManager.default.fileExists(atPath: archive.path) && storage.spaceTrashEntries().isEmpty,
                "purge removes the archive including the selected attachment")
        t.equal(try Data(contentsOf: root.appendingPathComponent("index.json")), indexBeforePurge,
                "purge does not rewrite any live workspace index state")
        t.check(FileManager.default.fileExists(atPath: old.path), "purge leaves legacy recovery archives intact")
        t.expectThrows("purged data cannot be restored") {
            try storage.restoreSpaceTrashEntry(id: purge.id, allowedPageIDs: [doomed.id])
        }
    } catch {
        t.check(false, "Space Trash storage flow: \(error.localizedDescription)")
    }
}
