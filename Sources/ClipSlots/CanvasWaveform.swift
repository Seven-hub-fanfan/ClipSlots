import SwiftUI

/// Shared by the active audio card and editor.
struct CanvasWaveform: View {
    let values: [Float]
    var progress: Double = 0
    var body: some View {
        Canvas { context, size in
            guard !values.isEmpty else { return }
            let width = size.width / CGFloat(values.count)
            for index in values.indices {
                let height = max(2, CGFloat(values[index]) * size.height)
                let rect = CGRect(x: CGFloat(index) * width, y: (size.height - height) / 2,
                                  width: max(1, width * 0.55), height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1),
                    with: .color(Double(index) / Double(values.count) < progress
                        ? CanvasSkin.nodeAccent(.audio) : CanvasSkin.secondaryInk.opacity(0.6)))
            }
        }
    }
}
