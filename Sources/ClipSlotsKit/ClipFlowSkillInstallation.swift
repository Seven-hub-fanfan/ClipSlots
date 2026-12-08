import Foundation
import CryptoKit

/// Operates only on this App's managed Skill, preserving customized copies.
public enum ClipFlowSkillInstallation {
    public static let name = "clipflow"
    public static let legacyName = "clipslots-manager"
    public enum State { case missing, current, needsUpdate }
    public struct Failure: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }
    private static let lock = NSLock()
    private static let oldHashes: Set<String> = [
        "201875e26be0c9fb4a5a1e53104f2af11e011ca01d7ae45bf6be6fc7391bd8b8"
    ]
    private static let marker = ".clipflow-managed.json"

    public static func state(directory: URL, source: URL) -> State {
        let target = directory.appendingPathComponent(name)
        let legacy = directory.appendingPathComponent(legacyName)
        if exists(legacy) { return .needsUpdate }
        guard exists(target) else { return .missing }
        if isOwnedLink(target),
           target.resolvingSymlinksInPath() == source.resolvingSymlinksInPath(),
           FileManager.default.fileExists(atPath: target.appendingPathComponent("SKILL.md").path) {
            return .current
        }
        if isManagedCopy(target),
           frontmatterName(try? String(contentsOf: target.appendingPathComponent("SKILL.md"), encoding: .utf8)) == name {
            return .current
        }
        return .needsUpdate
    }

    @discardableResult
    public static func install(directory: URL, source: URL) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.appendingPathComponent("SKILL.md").path) else {
            throw Failure(message: "找不到 ClipFlow 内置 Skill。")
        }
        let target = directory.appendingPathComponent(name)
        let legacy = directory.appendingPathComponent(legacyName)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        // A foreign collision never authorizes changes to another Skill.
        for candidate in [target, legacy] where exists(candidate) {
            guard isOwnedLink(candidate) || isManagedCopy(candidate) else {
                throw Failure(message: "保留已有自定义 Skill，未覆盖或新增重复内容：\(candidate.path)")
            }
        }
        if exists(target), exists(legacy) {
            guard isOwnedLink(target), isOwnedLink(legacy) else {
                throw Failure(message: "发现两份不同的 ClipFlow Skill，已保留，需先合并自定义内容：\(directory.path)")
            }
        }
        // Legacy custom copies become the one active new directory. The original
        // entire tree is moved outside skills before an edited copy is activated.
        let existingCopy = [target, legacy].first { exists($0) && !isOwnedLink($0) }
        if let existingCopy {
            let original = existingCopy.appendingPathComponent("SKILL.md")
            let bytes = try Data(contentsOf: original)
            let currentBytes = try Data(contentsOf: source.appendingPathComponent("SKILL.md"))
            let pristine = oldHashes.contains(hash(bytes)) || bytes == currentBytes
            let archive = try archiveLocation(directory: directory)
            try fm.moveItem(at: existingCopy, to: archive)
            do {
                if pristine {
                    try relink(target: target, source: source)
                } else {
                    try fm.copyItem(at: archive, to: target)
                    let branded = rebrand(String(decoding: bytes, as: UTF8.self))
                    try Data(branded.utf8).write(to: target.appendingPathComponent("SKILL.md"), options: .atomic)
                    try Data("{\"owner\":\"com.clipslots.app\",\"customized\":true}".utf8)
                        .write(to: target.appendingPathComponent(marker), options: .atomic)
                }
                if exists(legacy), isOwnedLink(legacy) { try fm.removeItem(at: legacy) }
                return !pristine
            } catch {
                if exists(target) { try? fm.removeItem(at: target) }
                try fm.moveItem(at: archive, to: existingCopy)
                throw error
            }
        }
        try relink(target: target, source: source)
        if exists(legacy), isOwnedLink(legacy) { try fm.removeItem(at: legacy) }
        return false
    }

    public static func uninstall(directory: URL) throws {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        for candidate in [name, legacyName].map({ directory.appendingPathComponent($0) }) where exists(candidate) {
            if isOwnedLink(candidate) { try fm.removeItem(at: candidate) }
            else if isManagedCopy(candidate) {
                // Keep original custom files outside the Agent's discovered skills.
                try fm.moveItem(at: candidate, to: archiveLocation(directory: directory))
            } else {
                throw Failure(message: "该目录不属于 App 管理，已保留：\(candidate.path)")
            }
        }
    }

    public static func exists(_ path: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path.path)) != nil
    }

    private static func isOwnedLink(_ path: URL) -> Bool {
        guard let link = try? FileManager.default.destinationOfSymbolicLink(atPath: path.path) else { return false }
        let resolved = link.hasPrefix("/") ? URL(fileURLWithPath: link)
            : path.deletingLastPathComponent().appendingPathComponent(link)
        let suffixes = ["/Contents/Resources/skills/clipflow", "/Contents/Resources/skills/clipslots-manager"]
        guard suffixes.contains(where: { resolved.standardized.path.hasSuffix($0) }) else { return false }
        let app = resolved.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        if let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
           let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            return info["CFBundleIdentifier"] as? String == "com.clipslots.app"
        }
        return ["ClipSlots.app", "ClipFlow.app"].contains(app.lastPathComponent)
    }

    private static func isManagedCopy(_ path: URL) -> Bool {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path.path)) == nil,
              let bytes = try? Data(contentsOf: path.appendingPathComponent("SKILL.md")),
              bytes.count < 2_000_000 else { return false }
        if oldHashes.contains(hash(bytes)) { return true }
        if let data = try? Data(contentsOf: path.appendingPathComponent(marker)),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           object["owner"] as? String == "com.clipslots.app" { return true }
        let text = String(decoding: bytes, as: UTF8.self)
        // Original copy install had no marker. Require its specific identity and
        // official source statement, rather than treating any SKILL.md as owned.
        return frontmatterName(text) == legacyName
            && text.contains("本项目 Skill 内容的唯一来源")
            && text.contains("ClipSlots CLI 使用技能")
    }

    private static func frontmatterName(_ text: String?) -> String? {
        guard let text, text.hasPrefix("---\n") else { return nil }
        for line in text.components(separatedBy: "\n").dropFirst() {
            if line == "---" { break }
            if line.hasPrefix("name:") { return line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return nil
    }

    private static func rebrand(_ text: String) -> String {
        let renamed = text.replacingOccurrences(of: "name: clipslots-manager", with: "name: clipflow")
            .replacingOccurrences(of: "ClipSlots CLI 使用技能", with: "ClipFlow")
            .replacingOccurrences(of: "ClipSlots.app", with: "ClipFlow.app")
        // Only standalone brand/command tokens; preserve identifiers and data paths.
        return renamed.replacingOccurrences(of: #"(?<![/\w])ClipSlots(?![/\w.])"#, with: "ClipFlow", options: .regularExpression)
            .replacingOccurrences(of: #"/usr/local/bin/clipslots\b"#, with: "/usr/local/bin/clipflow", options: .regularExpression)
            .replacingOccurrences(of: #"(?<![/.\w-])clipslots(?![/_\w-])"#, with: "clipflow", options: .regularExpression)
    }

    private static func archiveLocation(directory: URL) throws -> URL {
        let archive = directory.deletingLastPathComponent().appendingPathComponent(".clipflow-skill-backups")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        return archive.appendingPathComponent(UUID().uuidString)
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func relink(target: URL, source: URL) throws {
        let fm = FileManager.default
        let staged = target.deletingLastPathComponent().appendingPathComponent(".clipflow-link-\(UUID())")
        defer { try? fm.removeItem(at: staged) }
        try fm.createSymbolicLink(at: staged, withDestinationURL: source)
        let previous = try? fm.destinationOfSymbolicLink(atPath: target.path)
        if exists(target) {
            guard isOwnedLink(target) else { throw Failure(message: "保留自定义目录：\(target.path)") }
            try fm.removeItem(at: target)
        }
        do { try fm.moveItem(at: staged, to: target) }
        catch {
            if let previous { try? fm.createSymbolicLink(atPath: target.path, withDestinationPath: previous) }
            throw error
        }
    }
}
