import Foundation
import ClipSlotsKit

func runFourNodeContractTests(_ t: TestRunner) {
    func node(_ kind: CanvasNodeKind, _ slot: Int) -> CanvasNode {
        CanvasNode(pageId: "four", groupId: "fixture", slot: slot, kind: kind, x: 0, y: 0)
    }
    let text = node(.text, 1), image = node(.image, 2)
    var audio = node(.audio, 3)
    let timeline = node(.timeline, 5)
    for kind in [CanvasNodeKind.text, .image, .video, .slot, .batchTemplate, .audio, .timeline] {
        t.check(kind.isAvailableForCreation && !kind.isRetired, "Canvas availability: \(kind) remains creatable")
    }
    t.check(audio.kind.isEditableTool && timeline.kind.isEditableTool, "Canvas availability: audio/timeline editors remain active")
    t.check(CanvasEdgeGraph.canConnect(from: text.id, to: audio.id, nodes: [text, audio], edges: []) == nil,
        "Canvas audio: ordered text remains a generation input")
    t.check(!timeline.hasCanvasInputPort && !timeline.hasCanvasOutputPort && !timeline.hasToolComposer,
        "Canvas timeline: no generic port/composer")
    for kind in [CanvasNodeKind.threeD, .stage] {
        let retired = node(kind, 4)
        t.check(kind.isRetired && !kind.isAvailableForCreation && !kind.isEditableTool && !kind.producesAsset,
            "Canvas retired: \(kind) is persistence-only")
        t.check(!retired.canGenerate && !retired.hasToolComposer && !retired.hasCanvasInputPort && !retired.hasCanvasOutputPort,
            "Canvas retired: \(kind) has no runtime entry points")
        t.check(CanvasEdgeGraph.canConnect(from: text.id, to: retired.id, nodes: [text, retired], edges: []) != nil,
            "Canvas retired: new input wiring rejected for \(kind)")
        t.check(CanvasEdgeGraph.canConnect(from: retired.id, to: audio.id, nodes: [audio, retired], edges: [], role: .prompt) != nil,
            "Canvas retired: prompt role cannot bypass closed output for \(kind)")
    }
    audio.tools?.audioSource = true
    t.check(audio.hasCanvasOutputPort && !audio.hasCanvasInputPort && !audio.hasToolComposer,
        "Canvas audio: uploaded source differs from generated audio")
    audio.tools?.audioSource = false
    t.check(audio.hasCanvasInputPort && audio.hasToolComposer, "Canvas audio: generated audio retains composer")
    t.equal(CanvasCloudConfiguration.Provider.available, [.elevenLabs, .miniMax], "Canvas cloud: only audio providers available")
    for scope in [ModelCredentialScope.canvas3D, .canvasWorld] {
        t.check(!scope.isAvailable && !ModelCredentialScope.available.contains(scope),
            "Canvas model scopes: \(scope) cannot be newly configured")
        do {
            let encoded = try JSONEncoder().encode(scope)
            t.equal(try JSONDecoder().decode(ModelCredentialScope.self, from: encoded), scope,
                "Canvas model scopes: retired identity roundtrips")
            var profile = ModelProfile(); profile.endpoint = "https://fixture.example/v1/chat/completions"
            _ = try ModelManagedResolver.resolve(profile, document: .init(), scope: scope)
            t.check(false, "Canvas model scopes: retired resolver rejects")
        } catch { t.check(true, "Canvas model scopes: retired resolver rejects") }
    }
    do {
        var clip = CanvasTimelineClip(attachmentID: "a", name: "fixture.mp4", duration: 8)
        clip.sourceStart = 1; clip.sourceFrameRate = 24
        var config = CanvasTimelineConfiguration(); config.clips = [clip]
        t.check(!config.splitAtFrame(id: clip.id, at: 0.99), "Canvas timeline: cut near trim edge rejected")
        t.check(config.splitAtFrame(id: clip.id, at: 2.021), "Canvas timeline: interior cut allowed")
        t.check(abs(config.clips[0].sourceEnd * 24 - (config.clips[0].sourceEnd * 24).rounded()) < 0.000001,
            "Canvas timeline: cut lands on source frame")
        t.equal(config.clips[0].sourceEnd, config.clips[1].sourceStart, "Canvas timeline: no source gap")
        t.equal(config.clips[0].end, config.clips[1].timelineStart, "Canvas timeline: no timeline gap")
        var legacy = config; legacy.clips[0].sourceFrameRate = nil
        t.check(!legacy.splitAtFrame(id: legacy.clips[0].id, at: 1), "Canvas timeline: unknown FPS cannot claim frame accuracy")

        let attachmentID = UUID().uuidString, environmentID = UUID().uuidString
        var model = node(.threeD, 4), stage = node(.stage, 6)
        var cloud = CanvasCloudConfiguration()
        cloud.provider = .tripo; cloud.mode = .rig; cloud.prompt = "legacy draft"; cloud.sourceTaskID = "source-task"
        var task = CanvasCloudTask(configuration: cloud, receiptID: UUID(), id: "legacy-task", state: .pending)
        var rig = CanvasCloudRigCheck(sourceTaskID: "source-task", service: cloud.serviceIdentity)
        rig.id = "legacy-check"; rig.state = .complete; rig.riggable = true; rig.rigType = "biped"
        task.rigCheck = rig; task.submissionStarted = true; cloud.task = task
        var tools = CanvasToolConfiguration()
        tools.resourceAttachmentID = attachmentID; tools.cloudGeneration = cloud
        var metadata = CanvasCloudResourceMetadata(provider: .worldLabs, taskID: "legacy-world")
        metadata.receiptID = UUID(); metadata.metricScale = 2; metadata.groundOffset = 0.5; metadata.marbleCoordinates = true
        tools.cloudResources = [attachmentID: metadata]
        let entity = CanvasStageEntity(name: "legacy actor", shape: .resource, attachmentID: attachmentID)
        tools.stage.entities = [entity]
        tools.stage.shots[0].depthOfFieldEnabled = true
        tools.stage.shots[0].apertureFNumber = 2; tools.stage.shots[0].focusDistance = 9
        var advanced = CanvasStageAdvancedConfiguration()
        advanced.environment.attachmentID = environmentID; advanced.revision = 7; advanced.cutShots = true
        var track = CanvasStageTrack(ownerID: entity.id, property: .position)
        var keyframe = CanvasStageKeyframe(time: 1, value: .init(1, 2, 3))
        keyframe.interpolation = .bezier; keyframe.incoming = .init(0.1, 0, 0); keyframe.outgoing = .init(0.2, 0, 0)
        track.frames = [keyframe]; advanced.tracks = [track]
        advanced.roles = [.init(name: "actor", entityID: entity.id)]
        tools.stage.advanced = advanced
        let setup = CanvasStageSnapshot(name: "legacy setup", config: tools.stage)
        tools.stage.advanced?.setups = [setup]
        model.tools = tools; stage.tools = tools
        stage.tools?.cloudGeneration?.provider = .worldLabs; stage.tools?.cloudGeneration?.mode = .world
        model.outputAttachmentIds = [attachmentID]; stage.inputAttachmentIds = [attachmentID, environmentID]
        let edges = [
            CanvasEdge(id: "legacy-input", fromNodeId: text.id, toNodeId: model.id, role: .prompt, animated: true),
            CanvasEdge(id: "legacy-stage", fromNodeId: model.id, toNodeId: stage.id, role: .reference),
            CanvasEdge(id: "legacy-output", fromNodeId: stage.id, toNodeId: image.id)
        ]
        let group = CanvasNodeGroup(id: "legacy-group", name: "Legacy tools", nodeIDs: [model.id, stage.id])
        let document = CanvasDocument(nodes: [text, image, model, stage], edges: edges, groups: [group],
            appliedAgentMutationIDs: ["legacy-mutation"], panX: 17, panY: -23, zoom: 0.75)
        let encoded = try JSONEncoder().encode(document)
        let decoded = try JSONDecoder().decode(CanvasDocument.self, from: encoded)
        t.equal(decoded.nodes, document.nodes, "Canvas legacy: kind, slot identity, tools, task, resource IDs roundtrip")
        t.equal(decoded.edges, edges, "Canvas legacy: retired port availability never prunes persisted edges")
        t.equal(decoded.groups, document.groups, "Canvas legacy: retired group membership retained")
        t.equal(decoded, try JSONDecoder().decode(CanvasDocument.self, from: JSONEncoder().encode(decoded)),
            "Canvas legacy: second roundtrip is stable")
        t.check(!String(decoding: encoded, as: UTF8.self).contains("fixture-key"), "Canvas legacy: no credential bytes in graph")
        var old = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        old["schemaVersion"] = 1
        var oldNodes = old["nodes"] as! [[String: Any]]
        oldNodes[2].removeValue(forKey: "tools"); oldNodes[3].removeValue(forKey: "tools")
        old["nodes"] = oldNodes
        let migrated = try JSONDecoder().decode(CanvasDocument.self, from: JSONSerialization.data(withJSONObject: old))
        t.check(migrated.nodes.count == 4 && migrated.nodes[1].kind == .slot
            && migrated.nodes[2].kind == .threeD && migrated.nodes[3].kind == .stage,
            "Canvas legacy: schema-1 migration keeps retired nodes alongside image migration")
        t.check(migrated.nodes[2].tools != nil && migrated.nodes[3].tools != nil && migrated.edges == edges
            && migrated.groups == document.groups, "Canvas legacy: missing optional tools defaults without graph loss")
        let legacyTool = try JSONEncoder().encode(CanvasToolConfiguration())
        t.check(try JSONDecoder().decode(CanvasToolConfiguration.self, from: legacyTool).audioSource == nil,
            "Canvas legacy: optional audio origin remains nil")
    } catch { t.check(false, "Canvas legacy compatibility contract: \(error)") }
}
