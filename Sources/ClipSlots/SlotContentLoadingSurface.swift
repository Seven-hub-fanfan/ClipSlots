import AppKit
import Combine
import QuartzCore
import SwiftUI

/// A permanently mounted native skeleton. Its compositor animation continues
/// while SwiftUI hydrates the next group's cards; chrome remains interactive.
struct SlotContentLoadingSurface: NSViewRepresentable {
    let ui: TransientUIStore
    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.bind(ui)
        return view
    }
    func updateNSView(_ view: Host, context: Context) {}
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.stop() }

    final class Host: NSView {
        private let shapes = CAShapeLayer()
        private let shimmer = CAGradientLayer()
        private let shimmerMask = CAShapeLayer()
        private var subscriptions = Set<AnyCancellable>()
        private var work: DispatchWorkItem?
        private var ticket = UUID()
        private var visible = false
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            isHidden = true
            setAccessibilityElement(false)
            identifier = NSUserInterfaceItemIdentifier("slot-content-loading-skeleton")
            layer?.addSublayer(shapes)
            shimmer.startPoint = CGPoint(x: 0, y: 0.5)
            shimmer.endPoint = CGPoint(x: 1, y: 0.5)
            shimmer.mask = shimmerMask
            layer?.addSublayer(shimmer)
            updateAppearance()
        }
        required init?(coder: NSCoder) { nil }

        func bind(_ ui: TransientUIStore) {
            ui.navigationGate.$isPending.combineLatest(ui.groupTransition.$isSwitching)
                .map { $0.0 || $0.1 }.removeDuplicates()
                .sink { [weak self] loading in self?.setLoading(loading) }
                .store(in: &subscriptions)
        }

        func setLoading(_ loading: Bool) {
            work?.cancel()
            ticket = UUID()
            let current = ticket
            if loading {
                if visible { return }
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.ticket == current else { return }
                    self.visible = true
                    self.isHidden = false
                    self.layer?.removeAnimation(forKey: "fade")
                    self.layer?.opacity = 1
                    self.needsLayout = true
                    self.layoutSubtreeIfNeeded()
                }
                self.work = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
            } else if visible {
                visible = false
                CATransaction.begin(); CATransaction.setDisableActions(true)
                layer?.opacity = 0
                CATransaction.commit()
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1; fade.toValue = 0; fade.duration = 0.09
                layer?.add(fade, forKey: "fade")
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.ticket == current, !self.visible else { return }
                    self.isHidden = true
                    self.shimmer.removeAllAnimations()
                }
                self.work = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.10, execute: work)
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateAppearance()
        }
        private func updateAppearance() {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            CATransaction.begin(); CATransaction.setDisableActions(true)
            layer?.backgroundColor = NSColor(AppTheme.windowBackground).cgColor
            shapes.fillColor = NSColor(white: dark ? 0.19 : 0.88, alpha: 1).cgColor
            shimmer.colors = [NSColor.clear.cgColor, NSColor(white: 1, alpha: dark ? 0.10 : 0.55).cgColor,
                              NSColor.clear.cgColor]
            CATransaction.commit()
        }

        override func layout() {
            super.layout()
            guard bounds.width > 0, bounds.height > 0 else { return }
            let padding: CGFloat = AppTheme.pagePadding
            let columns = ContentView.columnCount(for: bounds.width)
            let gap: CGFloat = ContentView.gridColumnSpacing
            let width = max(1, (bounds.width - padding * 2 - CGFloat(columns - 1) * gap) / CGFloat(columns))
            let path = CGMutablePath()
            for row in 0..<max(2, Int(ceil(bounds.height / 258))) {
                for column in 0..<columns {
                    let x = padding + CGFloat(column) * (width + gap)
                    let y = padding + CGFloat(row) * 258
                    for rect in [
                        CGRect(x: x + 14, y: y + 8, width: width * 0.48, height: 12),
                        CGRect(x: x + 14, y: y + 39, width: max(1, width - 28), height: 124),
                        CGRect(x: x + 14, y: y + 180, width: width * 0.64, height: 9),
                        CGRect(x: x + 14, y: y + 201, width: width * 0.38, height: 9),
                        CGRect(x: x + 14, y: y + 226, width: max(1, width - 28), height: 16),
                    ] { path.addRoundedRect(in: rect, cornerWidth: 4, cornerHeight: 4) }
                }
            }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            shapes.frame = bounds; shapes.path = path
            shimmer.frame = bounds; shimmerMask.frame = bounds; shimmerMask.path = path
            shimmerMask.fillColor = NSColor.white.cgColor
            CATransaction.commit()
            shimmer.removeAnimation(forKey: "sweep")
            if visible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let sweep = CABasicAnimation(keyPath: "locations")
                sweep.fromValue = [-1.0, -0.5, 0.0]
                sweep.toValue = [1.0, 1.5, 2.0]
                sweep.duration = 1.1; sweep.repeatCount = .infinity
                shimmer.add(sweep, forKey: "sweep")
            }
        }
        func stop() {
            work?.cancel(); subscriptions.removeAll()
            shimmer.removeAllAnimations(); layer?.removeAllAnimations()
            isHidden = true
        }
    }
}
