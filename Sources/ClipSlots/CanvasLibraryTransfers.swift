import AppKit
import SwiftUI
import ClipSlotsKit

private func libraryWork<T>(_ work: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            do { continuation.resume(returning: try work()) }
            catch { continuation.resume(throwing: error) }
        }
    }
}

extension CanvasWorkspaceView {
    private func libraryLocations(_ target: CanvasLibraryArchiveSession.Target, count: Int,
                                  excluding: Set<String> = []) async throws -> [CanvasArchiveTransfer.Location] {
        let groups = store.specialSlots.filter {
            $0.pageId == target.pageID && !SpecialSlotStorage.isReservedGroupId($0.id)
        }.sorted {
            if ($0.id == target.groupID) != ($1.id == target.groupID) { return $0.id == target.groupID }
            return $0.order < $1.order
        }
        let capacity = min(10, max(1, store.config.slots))
        let occupied = Set(canvas.nodes.map(\.id))
        let storage = store.specialStorage
        return try await libraryWork {
            if let group = target.groupID, let slot = target.slot,
               groups.contains(where: { $0.id == group }), slot > 0, slot <= capacity {
                guard !excluding.contains(CanvasNode.makeId(groupId: group, slot: slot)),
                      storage.getOrUnknown(slot, in: group) != nil else { throw AgentCanvasError.staleTarget }
                return Array(repeating: .init(storage: storage, groupID: group, slot: slot), count: count)
            }
            var result: [CanvasArchiveTransfer.Location] = []
            var unknown = false
            for group in groups {
                for slot in 1...capacity {
                    let id = CanvasNode.makeId(groupId: group.id, slot: slot)
                    guard !occupied.contains(id), !excluding.contains(id) else { continue }
                    guard let content = storage.getOrUnknown(slot, in: group.id) else { unknown = true; continue }
                    if content.isEmpty {
                        result.append(.init(storage: storage, groupID: group.id, slot: slot))
                        if result.count == count { return result }
                    }
                }
            }
            if unknown { throw AgentCanvasError.busy }
            throw LibrarySpaceError.full
        }
    }

    private func libraryFailure(_ error: Error) {
        let alert = NSAlert()
        if error is LibrarySpaceError {
            alert.messageText = "页面空间不足"
            alert.informativeText = "当前页面没有足够的可用槽位，请选择其他页面，或将内容拖到已有资产上合并。"
        } else {
            alert.messageText = "未能保存到资产库"
            alert.informativeText = error.localizedDescription
        }
        alert.addButton(withTitle: "好")
        if let window = NSApp.keyWindow { alert.beginSheetModal(for: window) }
        else { alert.runModal() }
    }

    @MainActor func archiveAutomatically(_ snapshots: [CanvasNode],
                                        target: CanvasLibraryArchiveSession.Target) async {
        guard !libraryArchiveBusy else {
            store.transientUI.showToast("正在保存，请稍后重试")
            return
        }
        guard !canvas.connectionPolicy.readOnly, !snapshots.isEmpty else { return }
        libraryArchiveBusy = true
        defer { libraryArchiveBusy = false }
        let project = canvas.activeProjectId
        do {
            guard await store.flushCanvasTextDocumentsAsync(), canvas.activeProjectId == project else {
                throw AgentCanvasError.staleTarget
            }
            let locations = try await libraryLocations(target, count: snapshots.count)
            for (snapshot, destination) in zip(snapshots, locations) {
                guard canvas.activeProjectId == project,
                      let node = canvas.node(id: snapshot.id), node.createdAt == snapshot.createdAt,
                      canArchiveToLibrary(node), !canvas.hasActiveGeneration(node) else { throw AgentCanvasError.staleTarget }
                let source = CanvasArchiveTransfer.Location(storage: store.canvasStorage(groupId: node.groupId),
                    groupID: node.groupId, slot: node.slot)
                let page = target.pageID
                let transfer = try await libraryWork {
                    try CanvasArchiveTransfer.begin(source: source, target: destination, pageID: page,
                                                    merge: target.slot != nil)
                }
                guard canvas.activeProjectId == project, canvas.node(id: node.id)?.createdAt == node.createdAt else {
                    try await libraryWork { try transfer.exchange(undo: true) }
                    throw AgentCanvasError.staleTarget
                }
                let exchange = libraryExchange(transfer, locations: [source, destination])
                let destinationID = CanvasNode.makeId(groupId: destination.groupID, slot: destination.slot)
                let committed: Bool
                if canvas.node(id: destinationID) != nil {
                    committed = canvas.mergeArchivedNode(id: node.id, targetID: destinationID, exchange: exchange)
                } else {
                    committed = canvas.rebindNode(id: node.id, toPageId: page, groupId: destination.groupID,
                                                  slot: destination.slot, historyExchange: exchange)
                }
                guard committed else {
                    try await libraryWork { try transfer.exchange(undo: true) }
                    throw AgentCanvasError.staleTarget
                }
                store.refreshArchivedSlots([source, destination])
                canvas.noteSlotDataChanged()
            }
            store.transientUI.showToast("已保存 \(snapshots.count) 个资产")
        } catch { libraryFailure(error) }
    }

