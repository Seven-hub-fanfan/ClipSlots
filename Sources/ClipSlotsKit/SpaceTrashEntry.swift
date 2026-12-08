import Foundation

/// One user action becomes one recovery record, even for a page with several groups.
public struct SpaceTrashEntry: Codable, Identifiable {
    public let id: String
    public let removedAt: Date
    public let page: SlotPage?
    public let originPage: SlotPage
    public let groups: [SpecialSlot]
    let directoryIDs: Set<String>

    public var title: String { page?.name ?? groups.first?.name ?? originPage.name }
    public var pageID: String { originPage.id }
}

public enum SpaceTrashError: LocalizedError {
    case unavailable, originalPageMissing, conflict, pageFull, incompleteArchive

    public var errorDescription: String? {
        switch self {
        case .unavailable: return "这条回收记录已不可用。"
        case .originalPageMissing: return "请先恢复此槽位组所属的页面。"
        case .conflict: return "原位置已有内容，回收站未覆盖任何文件。"
        case .pageFull: return "原页面的槽位组已达上限，请腾出位置后再恢复。"
        case .incompleteArchive: return "此条目尚未完整移入回收站。请先恢复，再重新删除。"
        }
    }
}
