import Foundation
import ClipSlotsKit

private actor BAStandaloneFixture {
    let id = "123456789012345678"
    let uri = "uri://ba_resource?store_id=ba-video/ref&resource_type=image"
    let reference = """
    # Product video

    ## Overview

    - Name: `Product video`
    - Workflow ID: `123456789012345678`
    - Description: Video from a reference image.

    ## Inputs

    | Name | internal_name | format | Description | Default | Limits | Node |
    | --- | --- | --- | --- | --- | --- | --- |
    | prompt | p | input | A pipe \\| inside the help | | | Input:prompt |
    | Reference | still | image_upload | Main image | | | Input:frame |
    | media | more | multi_upload | Additional references | | | Input:refs |
    | Resolution | resolution | select | Default output size | 4096 | | Resize:resolution |

    ## Outputs

    | Name | internal_name | format | Node |
    | --- | --- | --- | --- |
    | Render | result | video | Save:output |

    ## Input Schema

    ```json
    {"type":"object","required":["prompt","Reference"],"additionalProperties":false,"properties":{"prompt":{"type":"string","minLength":1},"Reference":{"type":"string"},"media":{"type":"array"},"optional":{"type":"string"},"Resolution":{"type":"number","default":4096,"enum":[]}}}
    ```

    ## Output Schema

    ```json
    {"type":"object","properties":{"Render":{"type":"string"}}}
    ```
    """
    var calls: [GenerationCLIInvocation] = []
    var user = "owner@example.test"
    var remoteEmail: String?
    var output: JSONValue = ["Render": ["https://example.test/first.mp4", "https://example.test/second.mp4"],
                             "diagnostic": "https://example.test/ignore.mp4", "log_id": "result-log"]
    var badUpload = false
    var ambiguous = false
    var interrupted = false
    var haltedAfterUpload = false
    var lastUploadContents: Data?
    func setUser(_ value: String) { user = value }
    func setRemoteEmail(_ value: String?) { remoteEmail = value }
    func setOutput(_ value: JSONValue) { output = value }
    func setBadUpload(_ value: Bool) { badUpload = value }
    func setAmbiguous(_ value: Bool) { ambiguous = value }
    func setInterrupted(_ value: Bool) { interrupted = value }
    func allowLaunch() -> Bool { !haltedAfterUpload }

    func execute(_ call: GenerationCLIInvocation) throws -> ToolProcess.Output {
        calls.append(call)
        let json: JSONValue
        let argv = call.arguments
        if argv.first == "version" { json = ["cliVersion": "1.0.0", "managed": false] }
        else if argv.starts(with: ["auth", "list"]) {
            json = ["platform": "ba", "credentials": [["id": "account-preview", "active": true,
                "user": ["user_name": "Test account", "email": .string(user)]]]]
        } else if argv.starts(with: ["user", "current"]) {
            json = ["code": 0, "data": ["user_name": "Test account", "email": .string(remoteEmail ?? user)]]
        } else if argv.starts(with: ["app", "skill", "show", id]) {
            json = ["platform": "ba", "workflowId": .string(id), "path": "/official/skill.md", "markdown": .string(reference)]
        } else if argv.starts(with: ["app", "skill", id]) {
            json = ["saved": true, "platform": "ba", "workflowId": .string(id), "path": "/official/skill.md"]
        } else if argv.starts(with: ["app", "skill", "list"]) {
            json = [["platform": "ba", "workflowId": .string(id), "path": "/official/skill.md"]]
        } else if argv.starts(with: ["--output", "json", "app", "list"]) {
            json = ["code": 0, "data": ["total": 1, "workflows": [["id": .string(id), "name": "Product video"]]]]
        } else if argv.starts(with: ["resource", "upload"]) {
            haltedAfterUpload = true
            lastUploadContents = argv.last.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
            json = ["store_ids": ["ba-video/ref"], "uris": [.string(badUpload ? "https://example.test/not-uri" : uri)]]
        } else if argv.starts(with: ["app", "run", id]), call.submitting {
            if ambiguous { return .init(status: 1, stdout: "", stderr: #"{"code":"CLI_API_NETWORK_ERROR"}"#) }
            json = ["code": 0, "data": ["task_id": "native-task"], "log_id": "create-log"]
            if interrupted { return .init(status: 1, stdout: try json.encodedText(), stderr: "", stopped: true) }
        } else if argv.starts(with: ["app", "task", "native-task"]) {
            json = output
        } else {
            throw GenerationAdapterError.invalidInput("unexpected native invocation: \(argv.prefix(4))")
        }
        return .init(status: 0, stdout: try json.encodedText(), stderr: "separate progress")
    }
}

func runByteArtistNativeTests(_ t: TestRunner) {
    let results: [(Bool, String)] = smokeAwait {
        var assertions: [(Bool, String)] = []
        func check(_ condition: Bool, _ name: String) { assertions.append((condition, "BA-NATIVE \(name)")) }
        let fixture = BAStandaloneFixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ba-native-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let source = root.appendingPathComponent("reference still.png")
            try Data("file-version-1".utf8).write(to: source)
            let runtime = try ByteArtistRuntime(root: root, edition: .native, executor: { try await fixture.execute($0) })
            try await runtime.adapter.preflight()
            check(true, "native preflight accepts matching real-style account summaries without a user ID")
            await fixture.setRemoteEmail("wrong-account@example.test")
            do {
                try await runtime.adapter.preflight()
                check(false, "native preflight rejects a mismatched remote account")
            } catch let error as GenerationAdapterError {
                check(error == .authenticationRequired, "native preflight rejects a mismatched remote account")
            }
            await fixture.setRemoteEmail(nil)
            let page = try await runtime.adapter.workflows()
            let local = try await runtime.adapter.localReferences()
            let id = fixture.id
            check(page.workflows.map(\.id) == [id] && local.map(\.id) == [id],
                  "native account listing accepts its own JSON contracts")
            try await runtime.adapter.refreshReference(id: id)
            let caps = try await runtime.adapter.discover()
            guard let capability = caps.first else { throw GenerationAdapterError.invalidResponse }
            check(capability.kind == .video && capability.outputBindings.first?.path == [.key("Render")],
                  "documented video selected by the native output name")
            check(capability.inputSchema["properties"]?["Resolution"]?["enum"] == .array([4096]),
                  "native Select with no advertised choices only exposes the service default")
            check(ByteArtistContract.slots(fixture.reference).first?.description == "A pipe | inside the help",
                  "escaped markdown slot help preserves column structure")
            check(ByteArtistGenerationAdapter.uploadKeys(fixture.reference, keys: ["Reference"]) == ["Reference"],
                  "Canvas binding resolves the public field instead of an absent internal name")
            var emptyDraft = ByteArtistCanvasConfiguration()
            emptyDraft.select(capability)
            emptyDraft.draft.fields["Reference"] = ""
            emptyDraft = try JSONDecoder().decode(ByteArtistCanvasConfiguration.self, from: JSONEncoder().encode(emptyDraft))
            let implicit = try await runtime.prepare(configuration: emptyDraft, capability: capability,
                prompt: "reference", images: [source.path], firstFrame: nil, lastFrame: nil)
            check(implicit.input.values["Reference"] == .string(source.path) && implicit.inputFiles.count == 1
                  && emptyDraft.draft.sources["Reference"] == nil,
                  "saved blank draft prepares the sole canvas reference without changing the draft")
            let other = root.appendingPathComponent("other.png").path
            for (images, expected) in [([String](), "添加参考图"), ([source.path, other], "选择参考图")] {
                do {
                    _ = try emptyDraft.input(capability: capability, prompt: "reference", images: images,
                                             firstFrame: nil, lastFrame: nil)
                    check(false, "unbound image with \(images.count) references needs user input")
                } catch let error as GenerationAdapterError {
                    check(error.localizedDescription.contains("Reference") && error.localizedDescription.contains(expected),
                          "unbound image with \(images.count) references needs user input")
                }
            }
            var explicitDraft = emptyDraft
            explicitDraft.draft.fields["Reference"] = other
            let manualInput = try explicitDraft.input(capability: capability, prompt: "reference",
                images: [source.path], firstFrame: nil, lastFrame: nil)
            explicitDraft.draft.sources["Reference"] = "image:1"
            let selectedInput = try explicitDraft.input(capability: capability, prompt: "reference",
                images: [other, source.path], firstFrame: nil, lastFrame: nil)
            check(manualInput.values["Reference"] == .string(other) && selectedInput.values["Reference"] == .string(source.path),
                  "explicit manual file and explicitly selected image override automatic input")
            var schema = capability.inputSchema.objectValue ?? [:]
            var fields = schema["properties"]?.objectValue ?? [:]
            fields["Mask"] = ["type": "string", "default": ""]
            schema["properties"] = .object(fields)
            var metadata = capability.metadata.objectValue ?? [:]
            metadata["reference"] = .string(fixture.reference.replacingOccurrences(of: "\n## Outputs",
                with: "| Mask | mask | image_upload | Mask | | | Input:mask |\n\n## Outputs"))
            let twoImages = GenerationCapability(context: .byteartist, id: id, title: capability.title,
                revision: capability.revision, kind: capability.kind, inputSchema: .object(schema), metadata: .object(metadata))
            check(emptyDraft.unboundImageInput(for: "Reference", capability: twoImages, images: [source.path]) == .selectReference
                  && emptyDraft.unboundImageInput(for: "Mask", capability: twoImages, images: [source.path]) == .selectReference,
                  "one canvas reference is not reused across multiple image inputs")
            let textOnly = GenerationCapability(context: .byteartist, id: id, title: "Text-to-image",
                revision: "text-only", kind: .image,
                inputSchema: ["properties": ["prompt": ["type": "string"]]],
                metadata: ["cliEdition": "native", "mediaFields": .array([])])
            var textDraft = ByteArtistCanvasConfiguration()
            textDraft.select(textOnly)
            let textInput = try textDraft.input(capability: textOnly, prompt: "prompt", images: [],
                firstFrame: nil, lastFrame: nil)
            check(textInput.values == ["prompt": "prompt"], "text-only workflow still works without reference images")
            do {
                _ = try textDraft.input(capability: textOnly, prompt: "拆分这张图片", images: [source.path],
                    firstFrame: nil, lastFrame: nil)
                check(false, "text-only workflow cannot silently drop a canvas reference")
            } catch let error as GenerationAdapterError {
                check(error.localizedDescription.contains("不接收参考图"),
                      "text-only workflow cannot silently drop a canvas reference")
            }
            let legacy = GenerationCapability(context: .byteartist, id: id, title: "Legacy", revision: "old",
                kind: .video, inputSchema: capability.inputSchema)
            var config = ByteArtistCanvasConfiguration()
            config.select(legacy)
            config.draft.fields["Reference"] = source.path
            config.draft.outputBindings = [.init(name: "old", kind: .video, path: [.index(0)])]
            config.select(capability)
            check(config.draft.fields["Reference"] == source.path && config.draft.outputBindings.isEmpty,
                  "explicit migration imports compatible inputs and drops old result paths")
            config.draft.sources["Reference"] = "firstFrame"
            config.draft.fields["media"] = try JSONValue.array([["type": "image", "value": .string(source.path)]]).encodedText()
            var wrongResolution = config
            wrongResolution.draft.fields["Resolution"] = "2048"
            do {
                _ = try wrongResolution.input(capability: capability, prompt: "中文提示词", images: [],
                                              firstFrame: source.path, lastFrame: nil)
                check(false, "native Select rejects an option the service did not advertise")
            } catch { check(true, "native Select rejects an option the service did not advertise") }
            let prepared = try await runtime.prepare(configuration: config, capability: capability, prompt: "中文提示词",
                images: [], firstFrame: source.path, lastFrame: nil)
            let preparationCalls = await fixture.calls
            check(prepared.input.values["optional"] == nil && prepared.inputFiles.count == 1
                  && !preparationCalls.contains(where: { $0.submitting || $0.arguments.contains("upload") }),
                  "prepare checks schema and file twice only at boundaries, without remote writes")
            let node = CanvasNode(pageId: "p", groupId: "g", slot: 1, kind: .video, x: 0, y: 0)
            let facts = CanvasWorkflowFacts(node: node, title: "", body: "", bodyRevision: "", bodyAvailable: true)
            let snapshot = CanvasWorkflowSnapshot(projectID: "ba-native-tests", facts: [facts], edges: [], selectionIDs: [])
            let context = GenerationRunContext(snapshot: snapshot, node: node, resourceIDs: [:])
            do {
                _ = try await runtime.submit(prepared, recording: context, history: GenerationRunStore(root: root)) {
                    await fixture.allowLaunch()
                }
                check(false, "stopping during material staging prevents remote generation")
            } catch is CancellationError {
                check(!(await fixture.calls).contains(where: \.submitting),
                      "stopping during material staging prevents remote generation")
            }

            await fixture.setBadUpload(true)
            do { _ = try await runtime.adapter.submit(prepared); check(false, "invalid upload response blocks run") }
            catch { check(!(await fixture.calls).contains(where: \.submitting), "invalid upload response blocks run") }
            await fixture.setBadUpload(false)
            let storedImage = root.appendingPathComponent("opaque-attachment.bin")
            guard let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/a9sAAAAASUVORK5CYII=") else {
                throw GenerationAdapterError.invalidResponse
            }
            try png.write(to: storedImage)
            var opaque = config
            opaque.draft.fields["media"] = try JSONValue.array([["type": "image", "value": .string(storedImage.path)]]).encodedText()
            let opaquePrepared = try await runtime.prepare(configuration: opaque, capability: capability,
                prompt: "中文提示词", images: [], firstFrame: storedImage.path, lastFrame: nil)
            let old = await fixture.calls.count
            await fixture.setInterrupted(true)
            let submitted = try await runtime.adapter.submit(opaquePrepared)
            let commands = Array((await fixture.calls).dropFirst(old))
            let uploads = commands.filter { $0.arguments.starts(with: ["resource", "upload"]) }
            let uploadedPath = uploads.first?.arguments.last ?? ""
            let uploadedBytes = await fixture.lastUploadContents
            let original = try Data(contentsOf: storedImage)
            check(opaquePrepared.inputFiles.map(\.path) == [storedImage.path]
                  && URL(fileURLWithPath: uploadedPath).pathExtension == "png"
                  && uploadedBytes == png && original == png
                  && !FileManager.default.fileExists(atPath: uploadedPath),
                  "Canvas BIN is staged as byte-identical PNG and temporary copy is released")
            let run = commands.filter(\.submitting)
            if let command = run.first, let index = command.arguments.firstIndex(of: "--inputs") {
                let input = try JSONValue.decode(jsonText: command.arguments[index + 1])
                check(uploads.count == 1 && run.count == 1 && input["Reference"] == .string(fixture.uri)
                      && input["media"]?.arrayValue?.first?["value"] == .string(fixture.uri)
                      && !command.arguments.contains("--use-limit"),
                      "native run is submitted once with reused URIs and no legacy flags")
            } else { check(false, "native run command includes well-formed inputs") }
            check(submitted.needsQuery && submitted.task.byteArtistEdition == .native
                  && submitted.task.byteArtistCredential?.contains("@") == false,
                  "accepted ID survives interruption and stores no account PII")
            let persisted = try JSONDecoder().decode(GenerationTaskHandle.self, from: JSONEncoder().encode(submitted.task))
            let restarted = try ByteArtistRuntime(root: root, edition: .native, executor: { try await fixture.execute($0) })
            await fixture.setOutput(["code": 0, "data": ["id": "native-task", "status": "running"]])
            let running = try await restarted.adapter.query(persisted)
            let submitsBeforeRead = await fixture.calls.filter(\.submitting).count
            await fixture.setOutput(["Render": ["https://example.test/first.mp4", "https://example.test/second.mp4"],
                "other": "https://example.test/do-not-import.mp4", "log_id": "result-log"])
            let done = try await restarted.adapter.query(persisted)
            check(running.status == .running && done.status == .succeeded && done.artifacts.count == 2
                  && done.diagnostic?.logID == "result-log" && done.rawOutput?["log_id"] == nil,
                  "restart queries the same ID and imports only declared video outputs")
            check(await fixture.calls.filter(\.submitting).count == submitsBeforeRead,
                  "successful recovery never runs another generation")
            func imageHandle(name: String) throws -> GenerationTaskHandle {
                try .init(context: persisted.context, taskID: persisted.taskID, capabilityID: persisted.capabilityID,
                          capabilityRevision: persisted.capabilityRevision, kind: .image,
                          outputBindings: [.init(name: name, kind: .image, path: [.key("images")])],
                          cliVersion: persisted.cliVersion, byteArtistEdition: persisted.byteArtistEdition,
                          byteArtistCredential: persisted.byteArtistCredential)
            }
            let defaultImage = try imageHandle(name: "images")
            let manualImage = try imageHandle(name: "/images")
            await fixture.setOutput(["image": "https://example.test/actual.png", "log_id": "aliased-result"])
            let aliased = try await restarted.adapter.query(defaultImage)
            check(aliased.status == .succeeded && aliased.artifacts.map(\.value) == ["https://example.test/actual.png"]
                  && aliased.diagnostic?.logID == "aliased-result", "documented images binding accepts the actual image field")
            let manual = try await restarted.adapter.query(manualImage)
            check(manual.status == .outputMismatch, "image alias does not override a manually selected field")
            await fixture.setOutput(["image": "https://example.test/alias.png", "images": ["https://example.test/exact.png"]])
            let exact = try await restarted.adapter.query(defaultImage)
            check(exact.artifacts.map(\.value) == ["https://example.test/exact.png"], "exact matches take priority over aliases")
            await fixture.setOutput(["image": "https://example.test/alias.png", "thumbnail": "https://example.test/preview.png"])
            let ambiguousImage = try await restarted.adapter.query(defaultImage)
            check(ambiguousImage.status == .outputMismatch, "image alias does not import an ambiguous output")
            await fixture.setOutput([:])
            let empty = try await restarted.adapter.query(persisted)
            check(empty.status == .outputMismatch && empty.diagnostic?.stage == "empty-output",
                  "empty output is complete and recoverable")
            await fixture.setUser("different@example.test")
            let queryCount = await fixture.calls.filter { $0.arguments.starts(with: ["app", "task"]) }.count
            do { _ = try await restarted.adapter.query(persisted); check(false, "changed account cannot query") }
            catch { check(await fixture.calls.filter { $0.arguments.starts(with: ["app", "task"]) }.count == queryCount,
                          "changed account cannot query") }
            await fixture.setUser("owner@example.test")
            await fixture.setAmbiguous(true)
            do { _ = try await restarted.adapter.submit(prepared); check(false, "network error has unknown submission") }
            catch let error as GenerationAdapterError {
                check(error == .submissionUnknown(.byteartist), "network error has unknown submission")
            }
            try Data("version-2 changed".utf8).write(to: source)
            let beforeStale = await fixture.calls.count
            do { _ = try await restarted.adapter.submit(prepared); check(false, "stale material blocked") }
            catch { check(await fixture.calls.count == beforeStale, "stale material blocked before upload") }
            config.select(legacy)
            check(config.draft.outputBindings.first?.name == "old" && config.draft.sources["Reference"] == nil,
                  "switching back restores the original legacy draft")
            let legacyHandle = try JSONDecoder().decode(GenerationTaskHandle.self, from: Data(#"{"context":{"provider":"byteartist","endpoint":"https://byteartist-api.bytedance.net","controlPlane":"cn","accountAlias":"default"},"taskID":"old"}"#.utf8))
            do { _ = try await restarted.adapter.query(legacyHandle); check(false, "legacy task cannot use native CLI") }
            catch { check(legacyHandle.byteArtistEdition == nil, "legacy task cannot use native CLI") }
        } catch { check(false, "unexpected error: \(error)") }
        return assertions
    }
    for (status, assertion) in results { t.check(status, assertion) }
}

func runByteArtistNativeInstallTest(_ t: TestRunner) {
    let problem: String? = smokeAwait {
        guard let path = ProcessInfo.processInfo.environment["CLIPSLOTS_BA_INSTALL_TEST_DIR"] else {
            return "CLIPSLOTS_BA_INSTALL_TEST_DIR is required"
        }
        do {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            let chain = LocalToolchain(root: root, useSystemTools: false)
            let installer = LocalToolchainInstaller(toolchain: chain)
            try await installer.installNativeByteArtist()
            let first = await chain.detectNativeByteArtist()
            guard first.ready, first.version == "1.0.0", chain.resolve(.ba) == nil,
                  first.path?.hasPrefix(root.path + "/") == true else {
                return "isolated native install did not activate independently"
            }
            try await installer.installNativeByteArtist()
            guard chain.resolveNativeByteArtist() == first.path else { return "repeat install changed the activation" }
            return nil
        } catch { return error.localizedDescription }
    }
    t.check(problem == nil, "BA-NATIVE official macOS package, isolated installation, and stable activation: \(problem ?? "OK")")
}
