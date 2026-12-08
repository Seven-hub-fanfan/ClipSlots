import CryptoKit
import Foundation
import Security

struct ClipFlowAccountConfiguration: Sendable {
    let origin: URL
    let website: URL
    let publishableKey: String
    let clientID: UUID

    init?(url: String?, key: String?, website: String?, clientID: String?) {
        guard let origin = Self.httpsOrigin(url), let website = Self.httpsOrigin(website),
              let key, key.range(of: #"\Asb_publishable_[A-Za-z0-9_-]+\z"#, options: .regularExpression) != nil,
              let clientID, let uuid = UUID(uuidString: clientID) else { return nil }
        self.origin = origin
        self.website = website
        self.publishableKey = key
        self.clientID = uuid
    }

    private static func httpsOrigin(_ value: String?) -> URL? {
        guard let value, let parts = URLComponents(string: value),
              parts.scheme == "https", let host = parts.host, host.contains("."),
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.path.isEmpty || parts.path == "/",
              parts.query == nil, parts.fragment == nil else { return nil }
        return parts.url
    }

    var redirectURI: URL { website.appendingPathComponent("oauth/return") }
    var client: String { clientID.uuidString.lowercased() }
    var keychainAccount: String { "\(origin.host ?? ""):\(client)" }

    static func bundled(in bundle: Bundle = .main) -> Self? {
        Self(url: bundle.object(forInfoDictionaryKey: "ClipFlowAuthURL") as? String,
             key: bundle.object(forInfoDictionaryKey: "ClipFlowAuthPublishableKey") as? String,
             website: bundle.object(forInfoDictionaryKey: "ClipFlowAuthWebsiteURL") as? String,
             clientID: bundle.object(forInfoDictionaryKey: "ClipFlowAuthDesktopClientID") as? String)
    }
}

struct ClipFlowAccountIdentity: Equatable, Sendable {
    let id: UUID
    let email: String
}

struct ClipFlowAccountSession: Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int
    let user: ClipFlowAccountIdentity
}

enum ClipFlowAccountError: Error, Equatable {
    case browserUnavailable, denied, expired, sessionExpired, keychain, network, server
}

struct ClipFlowWebAuthorization: Sendable {
    static let scheme = "com.clipslots.app.account"
    static let lifetime: TimeInterval = 10 * 60

    let url: URL
    let verifier: String
    let state: String
    let expiresAt: Date

    init(website: URL, now: Date = Date()) throws {
        verifier = try Self.random()
        state = try Self.random()
        expiresAt = now.addingTimeInterval(Self.lifetime)
        var parts = URLComponents(url: website.appendingPathComponent("oauth/start"), resolvingAgainstBaseURL: false)
        parts?.queryItems = [.init(name: "challenge", value: Self.challenge(for: verifier)),
                             .init(name: "state", value: state)]
        guard let url = parts?.url else { throw ClipFlowAccountError.browserUnavailable }
        self.url = url
    }

    enum Incoming: Equatable {
        case open
        case code(String, state: String)
        case failure(state: String)

        init?(_ url: URL) {
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  parts.scheme == ClipFlowWebAuthorization.scheme, parts.host == "oauth",
                  parts.port == nil, parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
            if parts.percentEncodedPath == "/open" && parts.query == nil {
                self = .open
                return
            }
            guard parts.percentEncodedPath == "/callback", let items = parts.queryItems, items.count == 2,
                  let state = items.first(where: { $0.name == "state" })?.value,
                  state.range(of: #"\A[A-Za-z0-9_-]{43}\z"#, options: .regularExpression) != nil else { return nil }
            if let code = items.first(where: { $0.name == "code" })?.value,
               code.range(of: #"\A[A-Za-z0-9_-]{1,512}\z"#, options: .regularExpression) != nil {
                self = .code(code, state: state)
            } else if items.contains(where: { $0.name == "error" && $0.value == "access_denied" }) {
                self = .failure(state: state)
            } else { return nil }
        }
    }

    static func challenge(for value: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(value.utf8))))
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ClipFlowAccountError.browserUnavailable
        }
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

