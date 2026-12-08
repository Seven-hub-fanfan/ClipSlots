#if DEBUG
import AppKit

@MainActor
enum ClipFlowAccountRegression {
    static func runIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["CLIPFLOW_ACCOUNT_REGRESSION"],
              path.hasPrefix("/private/tmp/clipflow-account-") else { return }
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in await run() }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { _ in exit(2) }
        NSApplication.shared.run()
        exit(2)
    }

    private static func run() async {
        var failures = 0
        var checks = 0
        func check(_ condition: Bool, _ description: String) {
            checks += 1
            if !condition { failures += 1 }
            print("\(condition ? "PASS" : "FAIL") \(description)")
        }
        let key = "sb_publishable_example"
        let host = "https://api.clipflow.example"
        let website = "https://clipflow.example"
        let client = "f9bfea0c-c798-4fc7-bc60-b5ce769f36e2"
        let config = ClipFlowAccountConfiguration(url: host, key: key, website: website, clientID: client)!
        let network = URLSessionConfiguration.ephemeral
        network.protocolClasses = [BrowserAuthFixture.self]
        let api = ClipFlowAccountAPI(config, session: URLSession(configuration: network))
        let vault = BrowserFixtureVault()
        let app = ClipFlowAccountStore(api: api, tokenStore: vault)
        let scheme = ClipFlowWebAuthorization.scheme
        let launch = URL(string: "\(scheme)://oauth/open")!
        func callback(_ query: String) -> URL { URL(string: "\(scheme)://oauth/callback?\(query)")! }
        func values(_ url: URL?) -> [String: String] {
            guard let url, let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return [:] }
            return Dictionary(uniqueKeysWithValues: params.map { ($0.name, $0.value ?? "") })
        }
        let disabled = ClipFlowAccountStore(api: nil, tokenStore: vault)
        var opened: [URL] = []
        let open: (URL) -> Bool = { opened.append($0); return true }
        await disabled.receive(launch, open: open)
        check(opened.isEmpty && BrowserAuthFixture.requests.isEmpty, "an unconfigured build never opens a website or contacts Auth")
        check(ClipFlowAccountConfiguration(url: "http://api.clipflow.example", key: key, website: website, clientID: client) == nil
              && ClipFlowAccountConfiguration(url: host, key: "sb_secret_example", website: website, clientID: client) == nil
              && ClipFlowAccountConfiguration(url: host, key: key, website: website + "/other", clientID: client) == nil,
              "requires public credentials and two HTTPS origins")
        check(ClipFlowWebAuthorization.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
              == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", "matches the RFC 7636 S256 test vector")
        await app.receive(callback("code=fake&state=\(String(repeating: "a", count: 43))"), open: open)
        check(BrowserAuthFixture.requests.isEmpty, "unsolicited callbacks cannot establish a session")
        await app.receive(launch, open: open)
        await app.receive(launch, open: open)
        let first = values(opened.last)
        check(app.waitingForBrowser && opened.count == 1 && opened.last?.host == "clipflow.example"
              && opened.last?.path == "/oauth/start" && first["state"]?.count == 43
              && first["challenge"]?.count == 43 && first.count == 2,
              "the website's open link starts one browser login with no verifier in its URL")
        let state = first["state"] ?? ""
        for query in ["code=one&state=\(String(repeating: "a", count: 43))", "code=one&state=\(state)&code=two",
                      "code=one&state=\(state)#access_token=value", "access_token=token&state=\(state)"] {
            await app.receive(callback(query), open: open)
        }
        check(BrowserAuthFixture.requests.isEmpty && app.waitingForBrowser,
              "callbacks with a wrong state, duplicate code or URL tokens cannot consume the pending attempt")
        app.openWebsite(open: open)
        let second = values(opened.last)
        await app.receive(callback("code=old&state=\(state)"), open: open)
        check(app.waitingForBrowser && second["state"] != state && BrowserAuthFixture.requests.isEmpty,
              "reopening invalidates the first browser attempt")
        let final = callback("code=approved&state=\(second["state"] ?? "")")
        await app.receive(final, open: open)
        let tokenRequest = BrowserAuthFixture.requests.first
        let requestVerifier = tokenRequest?.fields["code_verifier"] ?? ""
        check(tokenRequest?.path == "/auth/v1/oauth/token" && tokenRequest?.fields["grant_type"] == "authorization_code"
              && tokenRequest?.fields["code"] == "approved" && tokenRequest?.fields["client_id"] == client
              && tokenRequest?.fields["redirect_uri"] == website + "/oauth/return"
              && second["challenge"] == ClipFlowWebAuthorization.challenge(for: requestVerifier),
              "the App exchanges only the website's one-time code with its matching private verifier")
        let saved = try? await vault.load()
        check(app.identity?.email == "account@example.com" && saved == "first-refresh" && !app.waitingForBrowser,
              "the userinfo response establishes the identity and only the refresh token is persisted")
        let count = BrowserAuthFixture.requests.count
        await app.receive(final, open: open)
        await app.receive(launch, open: open)
        check(BrowserAuthFixture.requests.count == count && opened.count == 2,
              "replayed callbacks and open links do not start another session")
        let reopened = ClipFlowAccountStore(api: api, tokenStore: vault)
        await reopened.restoreIfNeeded()
        let rotated = try? await vault.load()
        check(reopened.identity == app.identity && rotated == "rotated-refresh",
              "the OAuth client refreshes and restores the same user")
        await reopened.signOut()
        let empty = (try? await vault.load()) == nil
        check(reopened.identity == nil && empty, "sign-out clears the desktop session locally")
        reopened.openWebsite(open: open)
        await reopened.receive(callback("error=access_denied&state=\(values(opened.last)["state"] ?? "")"), open: open)
        check(reopened.issue?.error == .denied && !reopened.waitingForBrowser, "a confirmed browser refusal returns to a retryable login")
        reopened.openWebsite { _ in false }
        check(reopened.issue?.error == .browserUnavailable && !reopened.waitingForBrowser, "a browser launch failure is actionable")
        print("\(checks - failures)/\(checks) website handoff checks passed.")
        exit(failures == 0 ? 0 : 1)
    }
}

