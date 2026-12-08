import Foundation
import ClipSlotsKit

private actor BAModelAdmissionProbe {
    var active = 0
    var peak = 0
    var drained = 0
    func began() { active += 1; peak = max(active, peak) }
    func finished() { active -= 1; drained += 1 }
}

private actor BAModelFixture {
    let videoID = "1800000000000000001"
    let imageID = "1800000000000000002"
    var calls: [GenerationCLIInvocation] = []
    var account = "original"
    var queries = 0
    var changeContract = false
    var rateLimited = false
    func switchAccount() { account = "other" }
    func changeSchema() { changeContract = true }
    func simulateRateLimit() { rateLimited = true }

    private var videoDocument: String {
        """
        # Fixture Video

        > model_id: `\(videoID)`

        ## Type: `x2v`

        ### Inputs

        | Name | internal_name | Type | Format | Required | Default | Description |
        | mm | content | array | custom | no | | Video references |

        ### Input Schema

        ```json
        {"type":"object","required":["prompt"],"additionalProperties":false,"properties":{"prompt":{"type":"string","minLength":\(changeContract ? 2 : 1)},"mm":{"type":"array"}}}
        ```

        ## Type: `flf`

        ### Inputs

        | Name | internal_name | Type | Format | Required | Default | Description |
        | first_prompt_pic | first_prompt_pic | string | | yes | | First frame |
        | last_prompt_pic | last_prompt_pic | string | | yes | | Last frame |

        ### Input Schema

        ```json
        {"type":"object","required":["first_prompt_pic","last_prompt_pic"],"additionalProperties":false,"properties":{"first_prompt_pic":{"type":"string"},"last_prompt_pic":{"type":"string"}}}
        ```
        """
    }

    private var imageDocument: String {
        """
        # Fixture Image

        > model_id: `\(imageID)`

        ## Media: `image`

        ### Inputs

        | Name | internal_name | Type | Format | Required | Default | Description |
        | img | image | array | image_upload | no | | References |

        ### Input Schema

        ```json
        {"type":"object","required":["prompt","size"],"additionalProperties":false,"properties":{"prompt":{"type":"string","minLength":1},"size":{"type":"string","default":"2k"},"min_ratio":{"type":"number","default":0.07},"max_ratio":{"type":"number","default":16},"img":{"type":"array","items":{"type":"string"}}}}
        ```
        """
    }

    func execute(_ call: GenerationCLIInvocation) throws -> ToolProcess.Output {
        calls.append(call)
        let a = call.arguments
        let value: JSONValue
        if a.starts(with: ["auth", "list"]) {
            value = ["platform": "ba", "credentials": [["id": .string(account), "active": true,
                "user": ["user_name": "Test account", "email": .string("\(account)@example.test")]]]]
        } else if a.starts(with: ["model", "list", "--video"]) {
            value = ["code": 0, "data": [
                ["model_id": .string(videoID), "types": ["x2v", "flf"],
                 "variants": [["type": "x2v", "name": "Video"], ["type": "flf", "name": "Video"]]],
                ["model_id": "seedance-2.5", "name": "Seedance 2.5", "modes": [["mode": "Free creation", "type": "x2v"]]]
            ]]
        } else if a.starts(with: ["model", "detail", imageID, "--image"]) {
            value = ["code": 0, "data": ["id": .string(imageID), "schema": ["inputs": [
                ["name": "size", "visible": true, "props": [
                    "area_enums": [["value": "1k"], ["value": "1.5k"], ["value": "2k"]],
                    "size_modes": ["area", "dimensions"], "min_dimension": 1024, "max_dimension": 2048]]
            ]]]]
        } else if a.starts(with: ["model", "skill"]) {
            let shows = a[2] == "show"
            let id = a[shows ? 3 : 2]
            let image = id == imageID
            var result: [String: JSONValue] = ["platform": "ba", "modelId": .string(id),
                "media": .string(image ? "image" : "video"), "path": .string("/official/\(id).md")]
            result[shows ? "markdown" : "saved"] = shows ? .string(image ? imageDocument : videoDocument) : true
            value = .object(result)
        } else if a.starts(with: ["resource", "upload", "--image"]) {
            value = ["store_ids": ["ba-video/fixture-one"],
                     "uris": ["uri://ba_resource?store_id=ba-video/fixture-one&resource_type=image"]]
        } else if a.starts(with: ["model", "run", imageID, "--image"]) && call.submitting {
            value = ["code": 0, "data": ["id": "model-task-1", "status": "queue"], "log_id": "fixture"]
        } else if a.starts(with: ["model", "task", "model-task-1"]) {
            queries += 1
            if rateLimited {
                value = ["code": 0, "log_id": "real-style-log",
                    "data": ["id": "model-task-1", "status": "failed", "fail_reason": "egress gateway rate limit exceeded. Please try again later."]]
            } else {
                switch queries {
                case 1: value = ["code": 0, "data": ["id": "model-task-1", "status": "queue"]]
                case 2: value = ["code": 0, "data": ["id": "model-task-1", "status": "running"]]
                default: value = ["images": ["https://example.test/image.png"]]
                }
            }
        } else if a.starts(with: ["canvas", "list"]) {
            value = ["code": 0, "data": ["total_count": 2, "rows": [
                ["canvas_id": "a", "name": "Cloud", "canvas_url": "https://byteartist.bytedance.net/canvas/AAA"],
                ["canvas_id": "b", "name": "Other", "canvas_url": "https://example.test/canvas/BBB"]
            ]]]
        } else {
            throw GenerationAdapterError.invalidInput("Unexpected CLI route: \(a.prefix(4))")
        }
        return .init(status: 0, stdout: try value.encodedText(), stderr: "")
    }
}

