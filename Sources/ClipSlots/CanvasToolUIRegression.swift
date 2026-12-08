#if DEBUG
import AppKit
import SwiftUI
import ClipSlotsKit

@MainActor enum CanvasToolUIRegression {
    static func run(sessions: [CanvasNodeKind: CanvasToolSession], canvas: CanvasStore,
                    directory: URL, includeWorkspaceChecks: Bool = true,
                    check: (Bool, String) -> Void) async throws {
        NativeAccessibilityProbe.enable()
        if includeWorkspaceChecks { await runWorkspaceBeatProbe(directory: directory, check: check) }
        for skin in AppSkin.allCases {
            AppSkinCenter.apply(skin)
            for dark in [false, true] {
                for size in [NSSize(width: 800, height: 558), NSSize(width: 1080, height: 740)] {
                    for kind in [CanvasNodeKind.audio, .timeline] {
                        guard let session = sessions[kind] else { continue }
                        let host = NSHostingView(rootView: CanvasToolEditor(session: session, canvas: canvas))
                        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                        window.isReleasedWhenClosed = false
                        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                        window.contentView = host; window.makeKeyAndOrderFront(nil)
                        try await Task.sleep(for: .milliseconds(300))
                        host.layoutSubtreeIfNeeded()
                        let name = "\(kind.rawValue)-\(skin.rawValue)-\(dark ? "dark" : "light")-\(Int(size.width))"
                        func element(_ id: String) -> AnyObject? {
                            NativeAccessibilityProbe.elements(window).first { $0.accessibilityIdentifier?() == id }
                        }
                        let export = element("tool-export"), apply = element("tool-apply")
                        let contentFrame = window.convertToScreen(host.convert(host.bounds, to: nil))
                        func visible(_ node: AnyObject?) -> Bool {
                            guard let node, let rect = node.accessibilityFrame?() else { return false }
                            return rect.width > 5 && rect.height > 5 && contentFrame.insetBy(dx: -2, dy: -2).contains(rect)
                        }
                        check(visible(export) && (export?.accessibilityFrame?().width ?? 1000) < 110, "\(name) compact export inside window")
                        check(visible(apply), "\(name) apply outside inspector scroll")
                        let position = element("tool-playback-position")
                        let expected = String(format: "0.0 / %.1f s", session.mediaDuration)
                        let object = position as? NSObject
                        let selector = NSSelectorFromString("accessibilityValue")
                        let actual = object?.responds(to: selector) == true
                            ? object?.perform(selector)?.takeUnretainedValue() as? String : nil
                        check(session.mediaDuration > 0 && actual == expected, "\(name) duration visible before playback")
                        if kind == .audio && session.node?.isUploadedAudio == true {
                            check(element("tool-section-本机配音") == nil && element("tool-generate") == nil,
                                "\(name) uploaded audio has no generation controls")
                        }
                        if kind == .audio && session.node?.isUploadedAudio != true {
                            let generate = element("tool-generate")
                            check(visible(generate) && (generate?.accessibilityFrame?().maxX ?? 10000) < contentFrame.minX + size.width * 0.75,
                                "\(name) composer action under preview")
                        }
                        if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                            host.cacheDisplay(in: host.bounds, to: bitmap)
                            try bitmap.representation(using: .png, properties: [:])?
                                .write(to: directory.appendingPathComponent("ui-\(name).png"))
                        }
                        window.close()
                    }
                }
            }
        }
        if let session = sessions[.audio], let node = session.node,
           let fixture = ProcessInfo.processInfo.environment["CLIPSLOTS_TOOL_FIXTURES"] {
            let before = session.configuration, attachments = session.attachments
            let host = NSHostingView(rootView: CanvasToolEditor(session: session, canvas: canvas))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 558),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host; window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(200))
            try await session.ingest(URL(fileURLWithPath: fixture).appendingPathComponent("tone.wav"))
            try await Task.sleep(for: .milliseconds(150))
            let stored = session.store.canvasSlotAttachments(groupId: node.groupId, slot: node.slot)
            check(session.attachments == stored && session.attachments.count == attachments.count + 1
                && Set(session.attachments.map(\.id)).count == session.attachments.count,
                "mounted import keeps one attachment per ID after storage notification")
            _ = canvas.undo()
            try await Task.sleep(for: .milliseconds(150))
            check(session.configuration == before
                && session.store.canvasSlotAttachments(groupId: node.groupId, slot: node.slot) == attachments,
                "mounted import undo restores exact configuration/attachments")
            window.close()
        }
    }
}
#endif
