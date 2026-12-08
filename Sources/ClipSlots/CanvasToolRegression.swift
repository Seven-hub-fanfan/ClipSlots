#if DEBUG
import SwiftUI
import AVFoundation
import ClipSlotsKit

extension CanvasWorkspaceView {
    @MainActor func runTapNowToolProbe(directory: URL) async {
        var passed = 0, failures = [String]()
        func check(_ value: Bool, _ name: String) {
            if value { passed += 1 } else { failures.append(name) }
            NSLog("[TapNowTools] \(value ? "PASS" : "FAIL") \(name)")
        }
        guard let fixturePath = ProcessInfo.processInfo.environment["CLIPSLOTS_TOOL_FIXTURES"] else { return }
        let fixtures = URL(fileURLWithPath: fixturePath)
        func file(_ name: String) -> URL { fixtures.appendingPathComponent(name) }
        var sessions = [CanvasNodeKind: CanvasToolSession]()
        do {
            for kind in [CanvasNodeKind.threeD, .stage] {
                let before = canvas.nodes, cursor = canvas.history.cursor
                check(createNode(kind: kind, at: .zero, parentNodeId: nil, beginEditing: false) == nil
                    && canvas.nodes == before && canvas.history.cursor == cursor,
                    "retired \(kind) creation has no graph/history side effect")
            }
            for (index, kind) in [CanvasNodeKind.audio, .timeline].enumerated() {
                guard let node = createNode(kind: kind, at: CGPoint(x: 300 + index * 600, y: 400),
                    parentNodeId: nil, beginEditing: false) else { check(false, "create \(kind.rawValue)"); continue }
                check(node.kind.isEditableTool && !node.canGenerate, "tool route \(kind.rawValue)")
                check(try JSONDecoder().decode(CanvasNode.self, from: JSONEncoder().encode(node)) == node,
                    "node persistence \(kind.rawValue)")
                sessions[kind] = CanvasToolSession(canvas: canvas, store: store, node: node, attachments: [])
            }
            check(CanvasNodeSizing.initialSize(for: .timeline) == CGSize(width: 960, height: 104), "timeline 960x104")
            check(CanvasNodeSizing.initialSize(for: .audio) == CGSize(width: 444, height: 250), "audio 16:9")
            if let audio = sessions[.audio] {
                try await audio.ingest(file("tone.wav"))
                check(audio.waveform.count == 160 && (audio.waveform.max() ?? 0) > 0.9, "real audio waveform")
                check(audio.player.currentItem != nil, "audio native player")
                for _ in 0..<30 {
                    if audio.player.currentItem?.status == .readyToPlay { break }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                check(audio.player.currentItem?.status == .readyToPlay, "audio ready to play")
                audio.player.play(); try await Task.sleep(nanoseconds: 600_000_000)
                check(audio.player.currentTime().seconds > 0, "audio playback advances"); audio.player.pause()
                await audio.player.seek(to: CMTime(seconds: 1, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                try await Task.sleep(nanoseconds: 150_000_000)
                check(abs(audio.player.currentTime().seconds - 1) < 0.1, "audio seek")
                var config = audio.configuration; config.audio.scene = .speech
                config.audio.text = "ClipSlots native speech test."; audio.save(config, detail: "speech configuration")
                check(canvas.undo() != nil && audio.configuration.audio.text.isEmpty, "audio configuration undo")
                check(canvas.redo() != nil && audio.configuration.audio.text == config.audio.text, "audio configuration redo")
                let exporter = CanvasSpeechExporter(), output = directory.appendingPathComponent("speech.wav")
                _ = try await exporter.export(config.audio, to: output)
                let facts = try await CanvasToolMedia.inspect(output)
                check(facts.duration > 0 && !facts.video, "local speech WAV decode")
                let original = directory.appendingPathComponent("original.wav")
                try await audio.renderExport("wav", to: original, original: true)
                check(try Data(contentsOf: original) == Data(contentsOf: file("tone.wav")), "original audio exact export bytes")
                var invalid = audio.configuration; invalid.audio.pitch = .nan
                check(!audio.save(invalid, detail: "invalid") && audio.configuration == config, "invalid audio cannot overwrite configuration")
            }
            if let timeline = sessions[.timeline] {
                try await timeline.ingest(file("tone.wav")); try await timeline.ingest(file("tone.wav"))
                check(timeline.configuration.timeline.clips.count == 2, "timeline audio imports")
                var config = timeline.configuration
                config.timeline.clips[1].timelineStart = config.timeline.clips[0].duration
                check(timeline.save(config, detail: "sequence audio"), "timeline arrangement saves")
                let output = directory.appendingPathComponent("timeline.m4a")
                try await timeline.renderExport("m4a", to: output)
                let result = try await CanvasToolMedia.inspect(output)
                check(!result.video && abs(result.duration - config.timeline.duration) < 0.1, "timeline native audio mix/export")
                check(canvas.undo() != nil && timeline.configuration.timeline.clips[1].timelineStart == 0, "timeline arrangement undo")
                check(canvas.redo() != nil && timeline.configuration == config, "timeline arrangement redo")
                var bad = config; bad.timeline.clips[0].sourceEnd = 500
                check(!timeline.save(bad, detail: "invalid") && timeline.configuration == config, "timeline source bounds reject before save")
                if let media = try await timeline.receiveExport(output, type: "m4a", expected: config) {
                    check(media.kind == .audio && media.isUploadedAudio, "timeline merges to real downstream audio")
                    check(canvas.edges.contains { $0.fromNodeId == timeline.nodeID && $0.toNodeId == media.id }, "timeline output graph edge")
                    let persisted = store.canvasSlotAttachments(groupId: media.groupId, slot: media.slot)[0]
                    check(try Data(contentsOf: URL(fileURLWithPath: persisted.storagePath!)) == Data(contentsOf: output),
                        "timeline downstream exact bytes")
                    _ = canvas.undo()
                    check(canvas.node(id: media.id) == nil && store.canvasSlotAttachments(groupId: media.groupId, slot: media.slot).isEmpty,
                        "timeline merge undo node and bytes")
                    _ = canvas.redo()
                    check(canvas.node(id: media.id) != nil && store.canvasSlotAttachments(groupId: media.groupId, slot: media.slot).count == 1,
                        "timeline merge redo node and bytes")
                } else { check(false, "timeline downstream output") }
                do { _ = try await timeline.receiveExport(output, type: "m4a", expected: bad); check(false, "stale export guard") }
                catch { check(true, "stale export guard") }
                let count = canvas.nodes.count
                let cancelled = Task { try await timeline.receiveExport(output, type: "m4a", expected: config) }
                cancelled.cancel()
                do { _ = try await cancelled.value; check(false, "cancelled output transaction") }
                catch { check(canvas.nodes.count == count, "cancelled output transaction no partial node") }
            }
            await CanvasCloudRegression.run(fixtures: fixtures, directory: directory, check: check)
            try await CanvasToolUIRegression.run(sessions: sessions, canvas: canvas, directory: directory, check: check)
            check(canvas.flushSave(), "tool document durable save")
            let stored = CanvasStorage().load(projectId: canvas.activeProjectId)
            check(stored.nodes.filter { $0.kind.isEditableTool }.count == 3 && !stored.nodes.contains { $0.kind.isRetired },
                "two active tools and timeline output reload without retired creation")
            if ProcessInfo.processInfo.environment["CLIPSLOTS_TOOL_KEEP_OPEN"] == "1", let node = sessions[.timeline]?.node { openTool(node) }
        } catch { check(false, "tools exception: \(error.localizedDescription)") }
        let report: [String: Any] = ["complete": true, "passed": passed, "failures": failures,
            "scope": "active audio/timeline; waveform/play/seek/speech/mix/export; retired creation guard; durable graph and undo"]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: directory.appendingPathComponent("report.json"))
        }
        if ProcessInfo.processInfo.environment["CLIPSLOTS_TOOL_KEEP_OPEN"] != "1" { NSApp.terminate(nil) }
    }
}
#endif