private actor BrowserFixtureVault: ClipFlowAccountTokenStore {
    private var token: String?
    func load() throws -> String? { token }
    func save(_ refreshToken: String) throws { token = refreshToken }
    func clear() throws { token = nil }
}

private final class BrowserAuthFixture: URLProtocol {
    struct Message { let path: String; let fields: [String: String] }
    private static let lock = NSLock()
    private static var history: [Message] = []
    static var requests: [Message] {
        lock.lock(); defer { lock.unlock() }
        return history
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(contentsOf: buffer.prefix(n))
            }
        }
        var keys = URLComponents()
        keys.percentEncodedQuery = String(decoding: body, as: UTF8.self)
        let fields = Dictionary(uniqueKeysWithValues: (keys.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        Self.lock.lock(); Self.history.append(.init(path: url.path, fields: fields)); Self.lock.unlock()
        let status: Int
        let reply: String
        switch url.path {
        case "/auth/v1/oauth/token":
            let refresh = fields["grant_type"] == "refresh_token"
            status = 200
            reply = """
               {"access_token":"issued-access","refresh_token":"\(refresh ? "rotated" : "first")-refresh","expires_in":3600}
               """
        case "/auth/v1/oauth/userinfo":
            status = request.value(forHTTPHeaderField: "Authorization") == "Bearer issued-access" ? 200 : 401
            reply = #"{"sub":"423f1067-2e2c-4fb8-91a8-0211c9265f15","email":"account@example.com","email_verified":true}"#
        case "/auth/v1/logout": status = 204; reply = ""
        default: status = 404; reply = "{}"
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                               headerFields: ["Content-Type": "application/json"])!,
                            cacheStoragePolicy: .notAllowed)
        if !reply.isEmpty { client?.urlProtocol(self, didLoad: Data(reply.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}
#endif
