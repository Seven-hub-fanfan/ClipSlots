#if DEBUG
import AppKit
import SwiftUI
import ClipSlotsKit

@MainActor extension CanvasWorkspaceView {
    func runTimelineVideoPickProbe(directory: URL, check: (Bool, String) -> Void,
                                   find: (String) -> AnyObject?, click: (String) async -> Bool,
                                   escape: () async -> Void, screenshot: (String) -> Void) async {
        func settle(_ milliseconds: Int = 160) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        func wait(_ predicate: () -> Bool) async {
            for _ in 0..<40 where !predicate() { await settle(70) }
        }
        func clickAt(_ point: CGPoint) async {
            guard let anchor = inputRouter.anchorView, let window = anchor.window else { return }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: anchor.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 7, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
                await settle(60)
            }
        }
        func make(_ kind: CanvasNodeKind, x: CGFloat, y: CGFloat) -> CanvasNode? {
            guard let node = createNode(kind: kind, at: .init(x: x, y: y), parentNodeId: nil,
                                        beginEditing: false, quiet: true) else { return nil }
            canvas.updateNode(id: node.id) { $0.x = x; $0.y = y }
            return node
        }
        canvas.projectHomePresented = false
        NSApp.appearance = NSAppearance(named: .aqua)
        inputRouter.anchorView?.window?.appearance = NSAppearance(named: .aqua)
        pan = CGSize(width: 38, height: 16); zoom = 0.65
        guard let first = make(.video, x: 85, y: 160), let second = make(.video, x: 681, y: 160),
              let empty = make(.video, x: 1300, y: 160), let image = make(.image, x: 85, y: 510),
              let bad = make(.video, x: 1300, y: 510), let text = make(.text, x: 688, y: 511),
              let timeline = make(.timeline, x: 440, y: 805) else {
            check(false, "created seven picker fixtures")
            return
        }
        let broken = directory.appendingPathComponent("broken.mp4")
        try? Data("Corrupt video fixture".utf8).write(to: broken)
        let movie = directory.appendingPathComponent("fixture.mp4")
        for (node, url, name) in [(first, movie, "shot-A.mp4"), (second, movie, "shot-B.mov"),
                                  (image, directory.appendingPathComponent("fixture.png"), "still.png"),
                                  (bad, broken, "broken.mp4")] {
            guard let attachment = store.appendCanvasGeneratedAttachment(
                .init(name: name, type: .file, storagePath: url.path), groupId: node.groupId, slot: node.slot) else {
                check(false, "stored \(name)")
                return
            }
            canvas.updateNode(id: node.id) { $0.outputAttachmentIds = [attachment.id.uuidString] }
        }
        commitEdit(text, text: "画布文字节点\n镜头缓慢推进，人物停在画面中央。")
        _ = canvas.connect(from: text.id, to: empty.id)
        canvas.clearSelection()
        refreshCanvasContent()
        await wait { renderMedia(of: first) != nil && renderMedia(of: second) != nil && renderMedia(of: bad) != nil }
        await settle(350)
        let add = "tool-add-\(timeline.id)"
        let firstID = "canvas-timeline-pick-\(first.id)", secondID = "canvas-timeline-pick-\(second.id)"
        let frame = find(add)?.accessibilityFrame?()
        check((frame?.width ?? 0) > 430, "the empty timeline's plus covers the whole center strip")
        screenshot("timeline-empty-plus")
        NSLog("[TimelinePreview] capture timeline-before-focus")
        await settle(360)
        let entered = await click(add)
        await wait { find(secondID) != nil && find(firstID) != nil }
        check(entered && find("canvas-timeline-pick-layer") != nil &&
              Set(timelineVideoPicker?.urls.keys.map { $0 } ?? []) == Set([first.id, second.id]) &&
              find("canvas-timeline-pick-\(empty.id)") == nil && find("canvas-timeline-pick-\(bad.id)") == nil &&
              find("canvas-timeline-pick-\(image.id)") == nil, "only playable video nodes are exposed and clickable")
        if timelineVideoPicker == nil { return }
        await settle(300)
        screenshot("timeline-focused")
        NSLog("[TimelinePreview] capture timeline-focused")
        await settle(400)
        let pickedSecond = await click(secondID)
        await wait { canvas.node(id: timeline.id)?.tools?.timeline.clips.count == 1 }
        if let bounds = inputRouter.anchorView?.bounds {
            await clickAt(CGPoint(x: bounds.width * 0.57, y: bounds.height * 0.70))
        }
        let single = canvas.node(id: timeline.id)?.tools?.timeline.clips.first
        let singleID = single.map { "tool-timeline-thumbnail-\($0.id)" } ?? ""
        await wait { single.map { CanvasToolThumbnailDiagnostics.loaded[$0.id] != nil } ?? false }
        let shortFrame = find(singleID)?.accessibilityFrame?() ?? .zero
        let nextButton = find(add)?.accessibilityFrame?() ?? .zero
        check(timelineVideoPicker == nil && abs((single?.duration ?? 0) - 5) < 0.02 &&
              shortFrame.height > 0 && (1.75...2.0).contains(shortFrame.width / shortFrame.height) &&
              nextButton.minX >= shortFrame.maxX && nextButton.minX - shortFrame.maxX < 12,
              "a loaded five-second video stays compact and leaves Add next to its thumbnail")
        screenshot("timeline-single")
        NSLog("[TimelinePreview] capture timeline-single")
        await settle(420)
        let removedSingle = canvas.undo() != nil
        let returnedToPicker = await click(add)
        await wait { find(secondID) != nil && find(firstID) != nil }
        _ = await click(secondID)
        let pickedFirst = await click(firstID)
        _ = await click(secondID)
        await wait { canvas.node(id: timeline.id)?.tools?.timeline.clips.count == 2 }
        let clips = canvas.node(id: timeline.id)?.tools?.timeline.clips ?? []
        check(pickedSecond && removedSingle && returnedToPicker && pickedFirst &&
              clips.map(\.name) == ["shot-B.mov", "shot-A.mp4"] &&
              clips.allSatisfy { !$0.isAudio && $0.duration > 0 } &&
              (clips.count != 2 || abs(clips[1].timelineStart - clips[0].end) < 0.001),
              "repeated clicks import distinct videos in order without leaving the picker")
        check(timelineVideoPicker?.picked == Set([first.id, second.id]) && canvas.selectedNodeIds.isEmpty,
              "picker checkmarks do not change canvas selection")
        screenshot("timeline-multi-selected")
        if let bounds = inputRouter.anchorView?.bounds {
            await clickAt(CGPoint(x: bounds.width * 0.57, y: bounds.height * 0.70))
        }
        await wait { timelineVideoPicker == nil }
        check(timelineVideoPicker == nil && find("canvas-timeline-pick-layer") == nil &&
              canvas.node(id: timeline.id)?.tools?.timeline.clips == clips,
              "a background click cancels the mode and keeps already added clips")
        let bytes = liveAttachments(for: timeline)
        check(bytes.count == 2 && bytes.allSatisfy { $0.canvasLocalURL != nil } &&
              liveAttachments(for: first).count == 1 && liveAttachments(for: second).count == 1,
              "timeline has independent videos and neither source node is edited")
        let reentered = await click(add)
        check(reentered && timelineVideoPicker != nil, "a nonempty timeline can add more videos")
        await escape()
        check(timelineVideoPicker == nil && canvas.node(id: timeline.id)?.tools?.timeline.clips == clips,
              "Escape exits without changing clips")
        _ = canvas.undo()
        check(canvas.node(id: timeline.id)?.tools?.timeline.clips.count == 1 &&
              liveAttachments(for: timeline).count == 1, "undo removes the most recent clip and its attachment")
        _ = canvas.redo()
        check(canvas.node(id: timeline.id)?.tools?.timeline.clips == clips &&
              liveAttachments(for: timeline).map(\.id) == bytes.map(\.id), "redo restores exact clip identities and attachments")
        await settle(300)
        screenshot("timeline-populated")
        let light = NSApp.appearance
        let dark = NSAppearance(named: .darkAqua)
        NSApp.appearance = dark
        inputRouter.anchorView?.window?.appearance = dark
        await settle(240)
        _ = await click(add)
        await wait { find(secondID) != nil && find(firstID) != nil }
        NSLog("[TimelinePreview] capture timeline-focused-dark")
        await settle(450)
        await escape()
        NSApp.appearance = light
        inputRouter.anchorView?.window?.appearance = light
        if let clip = clips.first {
            canvas.updateNode(id: timeline.id) { node in
                var tools = node.tools ?? CanvasToolConfiguration()
                tools.timeline.clips = (0..<12).map { _ in
                    var copy = clip
                    copy.id = UUID().uuidString
                    return copy
                }
                tools.timeline.reflowVideo()
                node.tools = tools
            }
            await wait { find("tool-timeline-scroll-\(timeline.id)") != nil }
            let track = find("tool-timeline-scroll-\(timeline.id)")
            func nativeScrollView() -> NSScrollView? {
                if let track = track as? NSScrollView { return track }
                guard let frame = track?.accessibilityFrame?(), let window = inputRouter.anchorView?.window,
                      let content = window.contentView else { return nil }
                let center = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
                var view = content.hitTest(center)
                while let current = view {
                    if let scroll = current as? NSScrollView { return scroll }
                    view = current.superview
                }
                return nil
            }
            let scroll = nativeScrollView()
            let startX = scroll?.contentView.bounds.minX ?? 0
            let stablePan = pan
            if let scroll, let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                            wheel1: 0, wheel2: -160, wheel3: 0),
               let event = NSEvent(cgEvent: cg) {
                scroll.scrollWheel(with: event)
            }
            await settle(240)
            check((scroll?.contentView.bounds.minX ?? 0) > startX + 60 && pan == stablePan && find(add) != nil,
                  "a horizontal scroll moves the crowded track while Add and the canvas stay put")
            screenshot("timeline-overflow")
            canvas.updateNode(id: timeline.id) { $0.tools?.timeline.clips = clips }
        }
        openAddMenu(atScreen: CGPoint(x: 190, y: 276), parentNodeId: nil)
        await settle(350)
        check(find("剪辑时间线") != nil && find("将画面想法优化为生图 Prompt") == nil &&
              find("音乐、配音与音效") == nil && find("串联片段，剪辑与合并导出") == nil, "add node menu keeps only the marked row titles")
        screenshot("add-node-menu")
    }
}
#endif
