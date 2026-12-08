import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ClipSlotsKit

enum CanvasGroupTemplateRequest {
    case create(name: String, summary: String, tags: [String], cover: Data?)
    case update(WorkflowSkillStore.Entry)

    var isUpdate: Bool { if case .update = self { return true }; return false }
}

struct CanvasGroupTemplatePopover: View {
    private enum Mode { case create, update }
    let root: URL
    let defaultCover: SlotContent.SlotAttachment?
    let onClose: () -> Void
    let save: (CanvasGroupTemplateRequest) async throws -> Void
    @State private var mode: Mode
    @State private var name: String
    @State private var notes = ""
    @State private var tags: [String] = []
    @State private var tag = ""
    @State private var cover: Data?
    @State private var pickingCover = false
    @State private var coverReady: Bool
    @State private var entries: [WorkflowSkillStore.Entry] = []
    @State private var selectedID: UUID?
    @State private var saving = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    init(root: URL, groupName: String, linkedID: UUID?, defaultCover: SlotContent.SlotAttachment?,
         onClose: @escaping () -> Void, save: @escaping (CanvasGroupTemplateRequest) async throws -> Void) {
        self.root = root; self.defaultCover = defaultCover; self.onClose = onClose; self.save = save
        _mode = State(initialValue: linkedID == nil ? .create : .update)
        _name = State(initialValue: String(groupName.prefix(60)))
        _coverReady = State(initialValue: defaultCover == nil)
        _selectedID = State(initialValue: linkedID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 2) {
                tab(.create, "新建工作流")
                tab(.update, "更新工作流")
            }.padding(3).background(LibraryAppearance.segment, in: RoundedRectangle(cornerRadius: 9))
            if mode == .create { createFields } else { updateList }
            if let error {
                Text(verbatim: error).font(.system(size: 11)).foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(localized: "取消", action: onClose).buttonStyle(AppControlButtonStyle()).disabled(saving)
                Button(localized: saving ? "正在保存…" : mode == .create ? "保存工作流" : "更新工作流") { submit() }
                    .buttonStyle(AppControlButtonStyle(role: .primary))
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("canvas-template-confirm-save")
            }
        }
        .padding(13).frame(width: 332)
        .background(LibraryAppearance.surface)
        .task {
            async let saved = Task.detached(priority: .utility) {
                WorkflowSkillStore(root: root).list().sorted { $0.savedAt > $1.savedAt }
            }.value
            if mode == .create { nameFocused = true }
            if let defaultCover {
                let data = await templateCoverJPEG(defaultCover)
                if !coverReady { cover = data; coverReady = true }
            }
            let list = await saved
            guard !Task.isCancelled else { return }
            entries = list
        }
    }

    private func tab(_ value: Mode, _ title: String) -> some View {
        Button { mode = value; error = nil } label: {
            AppLocalizedText(title).font(.system(size: 12, weight: .medium))
                .frame(maxWidth: .infinity).frame(height: 25).contentShape(Rectangle())
        }.buttonStyle(WorkspaceAssetChromeButtonStyle(radius: 6, selected: mode == value))
            .accessibilityAddTraits(mode == value ? .isSelected : [])
            .accessibilityIdentifier(value == .create ? "canvas-template-mode-create" : "canvas-template-mode-update")
            .disabled(saving)
    }

    private var createFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 9) {
                Button { chooseCover() } label: {
                    CanvasTemplateCoverFace(bytes: cover, corner: 7)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "photo.badge.plus").font(.system(size: 11))
                                .padding(4).background(LibraryAppearance.surface, in: RoundedRectangle(cornerRadius: 4))
                                .padding(3)
                        }
                        .frame(width: 84, height: 67).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .localizedAccessibilityLabel("更换工作流封面").localizedHelp("更换工作流封面")
                    .accessibilityIdentifier("canvas-template-cover")
                    .disabled(pickingCover || saving)
                VStack(spacing: 5) {
                    TextField(localized: "工作流名称", text: $name).textFieldStyle(.plain)
                        .font(.system(size: 13, weight: .medium)).padding(6)
                        .background(LibraryAppearance.field, in: RoundedRectangle(cornerRadius: 6))
                        .focused($nameFocused).accessibilityIdentifier("canvas-template-name")
                        .onChange(of: name) { if $0.count > 60 { name = String($0.prefix(60)) } }
                    TextField(localized: "用途或说明（可选）", text: $notes, axis: .vertical).lineLimit(2...2)
                        .textFieldStyle(.plain).font(.system(size: 11)).padding(6)
                        .background(LibraryAppearance.field, in: RoundedRectangle(cornerRadius: 6))
                        .onChange(of: notes) { if $0.count > 500 { notes = String($0.prefix(500)) } }
                }
            }
            if !tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(tags, id: \.self) { value in
                            Button { tags.removeAll { $0 == value } } label: {
                                HStack(spacing: 4) {
                                    Text(verbatim: value).lineLimit(1)
                                    Image(systemName: "xmark").font(.system(size: 7))
                                }.font(.system(size: 10)).padding(.horizontal, 6).frame(height: 20)
                            }.buttonStyle(WorkspaceAssetChromeButtonStyle(radius: 999, selected: true))
                        }
                    }
                }
            }
            if tags.count < 5 {
                HStack {
                    TextField(localized: "添加标签，按回车", text: $tag).textFieldStyle(.plain).font(.system(size: 11))
                        .onSubmit(addTag)
                    Text("\(tags.count)/5").font(.system(size: 10)).foregroundStyle(LibraryAppearance.secondary)
                }.padding(.horizontal, 7).frame(height: 25)
                    .background(LibraryAppearance.field, in: RoundedRectangle(cornerRadius: 6))
            }
        }.disabled(saving)
    }

    private var updateList: some View {
        Group {
            if entries.isEmpty {
                AppLocalizedText("还没有可更新的工作流").font(.system(size: 12))
                    .foregroundStyle(LibraryAppearance.secondary)
                    .frame(maxWidth: .infinity).frame(height: 95)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(entries) { entry in
                            Button { selectedID = entry.id } label: {
                                HStack(spacing: 7) {
                                    CanvasTemplateCover(root: root, entry: entry).frame(width: 35, height: 26)
                                    Text(verbatim: entry.name).font(.system(size: 12)).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if selectedID == entry.id { Image(systemName: "checkmark").font(.system(size: 10)) }
                                }.padding(.horizontal, 6).frame(height: 33).contentShape(Rectangle())
                            }.buttonStyle(WorkspaceAssetChromeButtonStyle(selected: selectedID == entry.id))
                                .accessibilityAddTraits(selectedID == entry.id ? .isSelected : [])
                                .accessibilityIdentifier("canvas-template-update-item")
                        }
                    }
                }.frame(height: min(154, CGFloat(entries.count * 36)))
            }
        }.disabled(saving)
    }

    private var canSubmit: Bool {
        !saving && (mode == .update ? entries.contains(where: { $0.id == selectedID })
            : !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && coverReady && !pickingCover)
    }
    private func addTag() {
        let value = String(tag.trimmingCharacters(in: .whitespacesAndNewlines).prefix(15))
        if !value.isEmpty && !tags.contains(value) && tags.count < 5 { tags.append(value) }
        tag = ""
    }
    private func submit() {
        guard canSubmit else { return }
        let request: CanvasGroupTemplateRequest
        if mode == .create {
            addTag()
            request = .create(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                              summary: notes.trimmingCharacters(in: .whitespacesAndNewlines), tags: tags, cover: cover)
        } else if let entry = entries.first(where: { $0.id == selectedID }) { request = .update(entry) }
        else { return }
        saving = true; error = nil
        Task {
            defer { saving = false }
            do { try await save(request); onClose() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func chooseCover() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .movie]
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            pickingCover = true
            let attachment = SlotContent.SlotAttachment(name: url.lastPathComponent,
                type: UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true ? .image : .file,
                path: url.path)
            Task {
                defer { pickingCover = false }
                if let selected = await templateCoverJPEG(attachment) { cover = selected; coverReady = true; error = nil }
                else { error = AppInterfaceStrings.text("无法读取工作流封面", language: AppInterfaceLanguage.current()) }
            }
        }
    }
}

