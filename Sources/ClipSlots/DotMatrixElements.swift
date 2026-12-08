import SwiftUI
import ClipSlotsKit

/// Small, monochrome display elements. Glyph paths are built once; the views
/// have no clock, animation, image decoding, or persistence of their own.
enum DotMatrixGlyph: String, CaseIterable {
    case upload, tray, document, search, status

    fileprivate var rows: [String] {
        switch self {
        case .upload:
            return [
                "0000001000000",
                "0000011100000",
                "0000101010000",
                "0001001001000",
                "0000001000000",
                "0000001000000",
                "0111001001110",
                "0100000000010",
                "0100000000010",
                "0100000000010",
                "0100000000010",
                "0011111111100",
                "0000000000000"
            ]
        case .tray:
            return [
                "0000000000000",
                "0001111111000",
                "0010000000100",
                "0010000000100",
                "0100000000010",
                "0100000000010",
                "1111000001111",
                "1000100010001",
                "1000011100001",
                "1000000000001",
                "1000000000001",
                "0111111111110",
                "0000000000000"
            ]
        case .document:
            return [
                "0011111100000",
                "0010000110000",
                "0010000101000",
                "0010000111100",
                "0010000000100",
                "0010000000100",
                "0010111100100",
                "0010000000100",
                "0010111100100",
                "0010000000100",
                "0010000000100",
                "0011111111100",
                "0000000000000"
            ]
        case .search:
            return [
                "0001111000000",
                "0010000100000",
                "0100000010000",
                "1000000001000",
                "1000000001000",
                "1000000001000",
                "0100000010000",
                "0010000100000",
                "0001111010000",
                "0000000001000",
                "0000000000100",
                "0000000000010",
                "0000000000001"
            ]
        case .status:
            return ["111", "111", "111"]
        }
    }
}

enum DotMatrixNumberWeight: Equatable {
    case regular, bold, heavy
}

private enum DotMatrixPaths {
    struct Glyph {
        let path: Path
        let columns: CGFloat
        let rows: CGFloat
    }

    static func make(_ bitmap: [String], dotDiameter: CGFloat = 0.66) -> Glyph {
        let columns = bitmap.map(\.count).max() ?? 0
        let inset = (1 - dotDiameter) / 2
        var path = Path()
        for (y, row) in bitmap.enumerated() {
            for (x, cell) in row.enumerated() where cell == "1" {
                path.addEllipse(in: CGRect(x: CGFloat(x) + inset, y: CGFloat(y) + inset,
                                           width: dotDiameter, height: dotDiameter))
            }
        }
        return Glyph(path: path, columns: CGFloat(columns), rows: CGFloat(bitmap.count))
    }

    static let icons = Dictionary(uniqueKeysWithValues: DotMatrixGlyph.allCases.map {
        ($0, make($0.rows))
    })
    private static let characterBitmaps: [Character: [String]] = [
        "0": ["01110", "10001", "10011", "10101", "11001", "10001", "01110"],
        "1": ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
        "2": ["01110", "10001", "00001", "00010", "00100", "01000", "11111"],
        "3": ["11110", "00001", "00001", "01110", "00001", "00001", "11110"],
        "4": ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
        "5": ["11111", "10000", "10000", "11110", "00001", "00001", "11110"],
        "6": ["01110", "10000", "10000", "11110", "10001", "10001", "01110"],
        "7": ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
        "8": ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
        "9": ["01110", "10001", "10001", "01111", "00001", "00001", "01110"],
        "/": ["001", "001", "001", "010", "100", "100", "100"],
        ":": ["0", "1", "1", "0", "1", "1", "0"],
        ".": ["0", "0", "0", "0", "0", "0", "1"],
        "-": ["000", "000", "000", "111", "000", "000", "000"]
    ]
    static let characters = characterBitmaps.mapValues { make($0) }
    // Keep each dot separate while adding about 70% more ink at the same size.
    static let boldCharacters = characterBitmaps.mapValues { make($0, dotDiameter: 0.86) }
    // More solid ink for monochrome slot numbers; circles still remain separate.
    static let heavyCharacters = characterBitmaps.mapValues { make($0, dotDiameter: 0.94) }
    static let characterGap: CGFloat = 1.5

