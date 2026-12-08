import AppKit
import SwiftUI
import ClipSlotsKit

@MainActor enum CanvasPileMotionAccessibility {
    static func shouldReduceMotion(_ system: Bool) -> Bool { system }
}

@MainActor final class PileRenderState: ObservableObject {
    @Published var frame = CGRect(x: 210, y: 150, width: 160, height: 90)
    @Published var expanded = false
    @Published var zoom: CGFloat = 1
    @Published var entryFrames: [String: CGRect] = [:]
    @Published var generation = 0
    let members: [CanvasNode] = (1...5).map {
        CanvasNode(pageId: "fixture", groupId: "fixture", slot: $0, kind: .image,
                   x: 0, y: 0, width: 160, height: 90)
    }
}

struct PileRenderFixture: View {
    @ObservedObject var state: PileRenderState
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.white
            Path { path in
                path.move(to: CGPoint(x: state.frame.maxX, y: state.frame.midY))
                path.addLine(to: CGPoint(x: state.frame.maxX + 45, y: state.frame.midY))
            }.stroke(Color.green, lineWidth: 4)
            CanvasPilePreview(members: state.members, memberCount: 16, worldSize: CGSize(width: 160, height: 90),
                screenFrame: state.frame, zoom: state.zoom, expanded: state.expanded, entryFrames: state.entryFrames,
                layoutScale: 1, cornerRadius: 8, ink: .white, fill: Color(red: 0, green: 0, blue: 1)) { member in
                Color(red: 1, green: 0, blue: 0).frame(width: member.width, height: member.height)
            }.id(state.generation)
        }.frame(width: 800, height: 600)
    }
}

@main enum PileRenderRegression {
    @MainActor static func main() {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let state = PileRenderState()
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.appearance = NSAppearance(named: .aqua)
        let window = NSWindow(contentRect: CGRect(x: 80, y: 80, width: 800, height: 600),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Pile rendering regression"
        let host = NSHostingView(rootView: PileRenderFixture(state: state))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        Task { @MainActor in
            var samples: [[String: Any]] = []
            func pause(_ seconds: Double) async {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
            @MainActor func capture(_ name: String, settled: Bool = false, checkPosition: Bool = true) {
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("No bitmap") }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try! bitmap.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent(name + ".png"))
                samples.append(["name": name, "frame": [state.frame.minX, state.frame.minY, state.frame.width, state.frame.height],
                    "expanded": state.expanded, "zoom": state.zoom, "settled": settled,
                    "checkPosition": checkPosition, "uptime": ProcessInfo.processInfo.systemUptime])
            }
            await pause(0.7)
            capture("initial", settled: true)
            for (index, point) in [
                CGPoint(x: 300, y: 190), CGPoint(x: 385, y: 210), CGPoint(x: 450, y: 180),
                CGPoint(x: 365, y: 160), CGPoint(x: 250, y: 220), CGPoint(x: 180, y: 170)
            ].enumerated() {
                state.frame.origin = point
                await pause(0.04)
                capture("drag-\(index)")
            }
            await pause(0.5)
            capture("release", settled: true)
            for (index, point) in [CGPoint(x: 270, y: 235), CGPoint(x: 190, y: 135)].enumerated() {
                // Inherited animations must also leave the whole pile synchronous.
                withAnimation(.easeInOut(duration: 0.34)) { state.frame.origin = point }
                await pause(0.04)
                capture("pan-\(index)")
            }
            for (index, zoom) in [CGFloat(0.55), 1.6, 0.9].enumerated() {
                state.zoom = zoom
                state.frame = CGRect(x: 250, y: 160, width: 160 * zoom, height: 90 * zoom)
                await pause(0.04)
                capture("zoom-\(index)")
            }
            state.zoom = 1
            state.frame = CGRect(x: 250, y: 160, width: 160, height: 90)
            await pause(0.5)
            state.expanded = true
            await pause(0.1)
            capture("hover-inflight", checkPosition: false)
            await pause(0.4)
            capture("hover-expanded", settled: true)
            // Drag starts during the close animation; local reflow may continue,
            // but the common translation cannot acquire its 340ms delay.
            state.expanded = false
            state.frame.origin = CGPoint(x: 350, y: 240)
            await pause(0.04)
            capture("hover-drag", checkPosition: false)
            await pause(0.5)
            capture("hover-release", settled: true)
            state.entryFrames = Dictionary(uniqueKeysWithValues: state.members.enumerated().map { index, member in
                (member.id, CGRect(x: 40 + CGFloat(index) * 95, y: 65, width: 160, height: 90))
            })
            state.generation += 1
            await pause(0.12)
            capture("entry-inflight", checkPosition: false)
            state.frame.origin = CGPoint(x: 200, y: 200)
            await pause(0.04)
            capture("entry-drag", checkPosition: false)
            await pause(0.7)
            capture("entry-settled", settled: true)
            try! JSONSerialization.data(withJSONObject: samples, options: [.prettyPrinted, .sortedKeys])
                .write(to: root.appendingPathComponent("samples.json"))
            window.close()
            app.terminate(nil)
        }
        app.run()
    }
}