private func templateCoverJPEG(_ attachment: SlotContent.SlotAttachment) async -> Data? {
    guard let image = await CanvasAttachmentThumbnails.load(attachment, maxPixel: 480),
          let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    return NSBitmapImageRep(cgImage: pixels).representation(using: .jpeg, properties: [.compressionFactor: 0.76])
}

struct CanvasTemplateCover: View {
    let root: URL
    let entry: WorkflowSkillStore.Entry
    @State private var bytes: Data?
    var body: some View {
        CanvasTemplateCoverFace(bytes: bytes, corner: 8)
            .task(id: entry.digests["cover.jpg"]) {
                bytes = nil
                guard entry.digests["cover.jpg"] != nil else { return }
                let result = await Task.detached(priority: .utility) { WorkflowSkillStore(root: root).coverData(entry) }.value
                if !Task.isCancelled { bytes = result }
            }
    }
}

private struct CanvasTemplateCoverFace: View {
    let bytes: Data?
    let corner: CGFloat
    var body: some View {
        Rectangle().fill(LibraryAppearance.empty)
            .overlay {
                if let bytes, let image = NSImage(data: bytes) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "square.on.square.intersection.dashed")
                        .font(.system(size: 18, weight: .light)).foregroundStyle(LibraryAppearance.secondary)
                }
            }.clipShape(RoundedRectangle(cornerRadius: corner))
    }
}
