import SwiftUI
import ClipSlotsKit

/// Independent of the theme and of shortcut numbering.
enum SlotNumberStyle: String, CaseIterable, Identifiable {
    case classic, dotMatrix

    static let preferenceKey = "slotNumberStyle"
    static let defaultStyle = Self.dotMatrix
    var id: String { rawValue }
    var title: String { self == .classic ? "原版" : "点阵" }

    static func resolve(_ rawValue: String?) -> Self {
        Self(rawValue: rawValue ?? "") ?? defaultStyle
    }
}

enum SlotNumberPalette {
    static let monochrome = Color(NSColor(name: nil, dynamicProvider: { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white : .black
    }))
}

/// Settings previews and live cards share the same artwork and fixed footprint.
struct SlotNumberBadge: View {
    let slot: Int
    let style: SlotNumberStyle
    private var accent: Color { AppTheme.slotAccent(slot) }

    var body: some View {
        Group {
            switch style {
            case .classic:
                Text(verbatim: String(format: "%02d", slot))
                    .font(Font(SlotTypography.numberFont))
                    .foregroundColor(accent)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(accent.opacity(0.14)))
                    .overlay(Circle().strokeBorder(accent.opacity(0.34), lineWidth: 1))
            case .dotMatrix:
                DotMatrixNumber(value: String(format: "%02d", slot), height: 18, weight: .heavy)
                    .foregroundColor(SlotNumberPalette.monochrome)
            }
        }
        .frame(width: 38, height: 30, alignment: .leading)
        .modifier(StaticSlotDrawing(eligible: true))
        .accessibilityElement(children: .ignore)
        .localizedAccessibilityLabel("槽位 %ld", slot)
        .accessibilityIdentifier("slot-number-\(style.rawValue)-\(slot)")
    }
}