    static func width(_ text: String) -> CGFloat {
        text.reduce(CGFloat.zero) { $0 + (characters[$1]?.columns ?? 0) }
            + CGFloat(max(0, text.count - 1)) * characterGap
    }
}

private struct DotMatrixIconShape: Shape {
    let glyph: DotMatrixGlyph
    func path(in rect: CGRect) -> Path {
        guard let cached = DotMatrixPaths.icons[glyph], cached.columns > 0, cached.rows > 0 else { return Path() }
        let scale = min(rect.width / cached.columns, rect.height / cached.rows)
        return cached.path.applying(CGAffineTransform(scaleX: scale, y: scale))
            .applying(CGAffineTransform(translationX: rect.midX - cached.columns * scale / 2,
                                      y: rect.midY - cached.rows * scale / 2))
    }
}

struct DotMatrixIcon: View {
    let glyph: DotMatrixGlyph
    var size: CGFloat = 28
    var body: some View {
        DotMatrixIconShape(glyph: glyph).fill()
            .frame(width: size, height: size)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct DotMatrixNumberShape: Shape {
    let value: String
    let weight: DotMatrixNumberWeight
    func path(in rect: CGRect) -> Path {
        let width = DotMatrixPaths.width(value)
        guard width > 0 else { return Path() }
        let scale = min(rect.width / width, rect.height / 7)
        var result = Path()
        var x: CGFloat = 0
        let glyphs: [Character: DotMatrixPaths.Glyph]
        switch weight {
        case .regular: glyphs = DotMatrixPaths.characters
        case .bold: glyphs = DotMatrixPaths.boldCharacters
        case .heavy: glyphs = DotMatrixPaths.heavyCharacters
        }
        for character in value {
            guard let cached = glyphs[character] else { continue }
            result.addPath(cached.path, transform: CGAffineTransform(translationX: x, y: 0))
            x += cached.columns + DotMatrixPaths.characterGap
        }
        return result.applying(CGAffineTransform(scaleX: scale, y: scale))
            .applying(CGAffineTransform(translationX: rect.midX - width * scale / 2,
                                      y: rect.midY - 7 * scale / 2))
    }
}

/// Preserve ordinary text for names and for numbers too small to resolve dots.
/// The accessibility value always remains text, independent of the drawing.
struct DotMatrixNumber: View {
    let value: String
    var height: CGFloat = 22
    var weight: DotMatrixNumberWeight = .regular
    private var supported: Bool {
        height >= (weight == .heavy ? 18 : 20) && !value.isEmpty && value.count <= 16
            && value.allSatisfy { DotMatrixPaths.characters[$0] != nil }
    }
    var body: some View {
        Group {
            if supported {
                DotMatrixNumberShape(value: value, weight: weight).fill()
                    .frame(width: DotMatrixPaths.width(value) * height / 7, height: height)
            } else {
                Text(verbatim: value).font(.system(size: min(height, 16),
                                                  weight: weight == .regular ? .semibold : .bold))
                    .monospacedDigit().lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: value))
        .allowsHitTesting(false)
    }
}

private struct DotMatrixDividerShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let count = max(0, Int((rect.width - 2) / 6) + 1)
        for index in 0..<count {
            path.addEllipse(in: CGRect(x: CGFloat(index) * 6 + 0.2,
                                      y: rect.midY - 0.8, width: 1.6, height: 1.6))
        }
        return path
    }
}

struct DotMatrixDivider: View {
    var body: some View {
        DotMatrixDividerShape().fill(.secondary.opacity(0.3))
            .frame(height: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Fits the existing group-tab row. Count only the configured, visible slots;
/// empty text documents and attachment-only slots use SlotContent.isEmpty.
struct SlotGroupDotUsageView: View {
    let used: Int
    let total: Int
    var body: some View {
        HStack(spacing: 7) {
            DotMatrixNumber(value: String(format: "%02d/%02d", used, total))
                .foregroundColor(.primary)
            AppLocalizedText("槽位").font(.system(size: 11)).foregroundColor(.secondary)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .localizedAccessibilityLabel("已使用 %ld / %ld 个槽位", used, total)
        .localizedHelp("当前槽位组已使用 %ld / %ld 个槽位", used, total)
        .accessibilityIdentifier("slot-group-dot-usage")
    }
}