    private func libraryExchange(_ transfer: CanvasArchiveTransfer,
                                 locations: [CanvasArchiveTransfer.Location])
        -> (undo: () throws -> Void, redo: () throws -> Void) {
        let apply: (Bool) throws -> Void = { [weak store] undo in
            guard let store else { throw AgentCanvasError.unavailable }
            try store.prepareArchiveExchange()
            try transfer.exchange(undo: undo)
            store.refreshArchivedSlots(locations)
        }
        return (undo: { try apply(true) }, redo: { try apply(false) })
    }

    @MainActor func copyLibraryAttachments(_ payload: CanvasSlotDragPayload,
                                          target: CanvasLibraryArchiveSession.Target?, at point: CGPoint?) async {
        guard !libraryArchiveBusy else {
            store.transientUI.showToast("正在保存，请稍后重试")
            return
        }
        guard !canvas.connectionPolicy.readOnly, let ids = payload.attachmentIDs, !ids.isEmpty else { return }
        libraryArchiveBusy = true
        defer { libraryArchiveBusy = false }
        let project = canvas.activeProjectId
        do {
            guard await store.flushCanvasTextDocumentsAsync(), canvas.activeProjectId == project else {
                throw AgentCanvasError.staleTarget
            }
            let source = CanvasArchiveTransfer.Location(storage: store.canvasStorage(groupId: payload.groupId),
                groupID: payload.groupId, slot: payload.slot)
            let destination: CanvasArchiveTransfer.Location
            let page: String
            if let target {
                destination = try await libraryLocations(target, count: 1,
                    excluding: [CanvasNode.makeId(groupId: payload.groupId, slot: payload.slot)])[0]
                page = target.pageID
            } else {
                page = store.currentPageId
                let group = canvas.privateGroupId, name = canvas.activeProject.privateGroupName
                let occupied = canvas.occupiedSlots(inGroup: group)
                destination = try await libraryWork {
                    let storage = SpecialSlotStorage.canvasPrivate
                    _ = try storage.ensureReservedGroup(id: group, name: name)
                    let stashed = storage.stashedCanvasUndoSlots(in: group)
                    guard let slot = (1...SpecialSlotStorage.unfiledCapacity).first(where: {
                        !occupied.contains($0) && !stashed.contains($0) && storage.getOrUnknown($0, in: group)?.isEmpty == true
                    }) else { throw LibrarySpaceError.full }
                    return .init(storage: storage, groupID: group, slot: slot)
                }
            }
            let transfer = try await libraryWork {
                // Private slots belong to an internal host page, independent of
                // the user-visible page carried by the new canvas node.
                let storagePage = SpecialSlotStorage.isReservedGroupId(destination.groupID)
                    ? destination.storage.loadIndex().specialSlots.first { $0.id == destination.groupID }?.pageId ?? page
                    : page
                return try CanvasArchiveTransfer.begin(source: source, target: destination,
                    pageID: storagePage, attachmentIDs: ids)
            }
            guard canvas.activeProjectId == project else {
                try await libraryWork { try transfer.exchange(undo: true) }
                throw AgentCanvasError.staleTarget
            }
            let exchange = libraryExchange(transfer, locations: [source, destination])
            if let point {
                let result = canvas.placeLibraryAttachmentBatch(pageID: page, groupID: destination.groupID,
                    slot: destination.slot, name: payload.name, at: point, exchange: exchange)
                guard result else {
                    try await libraryWork { try transfer.exchange(undo: true) }
                    throw AgentCanvasError.staleTarget
                }
            } else { canvas.recordLibraryAttachmentCopy(exchange: exchange) }
            store.refreshArchivedSlots([source, destination])
            canvas.noteSlotDataChanged()
            store.transientUI.showToast("已集中存储 \(ids.count) 个附件")
        } catch { libraryFailure(error) }
    }
}

private enum LibrarySpaceError: Error { case full }
