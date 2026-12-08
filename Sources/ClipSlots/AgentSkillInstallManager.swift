import Foundation
import SwiftUI
import AppKit
import ClipSlotsKit

@MainActor
final class AgentSkillInstallManager: ObservableObject {
    static let skillDirName = ClipFlowSkillInstallation.name
    struct Agent: Identifiable, Equatable {
        let id: String
        let displayName: String
        let iconSystemName: String
        let detectPath: String
        let skillsDir: String
        var skillTargetPath: String { (skillsDir as NSString).appendingPathComponent("clipflow") }
        var legacyTargetPath: String { (skillsDir as NSString).appendingPathComponent("clipslots-manager") }
    }
    enum InstallState: Equatable { case notInstalled, installed, needsUpdate }
    enum SkillLinkHealth { case healthy, broken, missing }
    @Published private(set) var detectedAgents: [Agent] = []
    @Published private(set) var states: [String: InstallState] = [:]
    @Published private(set) var busyAgentID: String?
    @Published var lastMessage: String?
    @Published var lastMessageIsError = false
    private var scanGeneration = 0

    private static func home(_ path: String) -> String {
        (NSHomeDirectory() as NSString).appendingPathComponent(path)
    }
    private let allAgents: [Agent] = [
        Agent(id: "claude", displayName: "Claude Code", iconSystemName: "sparkle",
              detectPath: home(".claude"), skillsDir: home(".claude/skills")),
        Agent(id: "cursor", displayName: "Cursor", iconSystemName: "cursorarrow.rays",
              detectPath: home(".cursor"), skillsDir: home(".cursor/skills")),
        Agent(id: "gemini", displayName: "Gemini CLI", iconSystemName: "diamond",
              detectPath: home(".gemini"), skillsDir: home(".gemini/skills")),
        Agent(id: "codex", displayName: "Codex", iconSystemName: "terminal",
              detectPath: home(".codex"), skillsDir: home(".codex/skills"))
    ]
    var bundledSkillDir: String? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/skills/clipflow")
        return FileManager.default.fileExists(atPath: url.appendingPathComponent("SKILL.md").path) ? url.path : nil
    }
    var bundledSkillFile: String? { bundledSkillDir.map { ($0 as NSString).appendingPathComponent("SKILL.md") } }
    var bundledSkillVersionInfo: String? {
        guard let file = bundledSkillFile, let text = try? String(contentsOfFile: file, encoding: .utf8) else { return nil }
        for line in text.components(separatedBy: "\n").dropFirst() {
            if line == "---" { break }
            if line.hasPrefix("version:") { return "v" + line.dropFirst(8).trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }
    var aggregateState: InstallState {
        if states.values.contains(.needsUpdate) { return .needsUpdate }
        return states.values.contains(.installed) ? .installed : .notInstalled
    }
    var installedAgentCount: Int { states.values.filter { $0 == .installed }.count }
    var agentsWithSkillInstalled: [Agent] {
        detectedAgents.filter {
            ClipFlowSkillInstallation.exists(URL(fileURLWithPath: $0.skillTargetPath))
                || ClipFlowSkillInstallation.exists(URL(fileURLWithPath: $0.legacyTargetPath))
        }
    }
    func linkHealth(for agent: Agent) -> SkillLinkHealth {
        let path = ClipFlowSkillInstallation.exists(URL(fileURLWithPath: agent.skillTargetPath))
            ? agent.skillTargetPath : agent.legacyTargetPath
        guard ClipFlowSkillInstallation.exists(URL(fileURLWithPath: path)) else { return .missing }
        return FileManager.default.fileExists(atPath: path) ? .healthy : .broken
    }
    nonisolated private static func scan(_ agents: [Agent], source: String?) -> ([Agent], [String: InstallState]) {
        let detected = agents.filter { FileManager.default.fileExists(atPath: $0.detectPath) }
        var states: [String: InstallState] = [:]
        for agent in detected {
            guard let source else { states[agent.id] = .notInstalled; continue }
            switch ClipFlowSkillInstallation.state(directory: URL(fileURLWithPath: agent.skillsDir),
                                                   source: URL(fileURLWithPath: source)) {
            case .missing: states[agent.id] = .notInstalled
            case .current: states[agent.id] = .installed
            case .needsUpdate: states[agent.id] = .needsUpdate
            }
        }
        return (detected, states)
    }
    private func apply(_ result: ([Agent], [String: InstallState])) {
        if detectedAgents != result.0 { detectedAgents = result.0 }
        if states != result.1 { states = result.1 }
    }
    func refresh() { scanGeneration &+= 1; apply(Self.scan(allAgents, source: bundledSkillDir)) }
    func refreshInBackground() {
        scanGeneration &+= 1
        let generation = scanGeneration, agents = allAgents, source = bundledSkillDir
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Self.scan(agents, source: source)
            DispatchQueue.main.async {
                guard let self, self.scanGeneration == generation else { return }
                self.apply(result)
            }
        }
    }
    func rescan() {
        refresh()
        lastMessageIsError = false
        lastMessage = AppInterfaceStrings.text(detectedAgents.isEmpty ? "未检测到已安装的 Agent。" : "已重新扫描 Agent。")
    }
    private func perform(_ agents: [Agent], uninstall: Bool = false, silent: Bool = false) {
        guard busyAgentID == nil, let source = bundledSkillDir else { return }
        guard !agents.isEmpty else {
            if !silent { lastMessage = AppInterfaceStrings.text("未检测到已安装的 Agent。") }
            return
        }
        busyAgentID = agents[0].id
        if !silent { lastMessage = nil }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var messages: [String] = [], failures = false
            for agent in agents {
                do {
                    let directory = URL(fileURLWithPath: agent.skillsDir)
                    if uninstall {
                        try ClipFlowSkillInstallation.uninstall(directory: directory)
                        messages.append("\(agent.displayName)：\(AppInterfaceStrings.text("已卸载 Skill，自定义文件已保留。"))")
                    } else {
                        let custom = try ClipFlowSkillInstallation.install(directory: directory, source: URL(fileURLWithPath: source))
                        let status = AppInterfaceStrings.text(custom
                            ? "已迁移至 ClipFlow，保留自定义内容及原件。"
                            : "已安装 ClipFlow。")
                        messages.append("\(agent.displayName)：\(status)")
                    }
                } catch { failures = true; messages.append("\(agent.displayName)：\(error.localizedDescription)") }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busyAgentID = nil
                self.refresh()
                if !silent || failures {
                    self.lastMessageIsError = failures
                    self.lastMessage = messages.joined(separator: "\n")
                }
            }
        }
    }
    func install(_ agent: Agent) { perform([agent]) }
    func update(_ agent: Agent) { perform([agent]) }
    func uninstall(_ agent: Agent) { perform([agent], uninstall: true) }
    func installToAllDetectedAgents() { refresh(); perform(detectedAgents) }
    func reinstallSkillByOverwrite() { installToAllDetectedAgents() }
    func uninstallSkillFromAllAgents() { refresh(); perform(agentsWithSkillInstalled, uninstall: true) }
    func openInstallDirectory(_ agent: Agent) {
        NSWorkspace.shared.open(URL(fileURLWithPath: FileManager.default.fileExists(atPath: agent.skillTargetPath)
            ? agent.skillTargetPath : agent.skillsDir))
    }
    func syncInstalledSkillsOnLaunch() {
        guard Bundle.main.object(forInfoDictionaryKey: "ClipSlotsIsolatedCandidate") as? Bool != true else { return }
        refresh()
        perform(detectedAgents.filter { states[$0.id] == .needsUpdate }, silent: true)
    }
    func removeAllSkillDirectoriesSilently() {
        // App removal already explicitly authorized. Never remove unrelated/custom
        // directories; managed custom copies are archived outside the skills tree.
        for agent in allAgents {
            try? ClipFlowSkillInstallation.uninstall(directory: URL(fileURLWithPath: agent.skillsDir))
        }
    }
}
