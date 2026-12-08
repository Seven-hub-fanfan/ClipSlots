#if DEBUG
import Foundation
import AppKit
import Darwin
import ClipSlotsKit

private final class NativeCloudProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var callback: ((NativeCloudProtocol) -> Void)?
    static func install(_ callback: @escaping (NativeCloudProtocol) -> Void) {
        lock.lock(); self.callback = callback; lock.unlock()
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let callback = Self.callback; Self.lock.unlock(); callback?(self)
    }
    override func stopLoading() {}
    func respond(_ data: Data, status: Int = 200, headers: [String: String] = [:]) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
}

private final class NativeCloudGate: @unchecked Sendable {
    private let lock = NSLock()
    private var request: NativeCloudProtocol?
    private var waiter: CheckedContinuation<NativeCloudProtocol, Never>?
    func received(_ request: NativeCloudProtocol) {
        lock.lock(); let waiter = waiter; self.waiter = nil; self.request = request; lock.unlock()
        waiter?.resume(returning: request)
    }
    func next() async -> NativeCloudProtocol {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let request { lock.unlock(); continuation.resume(returning: request) }
            else { waiter = continuation; lock.unlock() }
        }
    }
}

/// Actual App sessions, graph transactions, media decoder and attachment store.
/// The guarded pre-startup hook uses temporary roots and opens no window.
@MainActor
func runCloudSessionRegression(directory: URL) async -> [String: Any] {
    var checks: [String] = [], failures: [String] = []
    func check(_ value: Bool, _ name: String) {
        if value { checks.append(name) } else { failures.append(name) }
        print("\(value ? "PASS" : "FAIL"): \(name)"); fflush(stdout)
    }
    // Valid local PCM audio exercises AVFoundation decode and exact cache bytes;
    // the fixture does not claim that a provider returned this codec.
    func wave() -> Data {
        var data = Data("RIFF".utf8)
        func word<T: FixedWidthInteger>(_ value: T) {
            var value = value.littleEndian; withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
        }
        let samples = 1600
        word(UInt32(36 + samples * 2)); data.append(Data("WAVEfmt ".utf8)); word(UInt32(16))
        word(UInt16(1)); word(UInt16(1)); word(UInt32(8000)); word(UInt32(16000)); word(UInt16(2)); word(UInt16(16))
        data.append(Data("data".utf8)); word(UInt32(samples * 2))
        for index in 0..<samples { word(Int16(sin(Double(index) * 0.3) * 20000)) }
        return data
    }
    var heldLock: Int32 = -1
    defer { if heldLock >= 0 { _ = flock(heldLock, LOCK_UN); close(heldLock) } }
    do {
        _ = NSApplication.shared
        let store = SlotStoreObservable()
        check(store.ensureCanvasUnfiledGroup(), "native isolated private group created")
        let runs = CanvasCloudRunStore(root: directory)
        let transport = URLSessionConfiguration.ephemeral; transport.protocolClasses = [NativeCloudProtocol.self]
        let client = CanvasCloudClient(http: .init(configuration: transport))
        let audio = wave()
        var slot = 0
        func session(_ name: String, provider: CanvasCloudConfiguration.Provider = .elevenLabs,
                     mode: CanvasCloudConfiguration.Mode = .music, kind: CanvasNodeKind = .audio) throws -> CanvasToolSession {
            slot += 1
            let root = directory.appendingPathComponent(name), storage = CanvasStorage(rootOverride: root)
            let projects = CanvasProjectStorage(rootOverride: root), project = projects.load().activeProjectId
            var config = CanvasCloudConfiguration(); config.provider = provider; config.mode = mode; config.prompt = "fixture"
            var node = CanvasNode(pageId: "fixture", groupId: SpecialSlotStorage.unfiledGroupId, slot: slot,
                                  kind: kind, x: 10, y: 20)
            var tools = CanvasToolConfiguration(); tools.cloudGeneration = config; node.tools = tools
            guard storage.save(.init(nodes: [node]), projectId: project),
                  store.canvasStorage(groupId: node.groupId).set(slot, content: SlotContent(), in: node.groupId)
            else { throw CanvasCloudError.invalid("Fixture seed failed") }
            let canvas = CanvasStore(storage: storage, projectStorage: projects)
            canvas.installAttachmentBridge(id: UUID(), apply: { group, index, attachments, token, away, restore in
                _ = store.applyCanvasAttachmentEdit(groupId: group, slot: index, attachments: attachments,
                    stashToken: token, stashAwayIds: away, restoreIds: restore)
                canvas.noteSlotDataChanged()
            }, discard: { store.discardCanvasAttachmentStash(token: $0) })
            return CanvasToolSession(canvas: canvas, store: store, node: node, attachments: [], cloudClient: client, cloudRuns: runs)
        }
        for action in ["edit", "delete", "switch", "cancel", "projection-failure"] {
            let current = try session(action), gate = NativeCloudGate()
            NativeCloudProtocol.install { gate.received($0) }
            let operation = Task { try await current.performCloud(key: "fixture-key", resume: false) }
            let request = await gate.next()
            check(current.configuration.cloudGeneration?.task?.state == .submitting, "\(action): reservation saved before HTTP starts")
            var edited = current.configuration
            if action == "edit" {
                edited.cloudGeneration?.prompt = "latest user draft"
                current.canvas.editTool(id: current.nodeID, configuration: edited, detail: "user edit")
            } else if action == "delete" { current.canvas.removeNodes(ids: [current.nodeID]) }
            else if action == "switch" { _ = current.canvas.createProject(name: "next project") }
            else if action == "cancel" { operation.cancel() }
            else { current.canvas.flushTextDocuments = { false } }
            request.respond(audio, headers: ["Content-Type": "audio/mpeg", "song-id": "task-\(action)"])
            do { try await operation.value; check(false, "\(action): stops before result projection") }
            catch { check(true, "\(action): stops before result projection") }
            let record = try CanvasCloudRunStore(root: directory).latest(project: current.project, node: current.nodeID, createdAt: current.createdAt)
            check(record?.task.id == "task-\(action)" && record?.task.state == .complete,
                  "\(action): independent receipt retains accepted ID and original provider")
            check(current.attachments.isEmpty, "\(action): no unrequested attachment import")
            if action == "edit" { check(current.configuration == edited, "user edit remains byte-equivalent after remote acceptance") }
            if action == "delete" { check(current.node == nil && current.canvas.nodes.isEmpty, "cloud acceptance never resurrects deleted node") }
            if action == "switch" { check(current.node == nil && current.canvas.nodes.isEmpty, "cloud acceptance never writes into new project") }
            if action == "projection-failure" { current.canvas.flushTextDocuments = nil }
            if action == "edit" {
                var recoveryRequests = 0
                NativeCloudProtocol.install { recoveryRequests += 1; $0.respond(Data(), status: 503) }
                try await current.performRecoveredCloud(key: "fixture-key")
                check(current.configuration.cloudGeneration == edited.cloudGeneration && current.attachments.count == 1 && recoveryRequests == 0,
                      "cached audio recovery preserves latest user draft without HTTP")
            }
        }
        let unknown = try session("unknown"), unknownGate = NativeCloudGate()
        NativeCloudProtocol.install { unknownGate.received($0) }
        let unknownOperation = Task { try await unknown.performCloud(key: "fixture-key", resume: false) }
        let unknownRequest = await unknownGate.next(); unknownRequest.respond(Data("bad response".utf8))
        do { try await unknownOperation.value; check(false, "unknown response stops") } catch { check(true, "unknown response stops") }
        var cleared = unknown.configuration; cleared.cloudGeneration?.task = nil
        unknown.canvas.editTool(id: unknown.nodeID, configuration: cleared, detail: "clear task projection")
        var requestCount = 0
        NativeCloudProtocol.install { requestCount += 1; $0.respond(Data(), status: 503) }
        do { try await unknown.performCloud(key: "fixture-key", resume: false); check(false, "unknown independent guard") }
        catch { check(requestCount == 0, "clearing graph cannot resubmit an independent unknown run") }

        let song = try session("cancelled-audio", provider: .elevenLabs, mode: .music), songGate = NativeCloudGate()
        NativeCloudProtocol.install { songGate.received($0) }
        let music = Task { try await song.performCloud(key: "fixture-key", resume: false) }
        let songRequest = await songGate.next(); music.cancel()
        songRequest.respond(audio, headers: ["Content-Type": "audio/mpeg", "song-id": "local-song-fixture"])
        do { try await music.value; check(false, "audio local cancellation") } catch { check(true, "audio local cancellation") }
        check(song.hasCloudResult && song.attachments.isEmpty, "cancelled audio is cached before import and remains recoverable")
        requestCount = 0; NativeCloudProtocol.install { requestCount += 1; $0.respond(Data(), status: 503) }
        try await song.performRecoveredCloud(key: "")
        check(song.attachments.count == 1 && song.waveform.count == 160 && requestCount == 0, "audio recovery decodes actual media with zero remote requests")
        let persisted = song.attachments[0]
        check(try Data(contentsOf: URL(fileURLWithPath: persisted.storagePath!)) == audio, "native recovered audio exact bytes")
        let history = song.canvas.history.cursor
        try await song.performRecoveredCloud(key: "")
        check(song.attachments.count == 1 && song.canvas.history.cursor == history, "repeated result recovery does not import or add undo entry")
        _ = song.canvas.undo()
        song.attachments = store.canvasSlotAttachments(groupId: song.node!.groupId, slot: song.node!.slot)
        check(song.attachments.isEmpty && song.configuration.resourceAttachmentID == nil, "native cloud result undo removes graph resource and attachment together")
        _ = song.canvas.redo()
        song.attachments = store.canvasSlotAttachments(groupId: song.node!.groupId, slot: song.node!.slot)
        check(try song.attachments.count == 1 && Data(contentsOf: URL(fileURLWithPath: song.attachments[0].storagePath!)) == audio,
              "native cloud result redo restores exact audio bytes")

        let failure = try session("write-failure", provider: .elevenLabs, mode: .music), failureGate = NativeCloudGate()
        NativeCloudProtocol.install { failureGate.received($0) }
        let failedWrite = Task { try await failure.performCloud(key: "fixture-key", resume: false) }
        let failedRequest = await failureGate.next()
        let root = directory.appendingPathComponent("cloud-generation-runs")
        let dirs = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let record = failure.cloudRecovery!
        let lockedDirectory = dirs.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent(record.id.uuidString + ".json").path) }!
        heldLock = open(lockedDirectory.appendingPathComponent("record.lock").path, O_RDWR | O_CLOEXEC)
        guard heldLock >= 0, flock(heldLock, LOCK_EX | LOCK_NB) == 0 else { throw CanvasCloudError.remote }
        failedRequest.respond(audio, headers: ["Content-Type": "audio/mpeg", "song-id": "write-failure-song"])
        do { try await failedWrite.value; check(false, "locked result write explicitly fails") }
        catch { check(failure.hasCloudResult && failure.cloudRecovery?.task.id == "write-failure-song",
                      "failed durable audio save keeps observed ID and full result in memory") }
        _ = flock(heldLock, LOCK_UN); close(heldLock); heldLock = -1
        requestCount = 0; NativeCloudProtocol.install { requestCount += 1; $0.respond(Data(), status: 503) }
        try await failure.performRecoveredCloud(key: "")
        check(try failure.attachments.count == 1 && requestCount == 0 &&
              runs.cachedResult(failure.cloudRecovery!)?.data == audio, "audio save recovery retries persistence without regenerating")

        for kind in [CanvasNodeKind.threeD, .stage] {
            let retired = try session("retired-" + kind.rawValue, provider: .tripo, mode: .text3D, kind: kind)
            let before = retired.canvas.gatewayDocument(), cursor = retired.canvas.history.cursor
            requestCount = 0
            NativeCloudProtocol.install { requestCount += 1; $0.respond(Data(), status: 503) }
            do { try await retired.performCloud(key: "fixture-key", resume: false); check(false, "\(kind): generation rejects") }
            catch { check(requestCount == 0, "\(kind): generation rejects before HTTP") }
            do { try await retired.performRecoveredCloud(key: "fixture-key"); check(false, "\(kind): recovery rejects") }
            catch { check(requestCount == 0, "\(kind): recovery rejects before HTTP") }
            do { try await retired.ingest(URL(fileURLWithPath: "/nonexistent-retired.glb")); check(false, "\(kind): import rejects") }
            catch { check(true, "\(kind): import rejects before opening file") }
            var changed = retired.configuration; changed.resourceAttachmentID = "new-resource"
            check(!retired.save(changed, detail: "retired edit"), "\(kind): session edit rejected")
            retired.canvas.editTool(id: retired.nodeID, configuration: changed, detail: "retired direct edit")
            retired.generateLocalSpeech()
            retired.run { check(false, "\(kind): operation body must not run") }
            CanvasToolWindows.shared.open(node: retired.node!, canvas: retired.canvas, store: store, attachments: [])
            var after = retired.canvas.gatewayDocument()
            after.updatedAt = before.updatedAt
            check(after == before && retired.canvas.history.cursor == cursor && !retired.busy,
                  "\(kind): direct edits/open/generation preserve graph and history")
            check(try runs.latest(project: retired.project, node: retired.nodeID, createdAt: retired.createdAt) == nil,
                  "\(kind): no new durable generation receipt")
        }
        let disabledCloud = try session("retired-cloud-on-audio", provider: .worldLabs, mode: .world)
        requestCount = 0
        NativeCloudProtocol.install { requestCount += 1; $0.respond(Data(), status: 503) }
        do { try await disabledCloud.performCloud(key: "fixture-key", resume: false); check(false, "retired provider on audio rejects") }
        catch { check(requestCount == 0, "retired provider on audio rejects before HTTP") }
    } catch { check(false, "native cloud fixture: \(error.localizedDescription)") }
    return ["passed": checks.count, "checks": checks, "failures": failures, "providerRequests": 0,
            "foregroundRequired": false, "instrument": "actual CanvasToolSession + CanvasStore + SlotStoreObservable + AVFoundation",
            "fixtureAudioCodec": "local generated PCM WAV; no provider codec validation"]
}
#endif