struct ClipFlowAccountAPI: Sendable {
    let configuration: ClipFlowAccountConfiguration
    private let urlSession: URLSession

    init(_ configuration: ClipFlowAccountConfiguration, session: URLSession = ClipFlowAccountAPI.defaultSession) {
        self.configuration = configuration
        self.urlSession = session
    }

    private static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config, delegate: ClipFlowAccountNoRedirects(), delegateQueue: nil)
    }()

    func exchange(code: String, attempt: ClipFlowWebAuthorization) async throws -> ClipFlowAccountSession {
        try await token(fields: [
            ("grant_type", "authorization_code"), ("code", code),
            ("redirect_uri", configuration.redirectURI.absoluteString), ("code_verifier", attempt.verifier)
        ], refreshing: false)
    }

    func refresh(_ token: String, onRotation: ((String) async throws -> Void)? = nil) async throws -> ClipFlowAccountSession {
        try await self.token(fields: [("grant_type", "refresh_token"), ("refresh_token", token)],
                             refreshing: true, onRotation: onRotation)
    }

    func revokeCurrentSession(accessToken: String) async throws {
        var parts = URLComponents(url: configuration.origin.appendingPathComponent("auth/v1/logout"),
                                  resolvingAgainstBaseURL: false)
        parts?.queryItems = [.init(name: "scope", value: "local")]
        guard let url = parts?.url else { throw ClipFlowAccountError.server }
        var request = request(url, bearer: accessToken)
        request.httpMethod = "POST"
        _ = try await send(request)
    }

    private func token(fields: [(String, String)], refreshing: Bool,
                       onRotation: ((String) async throws -> Void)? = nil) async throws -> ClipFlowAccountSession {
        var request = request(configuration.origin.appendingPathComponent("auth/v1/oauth/token"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = (fields + [("client_id", configuration.client)]).map(URLQueryItem.init(name:value:))
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let data = try await send(request, refreshing: refreshing)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let tokens = try? decoder.decode(Tokens.self, from: data),
              !tokens.accessToken.isEmpty, !tokens.refreshToken.isEmpty,
              (1...31_536_000).contains(tokens.expiresIn) else { throw ClipFlowAccountError.server }
        // A transient profile failure must not discard a newly rotated refresh token.
        try await onRotation?(tokens.refreshToken)

        let profile = try await send(self.request(configuration.origin.appendingPathComponent("auth/v1/oauth/userinfo"),
                                                  bearer: tokens.accessToken))
        guard let user = try? decoder.decode(Claims.self, from: profile), user.emailVerified,
              user.email.contains("@") else { throw ClipFlowAccountError.server }
        return .init(accessToken: tokens.accessToken, refreshToken: tokens.refreshToken, expiresIn: tokens.expiresIn,
                     user: .init(id: user.sub, email: user.email))
    }

    private func request(_ url: URL, bearer: String? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(configuration.publishableKey, forHTTPHeaderField: "apikey")
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func send(_ request: URLRequest, refreshing: Bool = false) async throws -> Data {
        let (data, raw): (Data, URLResponse)
        do { (data, raw) = try await urlSession.data(for: request) }
        catch let error as URLError where error.code != .cancelled { throw ClipFlowAccountError.network }
        guard let response = raw as? HTTPURLResponse else { throw ClipFlowAccountError.server }
        guard (200..<300).contains(response.statusCode) else {
            let error = (try? JSONDecoder().decode(Failure.self, from: data))?.error
            if refreshing && error == "invalid_grant" { throw ClipFlowAccountError.sessionExpired }
            if error == "invalid_grant" { throw ClipFlowAccountError.expired }
            throw ClipFlowAccountError.server
        }
        return data
    }

    private struct Tokens: Decodable { let accessToken: String; let refreshToken: String; let expiresIn: Int }
    private struct Claims: Decodable { let sub: UUID; let email: String; let emailVerified: Bool }
    private struct Failure: Decodable { let error: String? }
}

private final class ClipFlowAccountNoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
