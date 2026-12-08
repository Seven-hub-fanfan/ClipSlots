import SwiftUI
import ClipSlotsKit

/// Local workspace membership is a navigation scope. Existing documents stay
/// where they are; this directory only assigns stable IDs to a named space.
final class WorkspaceTeamDirectory: ObservableObject {
    struct Team: Identifiable, Codable, Equatable {
        let id: String
        let name: String
    }

    enum Area: String { case space }

    private struct Index: Codable {
        var teams: [Team] = []
        var active = personalID
        var memberships: [String: [String: String]] = [:]
    }

    static let personalID = "personal"
    static let shared = WorkspaceTeamDirectory(root: ClipSlotsPaths.dataRoot)

    private let file: URL
    @Published private var index: Index

    init(root: URL) {
        file = root.appendingPathComponent("workspace-teams.json")
        index = (try? JSONDecoder().decode(Index.self, from: Data(contentsOf: file))) ?? Index()
    }

    var teams: [Team] { index.teams }
    var activeID: String { teams.contains { $0.id == index.active } ? index.active : Self.personalID }
    var activeTeam: Team? { teams.first { $0.id == activeID } }
    var title: String { activeTeam?.name ?? AppInterfaceStrings.text("个人空间") }

    func assignments(in area: Area) -> [String: String] { index.memberships[area.rawValue] ?? [:] }

    func contains(_ id: String, in area: Area) -> Bool {
        (index.memberships[area.rawValue]?[id] ?? Self.personalID) == activeID
    }

    func create(_ rawName: String) throws -> Team {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 60,
              !["个人空间", "Personal space"].contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }),
              !teams.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw ModelWorkspaceError.invalid(AppInterfaceStrings.text("请输入未使用的团队名称（最多 60 个字）。"))
        }
        let team = Team(id: UUID().uuidString, name: name)
        var next = index
        next.teams.append(team)
        next.active = team.id
        try save(next)
        return team
    }

    func select(_ id: String) throws {
        guard id != activeID, id == Self.personalID || teams.contains(where: { $0.id == id }) else { return }
        var next = index
        next.active = id
        try save(next)
    }

    func associate(_ id: String, with teamID: String, in area: Area) throws {
        guard teamID != Self.personalID, teams.contains(where: { $0.id == teamID }),
              index.memberships[area.rawValue]?[id] == nil else { return }
        var next = index
        next.memberships[area.rawValue, default: [:]][id] = teamID
        try save(next)
    }

    private func save(_ next: Index) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        index = next
    }
}
