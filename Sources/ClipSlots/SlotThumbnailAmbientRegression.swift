#if DEBUG || CINEMAP_INSPECTION
import AppKit
import SwiftUI
import ClipSlotsKit

@MainActor enum SlotThumbnailAmbientRegression {
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard env["CLIPSLOTS_THUMBNAIL_REGRESSION"] == "1",
              let path = env["CLIPSLOTS_DATA_DIR"],
              path.hasPrefix("/private/tmp/clipslots-delete-20261123/ui/thumbnail/"),
              let report = env["CLIPSLOTS_THUMBNAIL_REPORT"] else { return }
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in await run(root: URL(fileURLWithPath: path), report: URL(fileURLWithPath: report)) }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { _ in exit(1) }
        NSApplication.shared.run()
        exit(1)
    }

    private static func run(root: URL, report: URL) async {
        var checks: [[String: Any]] = []
        func check(_ success: Bool, _ name: String) {
            checks.append(["name": name, "passed": success])
            print("\(success ? "PASS" : "FAIL") \(name)")
        }
        func source(_ size: CGSize, _ color: NSColor) -> NSImage {
            let image = NSImage(size: size)
            image.lockFocus()
            color.setFill(); NSRect(origin: .zero, size: size).fill()
            image.unlockFocus()
            return image
        }
        func png(_ image: NSImage) -> Data {
            NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        }
        func content(_ image: NSImage) -> SlotContent {
            var value = SlotContent()
            value.items = [[.init(type: "public.png", data: png(image))]]
            return value
        }
        func bitmap(_ image: NSImage) -> NSBitmapImageRep {
            NSBitmapImageRep(cgImage: image.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
        }
        let orange = source(CGSize(width: 480, height: 90), .orange)
        let blue = source(CGSize(width: 90, height: 480), .blue)
        for (name, image, size) in [
            ("landscape", orange, CGSize(width: 240, height: 160)),
            ("portrait", blue, CGSize(width: 240, height: 160)),
            ("large viewport", orange, CGSize(width: 1800, height: 1000))
        ] {
            let request = SlotThumbnailAmbientRenderer.Request(contentKey: name, size: size)
            let output = await SlotThumbnailAmbientRenderer.image(image, request: request)
            check(output != nil, "\(name) produces backdrop")
            if let output {
                let pixels = bitmap(output)
                try? pixels.representation(using: .png, properties: [:])?.write(to: report.deletingLastPathComponent()
                    .appendingPathComponent("raster-\(name).png"))
                print("Raster \(name): \(pixels.pixelsWide)x\(pixels.pixelsHigh), alpha "
                    + "\([(0, 0), (pixels.pixelsWide - 1, 0), (0, pixels.pixelsHigh - 1)].map { pixels.colorAt(x: $0.0, y: $0.1)!.alphaComponent })")
                check(max(pixels.pixelsWide, pixels.pixelsHigh) <= 256, "\(name) raster bounded to 256 pixels")
                check([(0, 0), (pixels.pixelsWide - 1, 0), (0, pixels.pixelsHigh - 1)]
                    .allSatisfy { pixels.colorAt(x: $0.0, y: $0.1)!.alphaComponent > 0.99 },
                    "\(name) blurred edges remain opaque")
                let hit = await SlotThumbnailAmbientRenderer.image(image, request: request)
                check(hit === output, "\(name) immutable request reuses cached raster")
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 240, height: 160),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let model = AmbientTestModel(content: content(orange), group: "orange")
        let host = NSHostingView(rootView: AmbientTestView(model: model))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        func capture(_ name: String) -> NSBitmapImageRep? {
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: report.deletingLastPathComponent()
                .appendingPathComponent(name + ".png"))
            return rep
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        if let rep = capture("native-dark-landscape") {
            let foreground = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)!.usingColorSpace(.deviceRGB)!
            let background = rep.colorAt(x: 8, y: 8)!.usingColorSpace(.deviceRGB)!
            check(foreground.redComponent > 0.9 && foreground.greenComponent > 0.3,
                  "Mounted foreground retains original orange pixels")
            check(background.redComponent > background.blueComponent + 0.1 && background.redComponent < 0.5,
                  "Mounted dark gap uses darkened same-image backdrop")
        } else { check(false, "Mounted dark capture exists") }
        model.light = true
        try? await Task.sleep(nanoseconds: 150_000_000)
        if let rep = capture("native-light-landscape") {
            let background = rep.colorAt(x: 8, y: 8)!.usingColorSpace(.deviceRGB)!
            check(background.redComponent > 0.7, "Light theme blends backdrop at low opacity")
        } else { check(false, "Mounted light capture exists") }
        model.light = false
        for i in 0..<12 {
            model.group = "rapid-\(i)"
            model.content = content(i.isMultiple(of: 2) ? orange : blue)
            await Task.yield()
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        if let rep = capture("native-rapid-switch") {
            let background = rep.colorAt(x: 8, y: 8)!.usingColorSpace(.deviceRGB)!
            let foreground = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)!.usingColorSpace(.deviceRGB)!
            check(background.blueComponent > background.redComponent + 0.1,
                  "Rapid reused-card switches show current blue backdrop")
            check(foreground.blueComponent > 0.8 && foreground.redComponent < 0.2,
                  "Rapid switches show current blue foreground")
        } else { check(false, "Mounted rapid-switch capture exists") }
        SlotThumbnailAmbientRenderer.clearCache()
        ThumbnailProvider.shared.clearCache()
        try? await Task.sleep(nanoseconds: 100_000_000)
        if let rep = capture("native-visible-cache-pressure") {
            check(rep.colorAt(x: 8, y: 8)!.usingColorSpace(.deviceRGB)!.blueComponent > 0.15,
                  "Visible backdrop survives cache pressure")
        }
        window.setContentSize(CGSize(width: 320, height: 140))
        await Task.yield()
        if let rep = capture("native-resize") {
            check(rep.colorAt(x: 8, y: 8)!.usingColorSpace(.deviceRGB)!.blueComponent > 0.15,
                  "Resize retains current-content backdrop during raster refresh")
        } else { check(false, "Mounted resize capture exists") }
        for i in 0..<68 {
            _ = await SlotThumbnailAmbientRenderer.image(orange, request: .init(contentKey: "pressure-\(i)",
                size: CGSize(width: 32, height: 24)))
        }
        check(SlotThumbnailAmbientRenderer.cachedCount <= 64, "Ambient cache holds at most 64 entries")
        check(SlotThumbnailAmbientRenderer.cachedCost < 64 * (256 * 256 * 4 + 512),
              "Ambient cache memory remains bounded")
        // Minimum shared data for actual old/new app comparisons. No formal data.
        for slot in 1...3 {
            let sample = root.appendingPathComponent("samples/\(slot).png")
            if let data = try? Data(contentsOf: sample) {
                var value = SlotContent()
                value.items = [[.init(type: "public.png", data: data)]]
                value.label = ["原图比例", "横向 16:9", "竖向 9:16"][slot - 1]
                check(SpecialSlotStorage.shared.set(slot, content: value, in: "default"),
                      "Isolated comparison sample \(slot) saved")
            }
        }
        var manual = SlotContent(text: "手动封面背景测试")
        manual.manualThumbnailId = "ambient-cover"
        manual.pendingManualThumbnailData = png(orange)
        check(SpecialSlotStorage.shared.set(4, content: manual, in: "default"), "Manual cover fixture saved")
        check(SpecialSlotStorage.shared.set(5, content: SlotContent(text: "文本槽位保持原样"), in: "default"),
              "Text fixture saved")
        let video = URL(fileURLWithPath: "/Users/bytedance/Library/Application Support/LarkShell/screenshot/20261123173737_rec_.mp4")
        var videoContent = SlotContent()
        videoContent.items = [[.init(type: "public.file-url", data: Data(video.absoluteString.utf8))]]
        videoContent.manageBodyFile(video)
        videoContent.label = "视频 · 静态海报背景"
        check(SpecialSlotStorage.shared.set(6, content: videoContent, in: "default"), "Isolated video fixture saved")
        let failureCount = checks.filter { $0["passed"] as? Bool != true }.count
        try? JSONSerialization.data(withJSONObject: ["checks": checks, "failed": failureCount,
            "count": checks.count], options: [.prettyPrinted, .sortedKeys]).write(to: report)
        window.orderOut(nil)
        exit(failureCount == 0 ? 0 : 1)
    }
}

@MainActor private final class AmbientTestModel: ObservableObject {
    @Published var content: SlotContent
    @Published var group: String
    @Published var light = false
    init(content: SlotContent, group: String) { self.content = content; self.group = group }
}

private struct AmbientTestView: View {
    @ObservedObject var model: AmbientTestModel
    var body: some View {
        SlotThumbnailView(content: model.content, specialSlotId: model.group, slot: 1)
            .background(model.light ? Color(white: 0.94) : Color(white: 0.12))
            .environment(\.colorScheme, model.light ? .light : .dark)
    }
}
#endif
