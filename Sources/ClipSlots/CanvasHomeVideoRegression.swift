#if DEBUG || CINEMAP_INSPECTION
import AppKit
import AVFoundation
import WebKit
import ClipSlotsKit
import CryptoKit

/// Exercise the actual WebKit media pipeline with a tiny generated H.264 file
/// ingested through the same .bin storage path as generated canvas videos.
@MainActor enum CanvasHomeVideoRegression {
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard env["CLIPSLOTS_HOME_VIDEO_REGRESSION"] == "1",
              let reportPath = env["CLIPSLOTS_HOME_REPORT"],
              (reportPath.hasPrefix("/private/tmp/clipslots-cinemap-home-149/")
                || reportPath.hasPrefix("/private/tmp/clipslots-switch-150/")) else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            let output = URL(fileURLWithPath: reportPath).deletingLastPathComponent()
            var checks: [[String: Any]] = [], states: [[String: Any]] = []
            func check(_ passed: Bool, _ name: String) {
                checks.append(["name": name, "passed": passed])
                print("\(passed ? "PASS" : "FAIL") \(name)")
                fflush(stdout)
            }
            do {
                let root = output.appendingPathComponent("data")
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let movie = output.appendingPathComponent("fixture.mp4")
                try await makeVideo(movie)
                let videoProject = CanvasProject(name: "视频自动播放 · 16:9")
                let pendingProject = CanvasProject(name: "待生成视频")
                let emptyProject = CanvasProject(name: "空白画布")
                let projects = [videoProject, pendingProject, emptyProject]
                let privateSlots = SpecialSlotStorage(baseDirectory: root.appendingPathComponent("canvas/private_slots"), role: .canvasPrivate)
                for project in projects {
                    _ = try privateSlots.ensureReservedGroup(id: project.privateGroupId, name: project.privateGroupName)
                }
                let attachment = SlotContent.SlotAttachment(name: "真实产物.mp4", type: .file, path: movie.path)
                var movieContent = SlotContent(text: "这段视频的 Prompt 不应出现在媒体预览")
                movieContent.attachments = [attachment]
                check(privateSlots.set(1, content: movieContent, in: videoProject.privateGroupId), "Generated video fixture writes through real slot storage")
                privateSlots.slotStorage(for: videoProject.privateGroupId).finishPendingWritesBeforeMovingDirectory()
                let stored = privateSlots.get(1, in: videoProject.privateGroupId).attachments[0]
                check(stored.storageFileURL?.pathExtension == "bin", "Fixture reproduces generated videos stored as .bin")
                var hero = CanvasNode(pageId: SpecialSlotStorage.canvasPrivatePageId,
                    groupId: videoProject.privateGroupId, slot: 1, kind: .video, x: 900, y: 80)
                hero.outputAttachmentIds = [attachment.id.uuidString]
                var secondary = hero
                secondary.slot = 3; secondary.x = 500
                check(privateSlots.set(3, content: movieContent, in: videoProject.privateGroupId), "Second video fixture has an independent slot identity")
                var imageContent = SlotContent()
                let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 360, pixelsHigh: 480,
                    bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                for y in 0..<480 { for x in 0..<360 {
                    let at = y * bitmap.bytesPerRow + x * 3
                    bitmap.bitmapData![at] = UInt8(80 + x * 160 / 360)
                    bitmap.bitmapData![at + 1] = UInt8(80 + y * 130 / 480)
                    bitmap.bitmapData![at + 2] = 150
                }}
                imageContent.attachments = [.init(name: "portrait.jpg", type: .image,
                    data: bitmap.representation(using: .jpeg, properties: [:]))]
                check(privateSlots.set(2, content: imageContent, in: videoProject.privateGroupId), "Portrait fixture writes through real slot storage")
                privateSlots.slotStorage(for: videoProject.privateGroupId).finishPendingWritesBeforeMovingDirectory()
                var portrait = CanvasNode(pageId: SpecialSlotStorage.canvasPrivatePageId,
                    groupId: videoProject.privateGroupId, slot: 2, kind: .image, x: 600, y: 300)
                portrait.mediaRole = .source
                var source = hero
                source.slot = 4; source.x = 1200; source.mediaRole = .source
                check(privateSlots.set(4, content: movieContent, in: videoProject.privateGroupId), "Input video fixture has an independent slot identity")
                privateSlots.slotStorage(for: videoProject.privateGroupId).finishPendingWritesBeforeMovingDirectory()
                let document = CanvasDocument(nodes: [source, portrait, secondary, hero],
                    edges: [CanvasEdge(fromNodeId: source.id, toNodeId: hero.id)])
                let storage = CanvasStorage(rootOverride: root)
                check(storage.save(document, projectId: videoProject.id), "Graph fixture saves with a real source-to-output edge")
                var pending = hero
                pending.groupId = pendingProject.privateGroupId
                pending.outputAttachmentIds = []; pending.inputAttachmentIds = [attachment.id.uuidString]
                check(privateSlots.set(1, content: movieContent, in: pendingProject.privateGroupId), "Pending fixture retains its input video and Prompt")
                privateSlots.slotStorage(for: pendingProject.privateGroupId).finishPendingWritesBeforeMovingDirectory()
                check(storage.save(CanvasDocument(nodes: [pending]), projectId: pendingProject.id), "Pending graph persists without an output")
                let graphURL = root.appendingPathComponent("canvas/projects/\(videoProject.id)/canvas.json")
                let before = try Data(contentsOf: graphURL)
                let snapshot = await Task.detached {
                    CanvasHomeSnapshot.load(projects: projects, root: root, documents: [:])
                }.value
                let outputs = snapshot.projects[0].outputs
                check(outputs.count == 3 && outputs.first?.id == hero.id && !outputs.contains { $0.id == source.id },
                      "Terminal media wins over the farther-right input; hero and two static cards remain")
                check(outputs[0].playbackTicket != nil && outputs[0].ticket != nil && outputs[0].text.isEmpty,
                      "Real .bin video has both playback and poster tickets, with no Prompt fallback")
                check(abs((outputs.first?.aspect ?? 0) - 16.0 / 9) < 0.001 && abs((outputs.dropFirst().first?.aspect ?? 0) - 0.75) < 0.001,
                      "Movie and portrait keep their original media aspect ratios")
                check((snapshot.projects[0].json["sheets"] as? [Any])?.count == 1,
                      "Three nodes in one canvas produce exactly one folder sheet")
                let pendingOutput = snapshot.projects[1].outputs.first
                check(pendingOutput?.type == "pending" && pendingOutput?.text == "" && pendingOutput?.playbackTicket == nil,
                      "Unproduced video neither plays its input nor displays its Prompt")
                check(before == (try Data(contentsOf: graphURL)), "Snapshot preserves the saved graph byte for byte")

                var notified = false, failed = false
                let parent = CanvasHomeWebView(snapshot: snapshot, activeID: videoProject.id, light: false,
                    onReadiness: { result in
                        if case .success = result { notified = true } else { failed = true; print(result) }
                    }, onAction: { _, _, _, _ in })
                let coordinator = CanvasHomeWebView.Coordinator(parent)
                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = .nonPersistent()
                configuration.mediaTypesRequiringUserActionForPlayback = []
                let handler = CanvasHomeSchemeHandler(directory: CanvasProjectHomeResources.directory!)
                configuration.setURLSchemeHandler(handler, forURLScheme: "clipslots-home")
                coordinator.handler = handler
                configuration.userContentController.add(coordinator, name: "projectHome")
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                    styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
                // Keep this short-lived verification window visible even if
                // the user is working in another app or full-screen Space.
                window.level = .floating
                window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
                let web = WKWebView(frame: window.contentView!.bounds, configuration: configuration)
                web.navigationDelegate = coordinator; coordinator.webView = web
                window.contentView = web; window.center(); window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                window.orderFrontRegardless()
                web.load(URLRequest(url: URL(string: "clipslots-home://app/index.html")!))
                coordinator.startDeadline()
                @MainActor func read(_ code: String) async throws -> Any {
                    try await withCheckedThrowingContinuation { continuation in
                        web.callAsyncJavaScript(code, arguments: [:], in: nil, in: .page) {
                            continuation.resume(with: $0)
                        }
                    }
                }
                @MainActor func inspect() async throws -> [String: Any] {
                    var state = (try await read("return window.projectHome.inspect()")) as? [String: Any] ?? [:]
                    state["nativeVisible"] = window.isVisible
                    state["nativeOcclusionVisible"] = window.occlusionState.contains(.visible)
                    state["nativeActiveSpace"] = window.isOnActiveSpace
                    return state
                }
                @MainActor func capture(_ name: String) async throws {
                    let image: NSImage = try await withCheckedThrowingContinuation { continuation in
                        web.takeSnapshot(with: nil) { image, error in
                            if let image { continuation.resume(returning: image) }
                            else { continuation.resume(throwing: error ?? URLError(.unknown)) }
                        }
                    }
                    let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
                    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name + ".png"))
                }
                for _ in 0..<150 {
                    if notified || failed { break }
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
                check(notified && !failed, "Actual WebKit page becomes ready with loopback video transport")
                var rendered: [String: Any] = [:]
                for _ in 0..<160 {
                    rendered = try await inspect()
                    if let video = (rendered["videos"] as? [[String: Any]])?.first,
                       (video["time"] as? Double ?? 0) > 0.5, video["paused"] as? Bool == false { break }
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
                states.append(["phase": "playing", "state": rendered])
                check(rendered["visibility"] as? String == "visible" && rendered["nativeOcclusionVisible"] as? Bool == true,
                      "Autoplay is measured in a visibly rendered native window")
                let videos = rendered["videos"] as? [[String: Any]] ?? []
                check(videos.count == 1 && videos[0]["node"] as? String == hero.id,
                      "Only the hero creates a video player; adjacent videos remain still covers")
                check(videos.first?["paused"] as? Bool == false && (videos.first?["time"] as? Double ?? 0) > 0.5,
                      "Muted hero automatically advances its playback time in WebKit")
                check(videos.first?["muted"] as? Bool == true && videos.first?["loop"] as? Bool == true
                    && videos.first?["inline"] as? Bool == true && videos.first?["error"] is NSNull,
                      "Hero uses muted inline looping playback")
                check(videos.first?["width"] as? Int == 640 && videos.first?["height"] as? Int == 360,
                      "WebKit decodes the actual H.264 video at 640 by 360")
                check((rendered["errors"] as? [Any])?.isEmpty == true, "No page script errors after autoplay")
try await capture("home-dark-playing")
                let switchEvidence = try await read("""
                const hero = document.querySelector('.ch-hero-video.ready');
                const savedLayers = new Set(document.querySelectorAll('.ch-layer:not(.out)'));
                window.projectHome.moveTo('\(pendingProject.id)');
                const counts = {frames:0, blank:0, partialOpacity:0, sawPending:false};
                const start = performance.now();
                await new Promise(resolve => {
                  const sample = () => {
                    const monitor = document.querySelector('.ch-mon-in').getBoundingClientRect();
                    const layers = [...document.querySelectorAll('.ch-layer')].filter(layer => {
                      const r = layer.getBoundingClientRect();
                      return r.right > monitor.left && r.left < monitor.right
                        && getComputedStyle(layer.parentElement).visibility !== 'hidden';
                    });
                    const painted = layers.filter(layer => Number(getComputedStyle(layer).opacity) === 1);
                    counts.frames++;
                    if (!painted.length) counts.blank++;
                    if (layers.some(layer => { const a = Number(getComputedStyle(layer).opacity); return a > 0 && a < 1; }))
                      counts.partialOpacity++;
                    counts.sawPending ||= painted.some(layer => layer.querySelector('.ch-oc.pending'));
                    if (performance.now() - start < 800) requestAnimationFrame(sample); else resolve();
                  };
                  requestAnimationFrame(sample);
                });
                return {...counts, hadLiveVideo:!!hero, hadPaintedLayer:savedLayers.size > 0,
                  stillPlaying:!!hero && !hero.paused};
                """) as? [String: Any] ?? [:]
                states.append(["phase": "carousel-handoff", "state": switchEvidence])
                check((switchEvidence["frames"] as? Int ?? 0) > 10
                        && switchEvidence["blank"] as? Int == 0 && switchEvidence["partialOpacity"] as? Int == 0
                        && switchEvidence["sawPending"] as? Bool == true,
                      "Project carousel never exposes an empty or half-dimmed monitor frame during the switch")
                _ = try await read("window.projectHome.moveTo('\(videoProject.id)'); return true")
                for _ in 0..<100 {
                    if (try await read("return !!document.querySelector('.ch-hero-video.ready:not([paused])')")) as? Bool == true { break }
                    try await Task.sleep(nanoseconds: 40_000_000)
                }
                _ = try await read("window.fixtureVideo=document.querySelector('video');return true")
                _ = try await read("window.projectHome.setTheme(true); window.projectHome.setLanguage('en'); return true")
                try await Task.sleep(nanoseconds: 300_000_000)
                check(try await read("return window.fixtureVideo===document.querySelector('video') && !window.fixtureVideo.paused") as? Bool == true,
                      "Theme and language switching preserve the live player")
                try await capture("home-light-playing")
                window.setContentSize(NSSize(width: 1100, height: 760))
                try await Task.sleep(nanoseconds: 350_000_000)
                check(try await read("return window.fixtureVideo===document.querySelector('video') && !window.fixtureVideo.paused") as? Bool == true,
                      "Native window resize reflows existing nodes without recreating the player")
                let refreshed = await Task.detached {
                    CanvasHomeSnapshot.load(projects: projects, root: root, documents: [:])
                }.value
                check(refreshed.projects[0].outputs.first?.playbackTicket == outputs.first?.playbackTicket
                    && refreshed.projects[0].outputs.first?.ticket == outputs.first?.ticket,
                      "Unchanged original videos and posters retain stable opaque tickets across snapshots")
                coordinator.parent = CanvasHomeWebView(snapshot: refreshed, activeID: videoProject.id,
                    light: true, language: .english, onAction: { _, _, _, _ in })
                coordinator.update()
                try await Task.sleep(nanoseconds: 400_000_000)
                check(try await read("return window.fixtureVideo===document.querySelector('video') && !window.fixtureVideo.paused") as? Bool == true,
                      "Native snapshot refresh preserves the current video decoder and playback position")
                let afterResize = try await inspect()
                states.append(["phase": "resized", "state": afterResize])
                _ = try await read("window.fixtureVideo.currentTime=window.fixtureVideo.duration-0.2; return true")
                try await Task.sleep(nanoseconds: 500_000_000)
                check(try await read("return !window.fixtureVideo.paused && window.fixtureVideo.currentTime<1") as? Bool == true,
                      "Playback crosses the actual end of the movie and loops automatically")
                window.orderOut(nil)
                try await Task.sleep(nanoseconds: 500_000_000)
                check(try await read("return document.hidden && window.fixtureVideo.paused") as? Bool == true,
                      "Hiding the native window pauses the hero")
                window.makeKeyAndOrderFront(nil)
                window.orderFrontRegardless()
                try await Task.sleep(nanoseconds: 500_000_000)
                check(try await read("return !document.hidden && !window.fixtureVideo.paused") as? Bool == true,
                      "Revealing the native window resumes the hero")
                if let source = videos.first?["src"] as? String, let url = URL(string: source) {
                    let original = try Data(contentsOf: movie)
                    let session = URLSession(configuration: .ephemeral)
                    for (range, slice) in [("bytes=0-31", 0..<32), ("bytes=-64", (original.count - 64)..<original.count),
                                           ("bytes=32-63", 32..<64)] {
                        var request = URLRequest(url: url); request.setValue(range, forHTTPHeaderField: "Range")
                        let (body, response) = try await session.data(for: request)
                        check((response as? HTTPURLResponse)?.statusCode == 206 && body == original.subdata(in: slice),
                              "HTTP \(range) streams byte-exact ranges from the .bin alias")
                    }
                    var request = URLRequest(url: url); request.httpMethod = "HEAD"
                    let (body, response) = try await session.data(for: request)
                    check(body.isEmpty && (response as? HTTPURLResponse)?.expectedContentLength == Int64(original.count),
                          "HEAD reports the original byte length rather than the symlink length")
                    request.httpMethod = "GET"; request.setValue("bytes=999999999-", forHTTPHeaderField: "Range")
                    let (_, invalid) = try await session.data(for: request)
                    check((invalid as? HTTPURLResponse)?.statusCode == 416
                        && (invalid as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") == "bytes */\(original.count)",
                          "Out-of-bounds ranges return 416 with the original video length")
                    let (_, unknown) = try await session.data(from: url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString))
                    check((unknown as? HTTPURLResponse)?.statusCode == 404, "Unknown video tickets cannot read arbitrary files")
                    session.invalidateAndCancel()
                } else { check(false, "Live video exposes an opaque loopback transport URL") }
                _ = try await read("window.projectHome.moveTo('\(pendingProject.id)'); return true")
                try await Task.sleep(nanoseconds: 1_200_000_000)
                let pendingState = try await inspect()
                states.append(["phase": "pending", "state": pendingState])
                check(pendingState["current"] as? String == pendingProject.id, "Folder selection switches to the pending project")
                check(try await read("return window.fixtureVideo.paused && !window.fixtureVideo.hasAttribute('src')") as? Bool == true,
                      "Leaving a video retires its decoder and clears its source")
                check(try await read("return !document.querySelector('.ch-outs').textContent.includes('Prompt')") as? Bool == true,
                      "Pending preview never falls back to the video Prompt")
                try await capture("home-light-pending")
                _ = try await read("window.projectHome.moveTo('\(emptyProject.id)'); return true")
                try await Task.sleep(nanoseconds: 1_000_000_000)
                check(try await read("return !!document.querySelector('.ch-mon-slot:not([style*=\"hidden\"]) .ch-motif')") as? Bool == true,
                      "Empty project displays the reference canvas motif")
                try await capture("home-light-empty")
                _ = try await read("window.projectHome.setTheme(false); return true")
                try await capture("home-dark-empty")
                _ = try await read("window.projectHome.moveTo('\(videoProject.id)'); return true")
                try await Task.sleep(nanoseconds: 1_200_000_000)
                _ = try await read("document.querySelector('.ch-clips').dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight',bubbles:true})); return true")
                try await Task.sleep(nanoseconds: 1_000_000_000)
                check((try await inspect())["current"] as? String != videoProject.id, "Keyboard arrow switches projects through the reference carousel")
                if let path = env["CLIPSLOTS_HOME_SAMPLE_VIDEO_PATH"], let name = env["CLIPSLOTS_HOME_SAMPLE_VIDEO_NAME"] {
                    var sampleContent = SlotContent()
                    let sampleAttachment = SlotContent.SlotAttachment(name: name, type: .file, storagePath: path)
                    sampleContent.attachments = [sampleAttachment]
                    check(privateSlots.set(5, content: sampleContent, in: videoProject.privateGroupId),
                          "Necessary real-video sample is ingested into isolated fixture storage")
                    privateSlots.slotStorage(for: videoProject.privateGroupId).finishPendingWritesBeforeMovingDirectory()
                    let sampleNode = CanvasNode(pageId: SpecialSlotStorage.canvasPrivatePageId,
                        groupId: videoProject.privateGroupId, slot: 5, kind: .video, x: 0, y: 0,
                        outputAttachmentIds: [sampleAttachment.id.uuidString])
                    let sampleSnapshot = await Task.detached {
                        CanvasHomeSnapshot.load(projects: [videoProject], root: root,
                            documents: [videoProject.id: CanvasDocument(nodes: [sampleNode])])
                    }.value
                    coordinator.parent = CanvasHomeWebView(snapshot: sampleSnapshot, activeID: videoProject.id, light: false,
                        onAction: { _, _, _, _ in })
                    coordinator.update()
                    try await Task.sleep(nanoseconds: 400_000_000)
                    _ = try await read("window.projectHome.moveTo('\(videoProject.id)'); return true")
                    var realState: [String: Any] = [:]
                    for _ in 0..<120 {
                        realState = try await inspect()
                        let video = (realState["videos"] as? [[String: Any]])?.first
                        if video?["paused"] as? Bool == false && (video?["time"] as? Double ?? 0) > 0.5 { break }
                        try await Task.sleep(nanoseconds: 50_000_000)
                    }
                    states.append(["phase": "real-video", "state": realState])
                    let actual = (realState["videos"] as? [[String: Any]])?.first
                    check(actual?["paused"] as? Bool == false && (actual?["time"] as? Double ?? 0) > 0.5,
                          "User's actual generated .bin video automatically plays in the real WebKit homepage")
                    check((actual?["width"] as? Int ?? 0) > 0 && (actual?["height"] as? Int ?? 0) > 0 && actual?["error"] is NSNull,
                          "User's actual generated video decodes successfully without a media error")
                    try await capture("home-real-video-dark")
                    _ = try await read("window.projectHome.setTheme(true); return true")
                    try await capture("home-real-video-light")
                }
                _ = try await read("window.projectHome.dispose(); return true")
                check(try await read("return document.querySelectorAll('video').length===0") as? Bool == true,
                      "Homepage disposal removes all players")
                coordinator.videoServer.stop()
                coordinator.invalidate()
                web.configuration.userContentController.removeScriptMessageHandler(forName: "projectHome")
                web.stopLoading(); web.navigationDelegate = nil; coordinator.webView = nil
                window.orderOut(nil)
                check(before == (try Data(contentsOf: graphURL)), "Autoplay, themes and navigation do not modify the canvas document")
            } catch { check(false, "Video regression error: \(error)") }
            let failed = checks.filter { $0["passed"] as? Bool == false }.count
            let result: [String: Any] = ["completed": true, "checks": checks, "failed": failed, "states": states]
            do {
                try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                    .write(to: URL(fileURLWithPath: reportPath))
            } catch { print(error); exit(1) }
            exit(failed == 0 ? 0 : 1)
        }
        Timer.scheduledTimer(withTimeInterval: 65, repeats: false) { _ in exit(1) }
        NSApplication.shared.run()
        exit(1)
    }

    private static func makeVideo(_ url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? URLError(.cannotCreateFile) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<60 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 640, 360, kCVPixelFormatType_32ARGB, nil, &buffer)
            guard let buffer else { throw URLError(.cannotCreateFile) }
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 640, height: 360,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
            context.setFillColor(CGColor(red: 0.07, green: 0.22, blue: 0.19, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
            for stripe in 0..<6 {
                context.setFillColor(CGColor(red: 0.92, green: 0.48 + Double(stripe) * 0.06, blue: 0.18, alpha: 1))
                context.fillEllipse(in: CGRect(x: (frame * 7 + stripe * 100) % 740 - 100,
                    y: 40 + stripe * 40, width: 160, height: 100))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 15)) else {
                throw writer.error ?? URLError(.cannotWriteToFile)
            }
        }
        input.markAsFinished()
        await withCheckedContinuation { continuation in writer.finishWriting { continuation.resume() } }
        if let error = writer.error { throw error }
    }
}
#endif
