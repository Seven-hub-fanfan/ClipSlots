import Foundation

public enum CanvasFilmTool: String, Codable, CaseIterable, Identifiable, Sendable {
    case style, palette, composition, rhythm, camera

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .style: return "风格"
        case .palette: return "配色"
        case .composition: return "构图"
        case .rhythm: return "节奏"
        case .camera: return "相机"
        }
    }
}

public struct CanvasFilmLine: Codable, Equatable, Sendable {
    public var x1, y1, x2, y2: Double

    public init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
        self.x1 = x1; self.y1 = y1; self.x2 = x2; self.y2 = y2
    }

    public var isValid: Bool { [x1, y1, x2, y2].allSatisfy { (0...1).contains($0) } }
}

/// A portable snapshot of a selected preset. Library edits and removals do not
/// change projects that already selected the preset.
public struct CanvasFilmPreset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var tool: CanvasFilmTool
    public var name: String
    public var direction: String
    public var englishDirection: String?
    public var cover: String?
    public var preview: String?
    public var colors: [String]?
    public var lines: [CanvasFilmLine]?
    public var isCustom: Bool?

    public init(id: String, tool: CanvasFilmTool, name: String, direction: String,
                englishDirection: String? = nil, cover: String? = nil, preview: String? = nil,
                colors: [String]? = nil, lines: [CanvasFilmLine]? = nil, isCustom: Bool? = nil) {
        self.id = id; self.tool = tool; self.name = name; self.direction = direction
        self.englishDirection = englishDirection; self.cover = cover; self.preview = preview
        self.colors = colors; self.lines = lines; self.isCustom = isCustom
    }

    public var isValid: Bool {
        guard tool != .camera, !id.isEmpty, id.utf8.count <= 160,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 100,
              direction.count <= 2000, (englishDirection?.count ?? 0) <= 2000,
              (lines?.count ?? 0) <= 64, lines?.allSatisfy(\.isValid) != false else { return false }
        if tool == .palette {
            guard let colors, (1...12).contains(colors.count),
                  colors.allSatisfy({ hex in
                      let bytes = hex.utf8
                      return bytes.count == 7 && bytes.first == 35 && bytes.dropFirst().allSatisfy {
                          (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
                      }
                  })
            else { return false }
        }
        return true
    }

    fileprivate func requestDirection(chinese: Bool) -> String {
        if tool == .palette, let colors {
            let rest = colors.dropFirst().joined(separator: ", ")
            return chinese
                ? "\(name)：主色 \(colors[0])" + (rest.isEmpty ? "" : "，辅色 \(rest)")
                : "Use \(colors[0]) as the dominant color" + (rest.isEmpty ? "" : " with accents \(rest)")
        }
        let content = chinese ? direction : englishDirection ?? direction
        return content.isEmpty ? name : content
    }
}

public struct CanvasFilmDirection: Codable, Equatable, Sendable {
    private var values: [String: CanvasFilmPreset] = [:]

    public init() {}
    public var isEmpty: Bool { CanvasFilmTool.allCases.allSatisfy { self[$0] == nil } }

    public subscript(_ tool: CanvasFilmTool) -> CanvasFilmPreset? {
        get {
            guard let preset = values[tool.rawValue], preset.tool == tool, preset.isValid else { return nil }
            return preset
        }
        set {
            guard tool != .camera else { return }
            if let newValue, newValue.tool == tool, newValue.isValid { values[tool.rawValue] = newValue }
            else if newValue == nil { values.removeValue(forKey: tool.rawValue) }
        }
    }

    public func applying(to text: String, video: Bool) -> String {
        let tools: [CanvasFilmTool] = video ? [.style, .palette, .composition, .rhythm] : [.style, .palette, .composition]
        let chinese = text.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
        let directives = tools.compactMap { tool -> String? in
            guard let preset = self[tool] else { return nil }
            let prefix: String
            if chinese { prefix = tool.title }
            else {
                switch tool {
                case .style: prefix = "Visual style"
                case .palette: prefix = "Color palette"
                case .composition: prefix = "Framing"
                case .rhythm: prefix = "Editing rhythm"
                case .camera: return nil
                }
            }
            return prefix + (chinese ? "：" : ": ") + preset.requestDirection(chinese: chinese)
        }
        guard !directives.isEmpty else { return text }
        let suffix = directives.joined(separator: chinese ? "；" : "; ") + (chinese ? "。" : ".")
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? suffix : text + "\n\n" + suffix
    }
}
