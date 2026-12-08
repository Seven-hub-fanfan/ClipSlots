#if DEBUG || CINEMAP_INSPECTION
import AppKit
import ClipSlotsKit
import UniformTypeIdentifiers

/// Isolated main-thread admission, real persistence and public pasteboard checks.
@MainActor enum SlotHistoryDragRegression {
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["CLIPSLOTS_HISTORY_DRAG_REGRESSION"] else { return }
        guard path.hasPrefix("/private/tmp/clipslots-editor-"),
              env["CLIPSLOTS_DATA_DIR"] == path + "/data",
              env["CLIPSLOTS_CONFIG_PATH"] == path + "/config.toml",
              Bundle.main.object(forInfoDictionaryKey: "ClipSlotsIsolatedCandidate") as? Bool == true else { exit(2) }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            let root = URL(fileURLWithPath: path)
            var checks: [[String: Any]] = []
            func check(_ value: Bool, _ name: String) { checks.append(["name": name, "passed": value]) }
            func wait(_ condition: () -> Bool) async -> Bool {
                for _ in 0..<160 {
                    if condition() { return true }
                    try? await Task.sleep(for: .milliseconds(35))
                }
                return false
            }
            var timings: [String: Double] = [:]
            do {
                let storage = SpecialSlotStorage.shared
                let group = storage.loadIndex().specialSlots[0]
                let oversized = root.appendingPathComponent("large-sparse.bin")
                guard let limit = env["CLIPSLOTS_UNDO_TEST_LIMIT"].flatMap(UInt64.init), (1...1_048_576).contains(limit) else {
                    throw AgentOperationError("Regression must use the reduced logical archive budget")
                }
                let span = limit + 4096
                try Data("guarded-byte".utf8).write(to: oversized)
                let sparse = try FileHandle(forWritingTo: oversized)
                try sparse.truncate(atOffset: span)
                try sparse.close()
                var holder = SlotContent(text: "不相关的素材槽")
                holder.attachments = [.init(name: "large-sparse.bin", type: .file, path: oversized.path)]
                guard storage.set(9, content: holder, in: group.id),
                      let owned = storage.get(9, in: group.id).attachments.first?.storageFileURL,
                      UInt64(try owned.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) == span else {
                    throw AgentOperationError("Unable to prepare the sparse oversized attachment")
                }
                _ = storage.setLabel(9, label: "不能被缩略图撤销改动", in: group.id)
                let store = SlotStoreObservable()
                store.reloadAll()
                store.switchSpecialSlot(id: group.id)
                check(await wait { store.displayedSpecialSlotId == group.id && store.slots[9]?.attachments.count == 1 },
                      "GUI loaded oversized neighbor in the displayed group")

                let start = ProcessInfo.processInfo.systemUptime
                for i in 1...6 {
                    store.handleCapturedContentForSave(SlotContent(text: "快速写入 \(i)"), targetSlot: 1)
                }
                timings["sixSaveDispatchMs"] = (ProcessInfo.processInfo.systemUptime - start) * 1000
                check(await wait { storage.get(1, in: group.id).plainText == "快速写入 6" },
                      "Six rapid saves complete despite oversized media elsewhere in the group")
                if await wait({ store.slots[1]?.plainText == "快速写入 6" }) {
                    store.undoLastClearIfPossible()
                    check(storage.get(1, in: group.id).plainText == "快速写入 5", "Scoped undo restores the preceding fast save")
                    store.redoLastUndoIfPossible()
                    check(storage.get(1, in: group.id).plainText == "快速写入 6", "Scoped redo restores the newest fast save")
                }

                let cover = Data("fixture-thumbnail".utf8)
                store.applyManualThumbnail(9, in: group.id, jpegData: cover, sourceLabel: "fixture")
                check(await wait { store.slots[9]?.manualThumbnailId != nil },
                      "Changing a cover on the oversized slot succeeds")
                store.undoLastClearIfPossible()
                check(storage.get(9, in: group.id).manualThumbnailId == nil &&
                      storage.getLabel(9, in: group.id) == "不能被缩略图撤销改动",
                      "Cover undo preserves the latest label and body")
                store.redoLastUndoIfPossible()
                check(storage.manualThumbnailURL(9, in: group.id).flatMap { try? Data(contentsOf: $0) } == cover,
                      "Cover redo restores the exact archived cover bytes")

                let a = root.appendingPathComponent("first.txt"), b = root.appendingPathComponent("second.txt")
                let c = root.appendingPathComponent("third.txt")
                try Data("first".utf8).write(to: a)
                try Data("second".utf8).write(to: b)
                try Data("third".utf8).write(to: c)
                let dropStart = ProcessInfo.processInfo.systemUptime
                store.importDroppedFiles([a, b], toSlot: 3, groupID: group.id)
                store.importDroppedFiles([c], toSlot: 5, groupID: group.id)
                timings["twoDropDispatchMs"] = (ProcessInfo.processInfo.systemUptime - dropStart) * 1000
                check(await wait {
                    store.slots[3]?.primaryFileURL?.lastPathComponent == "first.txt" &&
                    store.slots[4]?.primaryFileURL?.lastPathComponent == "second.txt" &&
                    store.slots[5]?.primaryFileURL?.lastPathComponent == "third.txt"
                }, "Queued file drops preserve ordered targets and do not cancel the next drop")
                store.undoLastClearIfPossible()
                check(storage.get(5, in: group.id).hasEmptyBody && !storage.get(3, in: group.id).hasEmptyBody,
                      "Undo of the second drop leaves the first drop intact")
                store.undoLastClearIfPossible()
                check(storage.get(3, in: group.id).hasEmptyBody && storage.get(4, in: group.id).hasEmptyBody,
                      "A multi-file drop is one undo step")
                store.redoLastUndoIfPossible()
                check(storage.get(4, in: group.id).primaryFileURL.flatMap { try? Data(contentsOf: $0) } == Data("second".utf8),
                      "Redo of the multi-file drop restores managed bytes")

                let text = try storage.editorSnapshot(1, in: group.id)
                let textMove = SlotFileMove(snapshot: text)
                let token = AttachmentTransfer.retainNativeMove(textMove)
                let plain = AttachmentTransfer.draggingWriters(move: textMove, token: token)
                let held = NSPasteboard(name: .init("com.clipslots.regression.\(UUID().uuidString)"))
                held.clearContents()
                check(held.writeObjects(plain) && held.string(forType: .string) == text.content.plainText,
                      "Native drag advertises readable public text")
                let privateData = held.data(forType: .init(AttachmentTransfer.bodyType.identifier))
                check(privateData == Data(token.uuidString.utf8), "System drag exposes only an opaque internal token")
                AttachmentTransfer.finishNativeMove(token)

                let file = try storage.editorSnapshot(3, in: group.id)
                let fileMove = SlotFileMove(snapshot: file)
                let fileWriters = AttachmentTransfer.draggingWriters(move: fileMove, token: UUID())
                held.clearContents()
                check(held.writeObjects(fileWriters) && held.string(forType: .fileURL) == file.content.primaryFileURL?.absoluteString,
                      "Native file drag advertises a standard URL with its saved name")
                if let promise = fileWriters.first as? SlotDragFilePromise, let delegate = promise.delegate {
                    let output = root.appendingPathComponent("drop-copy.txt")
                    let error = await withCheckedContinuation { (finish: CheckedContinuation<Error?, Never>) in
                        let export = delegate.operationQueue?(for: promise) ?? OperationQueue()
                        export.addOperation {
                            delegate.filePromiseProvider(promise, writePromiseTo: output) { finish.resume(returning: $0) }
                        }
                    }
                    let exported = try? Data(contentsOf: output)
                    check(error == nil && exported == Data("first".utf8) && !storage.get(3, in: group.id).hasEmptyBody,
                          "External promise copies bytes without consuming the original slot")
                } else { check(false, "External file promise available") }
                let kept = storage.get(9, in: group.id)
                let actual = kept.attachments.first?.storageFileURL
                check(actual.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } == Int(span) &&
                      kept.plainText == "不相关的素材槽", "Oversized original remains present with its full size")
            } catch {
                checks.append(["name": "Fixture completes", "passed": false, "error": String(describing: error)])
            }
            let failures = checks.filter { $0["passed"] as? Bool != true }.count
            let data: [String: Any] = ["checks": checks, "failed": failures, "timings": timings]
            if let json = try? JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys]) {
                try? json.write(to: root.appendingPathComponent("history-drag.json"), options: .atomic)
            }
            exit(failures == 0 ? 0 : 1)
        }
        Timer.scheduledTimer(withTimeInterval: 90, repeats: false) { _ in exit(3) }
        NSApplication.shared.run()
        exit(3)
    }
}
#endif
