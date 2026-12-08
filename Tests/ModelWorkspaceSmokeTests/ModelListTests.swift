import Foundation
import ClipSlotsKit

func runModelListTests() async throws -> [(String, Bool)] {
    var checks: [(String, Bool)] = []
    func check(_ value: Bool, _ name: String) { checks.append((name, value)) }
    var profile = ModelProfile()
    profile.id = "discovery-profile"
    profile.endpoint = "https://api.deepseek.com/v1/chat/completions"
    let key = "fixture-model-list-key"
    let transport = FixtureHTTP([
        (#"{"data":[{"id":"deepseek-reasoner"},{"id":"deepseek-chat","display_name":"Chat"},{"id":"deepseek-chat"},{"id":""},{"id":"bad\nid"}]}"#, 200),
        (#"{"nested":{"items":[{"name":"vendor/model","displayName":"Vendor Model"}]}}"#, 200),
        (#"{"data":[]}"#, 200),
        (#"{"data":[{"id":"fixture-model-list-key"}]}"#, 200),
        ("not JSON", 200),
        ("not JSON", 401),
    ])
    let client = ModelEvaluationService(transport: transport)
    let lookup = try ModelListLookup(draft: profile, services: [], headers: ["X-API-Version": "2026"])
    let list = try await client.discover(lookup, key: key)
    let request = await transport.requests.first
    check(profile.name.isEmpty && profile.model.isEmpty &&
          request?.url?.absoluteString == "https://api.deepseek.com/v1/models",
          "DeepSeek discovery works before a draft has a name or ID")
    check(request?.httpMethod == "GET" && request?.httpBody == nil &&
          request?.value(forHTTPHeaderField: "Authorization") == "Bearer " + key &&
          request?.value(forHTTPHeaderField: "X-API-Version") == "2026",
          "model listing sends one read-only request using configured authentication")
    check(list.map(\.id) == ["deepseek-chat", "deepseek-reasoner"] && list.first?.title == "Chat",
          "list preserves genuine IDs and display names, sorted with duplicate and invalid rows removed")
    var custom = ModelServiceConnection()
    custom.name = "Fixture custom"; custom.baseURL = "https://relay.example.com/proxy/v1"
    custom.discoveryURL = "index?api-version=2026"; custom.discoveryPath = "nested.items"
    custom.authHeader = "X-API-Key"; custom.authPrefix = ""
    var shared = profile; shared.serviceID = custom.id; shared.endpoint = "vendor/generate"; shared.contract = .syncMedia
    let sharedLookup = try ModelListLookup(draft: shared, services: [custom])
    let sharedList = try await client.discover(sharedLookup, key: key)
    let sharedRequest = await transport.requests.last
    check(sharedRequest?.url?.absoluteString == "https://relay.example.com/proxy/v1/index?api-version=2026" &&
          sharedRequest?.value(forHTTPHeaderField: "X-API-Key") == key &&
          sharedRequest?.value(forHTTPHeaderField: "Authorization") == nil &&
          sharedList.first?.id == "vendor/model" && sharedLookup.sharedCredential?.account == custom.keyAccount,
          "shared service lookup honors configured endpoint, response path and service key")
    shared.endpoint = "https://other.example.com/vendor/generate"
    check((try? ModelListLookup(draft: shared, services: [custom])) == nil, "shared profile cannot cross origins")
    custom.discoveryURL = "https://other.example.com/index"
    shared.endpoint = "vendor/generate"
    check((try? ModelListLookup(draft: shared, services: [custom])) == nil, "shared discovery endpoint cannot cross origins")
    custom.discoveryURL = ""; shared.endpoint = ""; shared.contract = .chatCompletions
    check(try ModelListLookup(draft: shared, services: [custom]).url.path == "/proxy/v1/models",
          "new compatible profile can fetch from its shared base before entering a generation path")
    var publicAPI = profile; publicAPI.endpoint = "http://localhost:1234/tenant/v1/responses/?api-version=2026"
    publicAPI.contract = .responses; publicAPI.requiresKey = false
    let publicLookup = try ModelListLookup(draft: publicAPI, services: [])
    let empty = try await client.discover(publicLookup, key: nil)
    let noKey = await transport.requests.last
    check(empty.isEmpty && noKey?.value(forHTTPHeaderField: "Authorization") == nil &&
          noKey?.url?.absoluteString == "http://localhost:1234/tenant/v1/models?api-version=2026",
          "public or loopback listing requires no key, preserving proxy prefix and safe version query")
    let count = await transport.count()
    do {
        _ = try await client.discover(lookup, key: nil)
        check(false, "missing key fails before requesting")
    } catch ModelWorkspaceError.credential { check(await transport.count() == count, "missing key fails before requesting") }
    for label in ["echoed credential", "invalid JSON"] {
        do { _ = try await client.discover(lookup, key: key); check(false, "\(label) does not yield models") }
        catch ModelWorkspaceError.response { check(true, "\(label) does not yield models") }
    }
    do { _ = try await client.discover(lookup, key: key); check(false, "permission failure reported as HTTP status") }
    catch ModelWorkspaceError.http(401) { check(true, "permission failure reported as HTTP status") }
    var invalid = profile; invalid.endpoint = "https://relay.example.com/custom/create"
    check((try? ModelListLookup(draft: invalid, services: [])) == nil, "unsupported URL is not guessed")
    invalid.endpoint = "http://relay.example.com/v1/chat/completions"
    check((try? ModelListLookup(draft: invalid, services: [])) == nil, "remote plaintext is rejected")
    check((try? ModelListLookup(draft: profile, services: [], headers: ["Host": "other.example.com"])) == nil,
          "transport headers cannot override the discovery host")

    let binding = try ModelCredentialBinding(profile: profile, scope: .canvasText)
    var document = ModelWorkspaceDocument(); document.credentialBindings = [binding.id: binding]
    check(lookup.savedBinding(profileID: profile.id, scope: .canvasText, document: document) == binding &&
          lookup.savedBinding(profileID: profile.id, scope: .agent, document: document) == nil,
          "a lookup can read only the selected purpose's saved key")
    invalid.endpoint = "https://other.example.com/v1/chat/completions"
    let changed = try ModelListLookup(draft: invalid, services: [])
    check(changed.savedBinding(profileID: profile.id, scope: .canvasText, document: document) == nil,
          "changing service origin bars reuse of the previous saved key")
    return checks
}
