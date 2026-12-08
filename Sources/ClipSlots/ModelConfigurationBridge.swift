import Foundation
import ClipSlotsKit

/// Read by Agent/backend and canvas selectors without subscribing their trees.
/// Keep this bridge independent of the workspace view/store so focused backend
/// integration tests compile the same production implementation.
enum ModelConfigurationBridge {
    static let openNotification = Notification.Name("com.clipslots.models.openConfiguration")
    static func openCenter() {
        NotificationCenter.default.post(name: openNotification, object: nil)
    }
    private static let lock = NSLock()
    private static var document = ModelWorkspaceDocument()
    static func update(_ document: ModelWorkspaceDocument) {
        lock.lock(); self.document = document; lock.unlock()
        AgentBackendCoordinator.broadcastChange()
    }
    static func profile(_ purpose: ModelPurpose) -> ModelProfile? {
        lock.lock(); defer { lock.unlock() }
        guard let raw = document.profiles.first(where: {
            $0.id == document.defaults[purpose.rawValue] && $0.enabled && $0.kind == purpose.kind
        }) else { return nil }
        return try? ModelManagedResolver.resolve(raw, document: document, scope: .init(purpose: purpose))
    }
    static func agentProfiles() -> [ModelProfile] {
        lock.lock(); defer { lock.unlock() }
        return document.profiles.filter { $0.enabled && !$0.isCLI && $0.managedRuntime == nil && $0.kind == .llm && $0.contract.isText }
    }
    static func gatewayProfile(_ purpose: ModelPurpose, pinnedURL: URL? = nil) -> ModelProfile? {
        lock.lock(); defer { lock.unlock() }
        let raw = document.profiles.first { p in
            guard p.enabled, p.managedRuntime == .gateway else { return false }
            if let pinnedURL { return ModelAPIEndpoint.origin(p.endpoint) == ModelAPIEndpoint.origin(pinnedURL.absoluteString) }
            return p.id == document.defaults[ModelSpecialProfiles.gatewayDefault(purpose)]
        }
        return raw.flatMap { try? ModelManagedResolver.resolve($0, document: document, scope: .init(purpose: purpose)) }
    }
    static func hasDefault(_ purpose: ModelPurpose) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return document.defaults[purpose.rawValue] != nil
    }
}