func runByteArtistModelTests(_ t: TestRunner) {
    let results: [(Bool, String)] = smokeAwait {
        var checks = [(Bool, String)]()
        func check(_ ok: Bool, _ name: String) { checks.append((ok, "BA-MODEL \(name)")) }
        let fixture = BAModelFixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ba-model-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let image = root.appendingPathComponent("input.png")
            try Data("fixture".utf8).write(to: image)
            let runtime = try ByteArtistRuntime(root: root, edition: .native, executor: { try await fixture.execute($0) })
            let flight = BAModelAdmissionProbe()
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        try await ByteArtistRuntime.modelQueue.withPermit {
                            await flight.began()
                            try await Task.sleep(for: .milliseconds(15))
                            await flight.finished()
                        }
                    }
                }
                try await group.waitForAll()
            }
            let peak = await flight.peak, drained = await flight.drained
            check(peak == 1 && drained == 4, "Four concurrent model runs drain through one in-flight slot")
            let models = try await runtime.adapter.models(kind: .video)
            check(models.count == 3 && models.contains { ByteArtistModelSelection(id: $0.id)?.unavailableReason != nil },
                  "Video catalog reads ordinary modes and marks the two-stage model")
            let cloud = try await runtime.adapter.cloudCanvases()
            check(cloud.total == 2 && cloud.rows.map(\.id) == ["a"], "Cloud handoff only accepts official canvas links")

            let id = "model:image:-:\(fixture.imageID)"
            let cap = try await runtime.adapter.refreshModel(id: id)
            check(try runtime.adapter.cachedModel(id: id) == cap, "Model contract reloads after opening a saved node")
            let params = ByteArtistQuickParameters(cap)
            check(params.areaSizes == ["1k", "1.5k", "2k"] && params.dimensions("2048x1152")?.width == 2048 &&
                  params.dimensions("4096x4096") == nil, "Official area choices and exact size limits survive cache reload")
            var configuration = ByteArtistCanvasConfiguration()
            configuration.select(cap)
            var draft = configuration.draft
            draft.fields["size"] = "1.5k"
            params.setImageRatio("16:9", fields: &draft.fields)
            configuration.draft = draft
            check(params.selectedImageRatio(draft.fields) == "16:9", "Ratio chip selection survives decimal ratio bounds")
            let preparation = try await runtime.prepare(configuration: configuration, capability: cap,
                prompt: "Draw a small paper cube", images: [image.path, image.path], firstFrame: nil, lastFrame: nil)
            check(preparation.inputFiles.count == 1 && preparation.input.values["img"]?.arrayValue?.count == 2,
                  "Canvas uses the official image array and records the local file once")
            let record = GenerationRequestRecord(preparation, resourceIDs: [image.path: "canvas-resource"])
            check(record.providerInputs?["img"] == ["canvas-resource", "canvas-resource"],
                  "Nested model inputs keep attachment identifiers in exported history")
            let result = try await runtime.adapter.submit(preparation)
            let stored = try JSONDecoder().decode(GenerationTaskHandle.self, from: JSONEncoder().encode(result.task))
            check(stored.capabilityID == id && stored.taskID == "model-task-1" && stored.byteArtistEdition == .native,
                  "Stored task preserves the model route across reloads")
            var sourceNode = CanvasNode(pageId: "fixture", groupId: "__unfiled__", slot: 2, kind: .image, x: 0, y: 0)
            sourceNode.taskId = stored.taskID
            sourceNode.generationTask = stored
            sourceNode.selectGenerationSource(.baModel)
            check(sourceNode.generationSourceLane == .baModel && sourceNode.byteArtist.workflowID.isEmpty &&
                  sourceNode.generationTask == stored, "BA switches from Crate even before choosing a model")
            sourceNode = try JSONDecoder().decode(CanvasNode.self, from: JSONEncoder().encode(sourceNode))
            check(sourceNode.generationSourceLane == .baModel && sourceNode.byteArtist.workflowID.isEmpty,
                  "An empty BA model lane persists across reopening")
            sourceNode.byteArtist = configuration
            let legacyWorkflow = GenerationCapability(context: .byteartist, id: "18000001010101010",
                title: "Old workflow", revision: "1", kind: .image, inputSchema: ["type": "object"])
            sourceNode.selectGenerationSource(.baWorkflow)
            sourceNode.byteArtist.select(legacyWorkflow)
            sourceNode.selectGenerationSource(.baModel)
            check(sourceNode.byteArtist.workflowID == id && sourceNode.byteArtist.edition == .native &&
                  sourceNode.byteArtist.draft.fields["size"] == "1.5k", "BA modes restore their own draft rather than the previous lane")
            sourceNode.selectGenerationSource(.customAPI)
            sourceNode.modelProfileID = "fixture-api"
            sourceNode.selectGenerationSource(.crate)
            sourceNode.selectGenerationSource(.customAPI)
            check(sourceNode.modelProfileID == "fixture-api", "Custom API restores its own profile after switching to Crate")
            sourceNode.selectGenerationSource(.baWorkflow)
            check(sourceNode.byteArtist.workflowID == legacyWorkflow.id && sourceNode.byteArtist.edition == .legacy &&
                  sourceNode.generationTask == stored, "Workflow switching preserves selected edition and immutable task route")
            let completed = try await runtime.wait(stored, timeout: 2, interval: 0.01, progress: { _ in })
            check(completed.status == .succeeded && completed.artifacts.map(\.kind) == [.image],
                  "Queue, running, and model image completion use the same task")
            let calls = await fixture.calls
            let runs = calls.filter(\.submitting)
            let args = runs.first?.arguments ?? []
            let json = args.firstIndex(of: "--inputs").flatMap { args.dropFirst($0 + 1).first }
                .flatMap { try? JSONValue.decode(jsonText: $0) }
            check(runs.count == 1 && args.contains("--no-wait") &&
                  calls.filter { $0.arguments.first == "resource" }.count == 1 &&
                  json?["img"] == ["ba-video/fixture-one", "ba-video/fixture-one"] &&
                  json?["size"] == "1.5k" && json?["min_ratio"] == .number(1.77) && json?["max_ratio"] == .number(1.78),
                  "One confirmed submit uses Store IDs and exact quick parameter values")
            check(calls.filter { $0.arguments.starts(with: ["model", "task", stored.taskID]) }.count == 3 &&
                  !calls.contains { $0.arguments.starts(with: ["app", "task"]) }, "Model recovery never queries the app task route")
            await fixture.simulateRateLimit()
            let limited = try await runtime.adapter.query(stored)
            check(limited.status == .failed && limited.detail?.contains("BA 服务限流") == true &&
                  limited.diagnostic?.logID == "real-style-log",
                  "Remote gateway rate limit becomes a terminal error with its diagnostic ID")
            var failedNode = CanvasNode(pageId: "fixture", groupId: "__unfiled__", slot: 1, kind: .image, x: 0, y: 0)
            failedNode.taskId = stored.taskID
            failedNode.generationTask = stored
            failedNode.generationDiagnostic = .init(stage: "query-paused", rawStatus: "running")
            check(failedNode.needsGenerationRecovery, "Query pause keeps original task recovery available")
            failedNode.generationDiagnostic = limited.diagnostic
            failedNode.state = .failed(reason: limited.detail ?? "")
            check(!failedNode.needsGenerationRecovery, "Terminal BA failure does not look like a recoverable query pause")
            await fixture.switchAccount()
            do {
                _ = try await runtime.adapter.query(stored)
                check(false, "Another credential cannot recover the task")
            } catch { check(true, "Another credential cannot recover the task") }

            let flf = try await runtime.adapter.refreshModel(id: "model:video:flf:\(fixture.videoID)")
            configuration.select(flf)
            let frames = try configuration.input(capability: flf, prompt: "", images: [image.path],
                firstFrame: image.path, lastFrame: "ba/fixture-two")
            check(frames.values["first_prompt_pic"] == .string(image.path) &&
                  frames.values["last_prompt_pic"] == "ba/fixture-two" && frames.values["mm"] == nil,
                  "First and last frame use separate inputs without leaking multimodal fields")
            let free = try await runtime.adapter.refreshModel(id: "model:video:x2v:\(fixture.videoID)")
            configuration.select(free)
            let mixed = try configuration.input(capability: free, prompt: "Describe a shot", images: [image.path],
                firstFrame: "ba/fixture-two", lastFrame: nil)
            check(mixed.values["mm"]?.arrayValue?.map { $0["type"] } == ["img", "img"],
                  "Free creation preserves ordered image references as Store ID objects")
            await fixture.changeSchema()
            do {
                _ = try await runtime.adapter.prepare(mixed, capability: free)
                check(false, "Remote contract changes force an explicit refresh")
            } catch let error as GenerationAdapterError {
                check(error == .capabilityChanged, "Remote contract changes force an explicit refresh")
            }
        } catch { check(false, error.localizedDescription) }
        return checks
    }
    results.forEach { t.check($0.0, $0.1) }
}
