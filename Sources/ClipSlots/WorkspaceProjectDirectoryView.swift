import AppKit
import SwiftUI
import ClipSlotsKit

struct WorkspaceProjectTile: Identifiable {
    let id: String
    let name: String
    let updatedAt: Date?
    let cover: Data?
}

/// Layout measurements match the installed reference's desktop project grid.
/// Cards are actual projects in the active space, using their own previews.
struct WorkspaceProjectDirectoryView: View {
    let projects: [WorkspaceProjectTile]
    let mode: WorkspaceMode
    let workspaceName: String?
    var loading = false
    var failure: String?
    let onOpen: (String) -> Void
    let onCreate: () -> Void
    var onRename: ((WorkspaceProjectTile) -> Void)?
    var onDelete: ((WorkspaceProjectTile) -> Void)?

    var body: some View {
        GeometryReader { proxy in
            let width = min(proxy.size.width, 1500)
            let columns = max(1, Int((width - 48 + 20) / 220))
            VStack(spacing: 0) {
                HStack(spacing: 16) {
                    if let workspaceName {
                        AppLocalizedText("%@的项目", workspaceName).lineLimit(1)
                    } else {
                        AppLocalizedText("个人项目")
                    }
                    Spacer(minLength: 0)
                    Button(action: onCreate) {
                        Label(localized: mode == .canvas ? "新建画布" : "新建世界", systemImage: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .foregroundStyle(WorkspaceSidebarStyle.background)
                            .background(WorkspaceSidebarStyle.foreground, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("workspace-project-directory-create")
                }
                .font(.system(size: 18, weight: .semibold))
                .frame(height: 48)
                .padding(.horizontal, 24)
                if loading && projects.isEmpty {
                    ProgressView().controlSize(.small).frame(maxHeight: .infinity)
                } else if projects.isEmpty {
                    AppLocalizedText(failure ?? "还没有项目")
                        .font(.system(size: 13))
                        .foregroundStyle(WorkspaceSidebarStyle.secondary)
                        .frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 20,
                                                                       alignment: .top), count: columns),
                                      alignment: .leading, spacing: 24) {
                                ForEach(projects) { project in
                                    projectButton(project)
                                }
                            }
                            .padding(.horizontal, 24)
                            .padding(.vertical, 16)
                        }
                        .background(ScrollTrackAutoFade(initiallyHidden: true).frame(width: 0, height: 0))
                    }
                }
                if let failure, !projects.isEmpty {
                    AppLocalizedText(failure).font(.system(size: 12)).foregroundStyle(.red).padding(8)
                }
            }
            .padding(.top, 16)
            .frame(width: width, height: proxy.size.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(CanvasSkin.tone(0xffffff, 0x151515))
        .foregroundStyle(WorkspaceSidebarStyle.foreground)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace-project-directory-\(mode.rawValue)")
    }

    @ViewBuilder private func projectButton(_ tile: WorkspaceProjectTile) -> some View {
        let button = Button { onOpen(tile.id) } label: {
            WorkspaceProjectTileLabel(tile: tile, mode: mode)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tile.name)
        .accessibilityIdentifier("workspace-project-tile-\(tile.id)")
        if onRename != nil || onDelete != nil {
            button.contextMenu {
                if let onRename { Button(localized: "重命名") { onRename(tile) } }
                if let onDelete { Button(localized: "删除项目", role: .destructive) { onDelete(tile) } }
            }
        } else { button }
    }
}

private struct WorkspaceProjectTileLabel: View {
    let tile: WorkspaceProjectTile
    let mode: WorkspaceMode
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let dates: [RelativeDateTimeFormatter] = ["zh_CN", "en"].map { identifier in
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: identifier)
        return formatter
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear.aspectRatio(4.0 / 3, contentMode: .fit)
                .overlay {
                    GeometryReader { proxy in
                        if let cover = tile.cover, let image = NSImage(data: cover) {
                            Image(nsImage: image)
                                .resizable().scaledToFill()
                                .frame(width: proxy.size.width, height: proxy.size.height)
                                .scaleEffect(hovered && !reduceMotion ? 1.02 : 1)
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: hovered)
                        } else {
                            ZStack {
                                CanvasSkin.tone(0xe9e9e9, 0x292929)
                                if mode == .canvas {
                                    ProjectTileCanvasGlyph().stroke(lineWidth: 1.25).frame(width: 56, height: 35)
                                } else {
                                    Image(systemName: "cube.transparent").font(.system(size: 26, weight: .light))
                                }
                            }
                            .foregroundStyle(CanvasSkin.tone(0x999999, 0x858585))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .padding(.bottom, 6)
            Text(verbatim: tile.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
            if let updatedAt = tile.updatedAt {
                AppLocalizedText { language in
                    let now = Date()
                    // RelativeDateTimeFormatter rounds to zero for just-created
                    // projects, which can read as "0 seconds from now".
                    if now.timeIntervalSince(updatedAt) < 60 {
                        return language == .english ? "Edited just now" : "刚刚编辑"
                    }
                    let date = Self.dates[language == .english ? 1 : 0]
                        .localizedString(for: updatedAt, relativeTo: now)
                    return AppInterfaceStrings.format("编辑于 %@", language: language, arguments: [date])
                }
                .font(.system(size: 12))
                .foregroundStyle(WorkspaceSidebarStyle.secondary)
                .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .help(tile.name)
    }
}

private struct ProjectTileCanvasGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let x = rect.width / 64, y = rect.height / 40
        var path = Path(roundedRect: CGRect(x: 2.5*x, y: 5.5*y, width: 22*x, height: 15*y), cornerRadius: 4*x)
        path.addPath(Path(roundedRect: CGRect(x: 39.5*x, y: 19.5*y, width: 22*x, height: 15*y), cornerRadius: 4*x))
        path.move(to: CGPoint(x: 24.5*x, y: 13*y))
        path.addCurve(to: CGPoint(x: 39.5*x, y: 27*y),
                      control1: CGPoint(x: 32.5*x, y: 13*y), control2: CGPoint(x: 31.5*x, y: 27*y))
        return path
    }
}
