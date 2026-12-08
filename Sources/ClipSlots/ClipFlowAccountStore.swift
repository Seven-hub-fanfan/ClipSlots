import AppKit
import Combine
import Foundation
import Security

protocol ClipFlowAccountTokenStore: Sendable {
    func load() async throws -> String?
    func save(_ refreshToken: String) async throws
    func clear() async throws
}

private actor ClipFlowAccountKeychain: ClipFlowAccountTokenStore {
    let project: String

    init(project: String) { self.project = project }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.clipslots.app.account",
         kSecAttrAccount as String: project,
         kSecAttrSynchronizable as String: false]
    }

    func load() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        var data: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &data)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = data as? Data,
              let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            throw ClipFlowAccountError.keychain
        }
        return token
    }

    func save(_ refreshToken: String) throws {
        let data = [kSecValueData as String: Data(refreshToken.utf8)]
        let status = SecItemUpdate(query as CFDictionary, data as CFDictionary)
        if status == errSecItemNotFound {
            guard SecItemAdd(query.merging(data) { _, new in new } as CFDictionary, nil) == errSecSuccess else {
                throw ClipFlowAccountError.keychain
            }
        } else if status != errSecSuccess {
            throw ClipFlowAccountError.keychain
        }
    }

    func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ClipFlowAccountError.keychain }
    }
}

@MainActor
final class ClipFlowAccountStore: ObservableObject {
    enum Operation: Equatable { case restore, webLogin, signOut }

    struct Issue {
        let operation: Operation
        let error: ClipFlowAccountError
    }

    static let shared: ClipFlowAccountStore = {
        let configuration = ClipFlowAccountConfiguration.bundled()
        return ClipFlowAccountStore(api: configuration.map { ClipFlowAccountAPI($0) },
                                    tokenStore: ClipFlowAccountKeychain(project: configuration?.keychainAccount ?? "disabled"))
    }()

    @Published private(set) var identity: ClipFlowAccountIdentity?
    @Published private(set) var operation: Operation?
    @Published private(set) var issue: Issue?
    @Published private(set) var waitingForBrowser = false

    private let api: ClipFlowAccountAPI?
    private let tokenStore: any ClipFlowAccountTokenStore
    private var session: ClipFlowAccountSession?
    private var expiresAt = Date.distantPast
    private var didReadKeychain = false
    private var attempt: ClipFlowWebAuthorization?

    var isConfigured: Bool { api != nil }

    init(api: ClipFlowAccountAPI?, tokenStore: any ClipFlowAccountTokenStore) {
        self.api = api
        self.tokenStore = tokenStore
    }

    // Local workspaces never read the account Keychain on launch. Open the
    // account panel to restore a previously authenticated session.
    func restoreIfNeeded() async {
        guard let api, operation == nil,
              !didReadKeychain || (session != nil && expiresAt.timeIntervalSinceNow < 60) else { return }
        await perform(.restore) {
            guard let token = try await tokenStore.load() else {
                clearSession()
                return
            }
            do {
                let next = try await api.refresh(token) { try await self.tokenStore.save($0) }
                setSession(next)
            }
            catch ClipFlowAccountError.sessionExpired {
                try await tokenStore.clear()
                clearSession()
                throw ClipFlowAccountError.sessionExpired
            }
        }
    }

    func openWebsite(open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        guard let api, identity == nil, operation == nil else { return }
        issue = nil
        abandonAttempt()
        do {
            let next = try ClipFlowWebAuthorization(website: api.configuration.website)
            attempt = next
            waitingForBrowser = true
            guard open(next.url) else { throw ClipFlowAccountError.browserUnavailable }
        } catch {
            abandonAttempt()
            issue = .init(operation: .webLogin, error: .browserUnavailable)
        }
    }

    func receive(_ url: URL, open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) async {
        guard let api, let incoming = ClipFlowWebAuthorization.Incoming(url) else { return }
        switch incoming {
        case .open:
            guard operation == nil, (attempt?.expiresAt ?? .distantPast) <= Date() else { return }
            await restoreIfNeeded()
            if identity == nil, (attempt?.expiresAt ?? .distantPast) <= Date() { openWebsite(open: open) }
        case .failure(let state), .code(_, let state):
            guard let attempt, attempt.state == state, operation == nil, identity == nil else { return }
            abandonAttempt()
            await perform(.webLogin) {
                guard attempt.expiresAt > Date() else { throw ClipFlowAccountError.expired }
                guard case .code(let code, _) = incoming else { throw ClipFlowAccountError.denied }
                try await accept(api.exchange(code: code, attempt: attempt))
            }
        }
    }

    func abandonAttempt() {
        waitingForBrowser = false
        attempt = nil
    }

    func signOut() async {
        guard let api, let session, operation == nil else { return }
        let expiry = expiresAt
        await perform(.signOut) {
            try await tokenStore.clear()
            clearSession()
            Task {
                // Local sign-out also works offline. If reachable, revoke
                // this device's Supabase session without signing out others.
                if expiry > Date() {
                    try? await api.revokeCurrentSession(accessToken: session.accessToken)
                } else if let refreshed = try? await api.refresh(session.refreshToken) {
                    try? await api.revokeCurrentSession(accessToken: refreshed.accessToken)
                }
            }
        }
    }

    private func accept(_ next: ClipFlowAccountSession) async throws {
        try await tokenStore.save(next.refreshToken)
        setSession(next)
    }

    private func setSession(_ next: ClipFlowAccountSession) {
        session = next
        expiresAt = Date().addingTimeInterval(TimeInterval(next.expiresIn))
        identity = next.user
        didReadKeychain = true
        abandonAttempt()
    }

    private func clearSession() {
        session = nil
        expiresAt = .distantPast
        didReadKeychain = true
        identity = nil
    }

    private func perform(_ operation: Operation, _ work: () async throws -> Void) async {
        self.operation = operation
        issue = nil
        defer { self.operation = nil }
        do { try await work() }
        catch is CancellationError {}
        catch let error as URLError where error.code == .cancelled {}
        catch { issue = Issue(operation: operation, error: error as? ClipFlowAccountError ?? .server) }
    }
}
