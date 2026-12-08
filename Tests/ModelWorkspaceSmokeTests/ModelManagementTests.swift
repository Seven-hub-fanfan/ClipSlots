import Foundation
import ClipSlotsKit

private actor ManagementVaultFixture {
    var values: [String: String] = [:]
    var writes = 0
    var failAt: Int?
    init(failAt: Int? = nil) { self.failAt = failAt }
    func write(_ reference: ModelCredentialReference, key: String) throws {
        writes += 1
        if writes == failAt { throw ModelWorkspaceError.credential }
        values[reference.account] = key
    }
    func delete(_ reference: ModelCredentialReference) { values[reference.account] = nil }
    var count: Int { values.count }
}

func runModelManagementTests(root: URL) async throws -> [(String, Bool)] {
    var checks: [(String, Bool)] = []
    func check(_ value: Bool, _ name: String) { checks.append((name, value)) }
    var p = ModelProfile(); p.id = "model-fixture"; p.name = "Fixture"; p.model = "fixture"
    p.endpoint = "https://api.example.com/v1/chat/completions"
    var document = ModelWorkspaceDocument(); document.profiles = [p]
    ModelManagedResolver.prepareLegacyBindings(in: &document)
    let agent = try ModelManagedResolver.resolve(p, document: document, scope: .agent)
    let canvas = try ModelManagedResolver.resolve(p, document: document, scope: .canvasAgent)
    check(agent.keyAccount != canvas.keyAccount, "same model has independent Agent and canvas Agent credentials")
    check(agent.credentialMigrationSource?.account == p.keyAccount, "legacy migration carries only an opaque source reference")
    let original = document
    ModelManagedResolver.prepareLegacyBindings(in: &document)
    check(document == original, "credential migration metadata is idempotent")
    var altered = p; altered.endpoint = "https://different.example.com/chat"
    check((try? ModelManagedResolver.resolve(altered, document: document, scope: .agent)) == nil,
          "changing endpoint origin cannot reuse an authorized credential binding")
    check((try? ModelProfile.validateURL("http://example.com/chat")) == nil, "remote plaintext API endpoint rejected")
    check((try? ModelProfile.validateURL("http://127.0.0.1:8080/chat")) != nil, "loopback development endpoint accepted")

    let secret = "fixture-secret-for-management"
    let batch = try ModelAPIBatchParser.parse("""
    agent\tFirst\tmodel-a\thttps://api.example.com/chat\t\(secret)
    canvasImage\tSecond\tmodel-b\thttps://api.example.com/images\tfixture-image-secret
    """)
    check(batch.count == 2 && batch[1].profile.contract == .imageGenerations, "multi-model TSV parses typed secure drafts")
    check(!String(reflecting: batch[0]).contains(secret), "batch debug representation does not expose credentials")
    check((try? ModelAPIBatchParser.parse("agent\tMissing")) == nil, "incomplete batch rejected before secret writes")
    check((try? ModelAPIBatchParser.parse("""
    [{"scope":"agent","name":"Fixture","model":"a","endpoint":"http://remote.example/chat","key":"fixture-key"}]
    """)) == nil, "batch rejects remote HTTP before storing credentials")
    check(!ModelAPIBatchParser.validKey("secret\r\nInjected: header"), "credential header injection rejected")
    let entries = [ModelAPIBatchEntry(profile: p, scope: .agent, key: secret),
                   ModelAPIBatchEntry(profile: p, scope: .canvasAgent, key: "fixture-canvas-secret")]
    let plan = try ModelAPIConfigurationPlan(entries: entries, document: document,
                                           defaults: [.agent: p.id, .canvasAgent: p.id])
    let bytes = try JSONEncoder().encode(plan.document)
    check(!String(decoding: bytes, as: UTF8.self).contains(secret), "configuration JSON contains no batch key bytes")
    let vault = ManagementVaultFixture()
    let saved = try await plan.commit(writeSecret: { try await vault.write($0, key: $1) },
                                     deleteSecret: { await vault.delete($0) }, saveDocument: { $0 })
    check(await vault.count == 2 && saved.defaults[ModelPurpose.canvasAgent.rawValue] == p.id,
          "batch commits all independent secrets and route changes")
    let failing = ManagementVaultFixture(failAt: 2)
    do {
        _ = try await plan.commit(writeSecret: { try await failing.write($0, key: $1) },
                                 deleteSecret: { await failing.delete($0) }, saveDocument: { _ in
            throw ModelWorkspaceError.invalid("Unexpected persistence")
        })
        check(false, "failed batch rolls back all created credentials")
    } catch { check(await failing.count == 0, "failed batch rolls back all created credentials") }
    let conflict = ManagementVaultFixture()
    do {
        _ = try await plan.commit(writeSecret: { try await conflict.write($0, key: $1) },
                                 deleteSecret: { await conflict.delete($0) }, saveDocument: { _ in
            throw ModelWorkspaceError.conflict
        })
        check(false, "revision conflict rolls back new credential writes")
    } catch { check(await conflict.count == 0, "revision conflict rolls back new credential writes") }
    check((try? ModelAPIConfigurationPlan(entries: [entries[0], entries[0]], document: document)) == nil,
          "duplicate model and purpose batch entries rejected")
    var other = p; other.id = "other-profile"; other.name = secret
    check((try? ModelAPIConfigurationPlan(entries: [entries[0],
        .init(profile: other, scope: .agent, key: "fixture-other-secret")], document: document)) == nil,
        "a key from one batch row cannot be persisted in another model metadata")
    var conflicting = p; conflicting.name = "different alias"
    check((try? ModelAPIConfigurationPlan(entries: [entries[0],
        .init(profile: conflicting, scope: .canvasAgent, key: "fixture-other-secret")], document: document)) == nil,
        "conflicting metadata for the same model is rejected before writes")

    var rates = ModelPricing(); rates.inputPerMillion = 2; rates.outputPerMillion = 6
    check(rates.estimate(input: 1_000_000, output: 500_000) == 5, "token estimate uses explicit configured rates")
    check(rates.estimate(input: nil, output: 500_000) == nil, "missing provider usage never becomes a zero-cost estimate")
    let usage = ModelTokenUsage.parse(["usage": ["prompt_tokens": 123, "completion_tokens": 45]])
    check(usage.input == 123 && usage.output == 45, "real OpenAI token usage decoded")
    let gemini = ModelTokenUsage.parse(["usageMetadata": ["promptTokenCount": 23, "candidatesTokenCount": 5]])
    check(gemini.input == 23 && gemini.output == 5, "real Gemini token usage decoded")
    check(ModelTokenUsage.parse([:]).input == nil, "missing tokens remain unknown")
    p.pricing = rates; p.usageScope = .canvasAgent; p.name = "=SUM(1,2)"
    let record = ModelUsageRecord(id: "request-fixture", profile: p, startedAt: Date(),
                                 outcome: .succeeded, usage: usage)
    let ledger = ModelUsageLedger(root: root.appendingPathComponent("usage"))
    try await ledger.record(record); try await ledger.record(record)
    let stored = try await ledger.load()
    check(stored.count == 1 && stored[0].scope == .canvasAgent, "ledger de-duplicates a request and preserves consumer scope")
    check(ModelUsageLedger.csv(stored).contains("'=SUM"), "billing CSV prevents spreadsheet formula execution")
    check(!String(decoding: try JSONEncoder().encode(stored), as: UTF8.self).contains("endpoint"),
          "usage ledger excludes request URLs and payloads")
    var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ModelWorkspaceDocument())) as! [String: Any]
    old["news"] = [["title": "legacy"]]; old["newsSources"] = []
    let restored = try JSONDecoder().decode(ModelWorkspaceDocument.self, from: JSONSerialization.data(withJSONObject: old))
    check(restored.profiles.isEmpty, "removing news keeps old workspace documents readable")
    check(!String(decoding: try JSONEncoder().encode(restored), as: UTF8.self).contains("newsSources"),
          "removed news configuration is no longer persisted")

    var streamFilter = ModelStreamSecretFilter(secret: secret)
    var accumulator = AgentStreamAccumulator()
    let reflected = "prefix " + secret + " suffix"
    for character in reflected {
        for event in streamFilter.feed(.content(String(character))) { accumulator.ingest(event) }
    }
    for event in streamFilter.finish() { accumulator.ingest(event) }
    check(accumulator.content == "prefix [已隐藏] suffix", "credential split into one-character SSE frames never reaches content")
    var toolsFilter = ModelStreamSecretFilter(secret: secret)
    var toolsAccumulator = AgentStreamAccumulator()
    for piece in ["{\"value\":\"", String(secret.prefix(6)), String(secret.dropFirst(6)), "\"}"] {
        for event in toolsFilter.feed(.toolCall(index: 0, id: "fixture-call", name: piece == "{\"value\":\"" ? "fixture_tool" : nil,
            argumentsDelta: piece)) { toolsAccumulator.ingest(event) }
    }
    for event in toolsFilter.finish() { toolsAccumulator.ingest(event) }
    check(toolsAccumulator.toolCalls.first?.argumentsJSON == "{\"value\":\"[已隐藏]\"}",
          "tool arguments are filtered before execution and history")
    var partialDecoder = AgentSSEDecoder()
    let partial = partialDecoder.feed("data: {\"usage\":{\"completion_tokens\":7}}\n\n")
    var partialAccumulator = AgentStreamAccumulator()
    partial.forEach { partialAccumulator.ingest($0) }
    check(partialAccumulator.usage?.hasPromptTokens == false && partialAccumulator.usage?.hasCompletionTokens == true,
          "stream preserves missing input tokens instead of reporting zero")
    var unsafeProfile = p; unsafeProfile.parameters = ["note": .string(secret)]
    check((try? ModelAPIConfigurationPlan(entries: [.init(profile: unsafeProfile, scope: .agent, key: secret)], document: document)) == nil,
          "batch rejects credentials hidden inside exportable model metadata")

    var question = ModelQuestion(); question.prompt = "fixture"
    let echo = FixtureHTTP([("{\"choices\":[{\"message\":{\"content\":\"\(secret)\"}}]}", 200)])
    do {
        _ = try await ModelEvaluationService(transport: echo).submit(question: question, profile: p, key: secret, didConfirmTask: { _ in })
        check(false, "reflected credential response rejected before result persistence")
    } catch { check(true, "reflected credential response rejected before result persistence") }
    let measured = FixtureHTTP([("{\"choices\":[{\"message\":{\"content\":\"OK\"}}],\"usage\":{\"prompt_tokens\":123,\"completion_tokens\":4}}", 200)])
    let measuredID = "measured-fixture-" + UUID().uuidString
    let output = try await ModelEvaluationService(transport: measured).submit(question: question, profile: p, key: secret,
        usageID: measuredID, didConfirmTask: { _ in })
    check(output?.usage.input == 123 && output?.usage.output == 4, "model request returns measured provider usage")
    let actualRecord = try await ModelUsageLedger.shared.load().first { $0.id == measuredID }
    check(actualRecord?.inputTokens == 123 && actualRecord?.scope == .canvasAgent, "actual API path records attributed usage")
    var asyncProfile = p; asyncProfile.kind = .video; asyncProfile.contract = .asyncMedia
    asyncProfile.asynchronous.queryURL = "https://foreign.example.com/jobs/{id}"
    let blockedHTTP = FixtureHTTP()
    do {
        _ = try await ModelEvaluationService(transport: blockedHTTP).query(profile: asyncProfile, key: secret, taskID: "fixture")
        check(false, "cross-origin task polling rejected before transmitting credential")
    } catch { check(await blockedHTTP.count() == 0, "cross-origin task polling rejected before transmitting credential") }
    for provider in CanvasCloudConfiguration.Provider.allCases {
        let profile = ModelSpecialProfiles.cloud(provider)
        check((try? profile.validate()) != nil, "central native provider metadata validates: " + provider.rawValue)
    }
    return checks
}
