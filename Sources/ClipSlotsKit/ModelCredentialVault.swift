import Foundation

/// The sole model-center secret boundary. Migration copies into a new item;
/// legacy credentials remain available to already queued snapshots.
public enum ModelCredentialVault {
    public static func store(_ reference: ModelCredentialReference) -> AgentKeychain {
        AgentKeychain.cached(service: reference.service, account: reference.account)
    }

    /// Opening a conversation may check readiness, but never requests system
    /// authorization or calls the vendor. Explicit authorization may migrate a legacy key.
    public static func keyState(for profile: ModelProfile, authorize: Bool = false) async -> AgentKeychainState {
        guard profile.requiresKey, !profile.isCLI else { return .init(suffix: nil, error: nil) }
        if authorize {
            do {
                let key = try await read(profile: profile, retryAfterFailure: true)
                return .init(suffix: key.map { _ in "••••" }, error: nil)
            } catch is CancellationError {
                return .init(suffix: nil, error: .readCancelled)
            } catch {
                return .init(suffix: nil, error: error as? AgentKeychainError ?? .encodingFailed)
            }
        }
        let target = await store(.init(profile: profile)).keyStateAsync()
        if target.hasKey || target.error != nil || Task.isCancelled { return target }
        guard let source = profile.credentialMigrationSource, source != .init(profile: profile) else { return target }
        return await store(source).keyStateAsync()
    }

    public static func read(profile: ModelProfile, retryAfterFailure: Bool = false,
                            timeout: TimeInterval = AgentCredentialAccess.authorizationTimeout) async throws -> String? {
        guard profile.requiresKey, !profile.isCLI else { return nil }
        return try await read(reference: .init(profile: profile), migrationSource: profile.credentialMigrationSource,
                              retryAfterFailure: retryAfterFailure, timeout: timeout)
    }
    public static func read(reference: ModelCredentialReference,
                            migrationSource: ModelCredentialReference? = nil, retryAfterFailure: Bool = false,
                            timeout: TimeInterval = AgentCredentialAccess.authorizationTimeout) async throws -> String? {
        func readItem(_ reference: ModelCredentialReference) async throws -> String? {
            let item = store(reference)
            return try await AgentCredentialAccess.wait(timeout: timeout) {
                try item.readAPIKeyResult(retryAfterFailure: retryAfterFailure)
            }
        }
        if let value = try await readItem(reference) { return value }
        guard let source = migrationSource, source != reference,
              let value = try await readItem(source) else { return nil }
        try Task.checkCancellation()
        try await write(value, to: reference)
        return value
    }
    public static func write(_ key: String, to reference: ModelCredentialReference) async throws {
        guard ModelAPIBatchParser.validKey(key) else { throw ModelWorkspaceError.credential }
        try await Task.detached(priority: .userInitiated) { try store(reference).writeAPIKey(key) }.value
    }
    public static func delete(_ reference: ModelCredentialReference) async throws {
        try await Task.detached(priority: .userInitiated) { try store(reference).deleteAPIKey() }.value
    }
}

public final class ModelManagedSecretStore: AgentSecretStore, @unchecked Sendable {
    private let reference: ModelCredentialReference
    private let migrationSource: ModelCredentialReference?
    public init(profile: ModelProfile) {
        reference = .init(profile: profile)
        migrationSource = profile.credentialMigrationSource
    }
    public func readAPIKey() -> String? { try? readAPIKeyResult() }
    public func readAPIKeyResult() throws -> String? {
        let target = ModelCredentialVault.store(reference)
        if let key = try target.readAPIKeyResult() { return key }
        guard let migrationSource, migrationSource != reference,
              let key = try ModelCredentialVault.store(migrationSource).readAPIKeyResult() else { return nil }
        try target.writeAPIKey(key)
        return key
    }
    public func writeAPIKey(_ key: String) throws { try ModelCredentialVault.store(reference).writeAPIKey(key) }
    public func deleteAPIKey() throws { try ModelCredentialVault.store(reference).deleteAPIKey() }
}
