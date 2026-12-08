#if DEBUG
import AppKit
import SwiftUI
import QuickLookUI
import ClipSlotsKit

enum SlotHTMLPreviewRegression {
    @MainActor static func run(root: URL, check: (Bool, String) -> Void) async throws {
        let store = SlotStoreObservable()
        let group = try store.specialStorage.createSpecialSlot(name: "网页预览测试")
        let input = root.appendingPathComponent("中文 网页.HTML")
        let original = Data("""
            <!doctype html><meta charset="utf-8"><title>HTML fixture</title>
            <body style="margin:0;background:#0655bb;color:#fff;font:28px sans-serif">
            <h1>对比报告</h1><p>HTML slot preview</p></body>
            """.utf8)
        try original.write(to: input)
        let imported = try await store.importSelectedFile(input,
            snapshot: store.captureSlotEditor(slot: 1, groupID: group.id))
        guard let url = imported.primaryFileURL else { throw AgentCanvasError.unavailable }
        check(url != input && url.lastPathComponent == input.lastPathComponent
              && (try? Data(contentsOf: url)) == original, "上传后按原文件名和字节保留 HTML 正文")
        let host = NSHostingView(rootView: SlotCardView(slot: 1, content: imported, specialSlotId: group.id,
            onPaste: {}, onCopy: {}, onSave: {}, onClear: {}, onSetLabel: { _ in }, store: store))
        let window = NSWindow(contentRect: NSRect(x: 150, y: 150, width: 400, height: 380),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        let key = imported.thumbnailKey(specialSlotId: group.id, slot: 1)
        for _ in 0..<100 {
            if ThumbnailProvider.shared.image(for: key) != nil { break }
            if case .failed = ThumbnailProvider.shared.state(for: key) { break }
            try await Task.sleep(for: .milliseconds(110))
        }
        if let image = ThumbnailProvider.shared.image(for: key),
           let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) {
            var blue = 0
            for row in 1...8 {
                for column in 1...8 {
                    let color = bitmap.colorAt(x: bitmap.pixelsWide * column / 9,
                                               y: bitmap.pixelsHigh * row / 9)?.usingColorSpace(.sRGB)
                    if let color, color.blueComponent > 0.50 && color.redComponent < 0.24 && color.greenComponent < 0.55 {
                        blue += 1
                    }
                }
            }
            check(blue > 16, "槽位卡片缩略图含网页背景像素，确实渲染了原文")
        } else {
            check(false, "槽位卡片取得真实 HTML 缩略图")
        }
        try await Task.sleep(for: .milliseconds(170))
        if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent("html-card.png"))
        }
        func find<View: NSView>(_ type: View.Type, under view: NSView?, matches: (View) -> Bool) -> View? {
            guard let view else { return nil }
            if let found = view as? View, matches(found) { return found }
            for child in view.subviews {
                if let found = find(type, under: child, matches: matches) { return found }
            }
            return nil
        }
        guard let click = find(ClickHandleNSView.self, under: host, matches: {
            $0.moveSource != nil && $0.bounds.width > 200 && $0.bounds.height > 80
        }) else {
            check(false, "HTML 槽位预览区挂载实际点击入口")
            return
        }
        let point = click.convert(CGPoint(x: click.bounds.midX, y: click.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw AgentCanvasError.unavailable }
            if type == .leftMouseDown { click.mouseDown(with: event) } else { click.mouseUp(with: event) }
        }
        for _ in 0..<20 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(80)) }
        let preview = find(QLPreviewView.self, under: window.attachedSheet?.contentView, matches: { _ in true })
        check((preview?.previewItem as? NSURL) == (url as NSURL), "点击槽位打开系统预览，并传入同一份本地 HTML")
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        check((try? Data(contentsOf: url)) == original && (try? Data(contentsOf: input)) == original,
              "预览后槽位与原文件字节均无变化")
    }
}
#endif
