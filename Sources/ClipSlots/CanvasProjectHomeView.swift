import SwiftUI
import WebKit
import ImageIO
import AVFoundation
import UniformTypeIdentifiers
import CryptoKit
import ClipSlotsKit

/// System WebKit hosts the exact reference carousel/CSS/GLSL. Only project
/// persistence, thumbnails and application navigation cross this boundary.
struct CanvasProjectHomeView: View {
    @ObservedObject var canvas: CanvasStore
    @ObservedObject private var teams = WorkspaceTeamDirectory.shared
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    let onOpen: (String) -> Void
    let onCreate: (String) -> Void
    let onPrompt: (String, String) -> Void
    let onRename: (String, String) -> Void
    let onDelete: (CanvasProject) -> Void
    let onOpenLibrary: () -> Void
    let onOpenTemplates: () -> Void
    @State private var snapshot: CanvasHomeSnapshot?
    @State private var renderedTeam: String?
    @State private var homeReady = false
    @State private var homeError: String?
    @State private var loadID = UUID()

    private var projects: [CanvasProject] { canvas.projects(in: teams.activeID) }

    private var revision: String {
        "\(teams.activeID):\(canvas.slotRevision):" + projects.map { "\($0.id):\($0.name):\($0.updatedAt.timeIntervalSince1970)" }.joined(separator: "|")
    }

    var body: some View {
        Group {
            if canvas.allProjectsPresented {
                let visible = renderedTeam == teams.activeID ? snapshot : nil
                let covers = Dictionary(uniqueKeysWithValues: (visible?.projects ?? []).compactMap { value in
                    value.outputs.compactMap(\.ticket).first.flatMap { visible?.images[$0] }
                        .map { (value.project.id, $0) }
                })
                WorkspaceProjectDirectoryView(projects: projects.sorted {
                    ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id)
                }.map {
                    WorkspaceProjectTile(id: $0.id, name: $0.name, updatedAt: $0.updatedAt, cover: covers[$0.id])
                },
                    mode: .canvas, workspaceName: teams.activeTeam?.name, onOpen: onOpen,
                    onCreate: {
                        onCreate(CanvasProject.nextDefaultName(existing: projects.map(\.name)))
                    },
                    onRename: { tile in renameRequest = tile },
                    onDelete: canvas.projects.count > 1 ? { tile in
                        if let project = projects.first(where: { $0.id == tile.id }) {
                            onDelete(project)
                        }
                    } : nil)
            } else {
                horizon
            }
        }
        .sheet(item: $renameRequest) { tile in
            AppNamingSheet(request: .init(title: "重命名项目", placeholder: "输入新名称",
                initialValue: tile.name, icon: "folder") { onRename(tile.id, $0) },
                onClose: { renameRequest = nil })
        }
        .task(id: revision) {
            let input = canvas.projectHomeInput()
            let projects = projects
            let team = teams.activeID
            let next = await Task.detached(priority: .userInitiated) {
                CanvasHomeSnapshot.load(projects: projects, root: input.root, documents: input.documents)
            }.value
            guard !Task.isCancelled else { return }
            snapshot = next
            renderedTeam = team
        }
    }

    @State private var renameRequest: WorkspaceProjectTile?

    private var horizon: some View {
        CanvasHomeWebView(snapshot: (renderedTeam == teams.activeID ? snapshot : nil) ?? .metadata(projects),
                          activeID: canvas.activeProjectId, light: colorScheme == .light,
                          language: AppInterfaceLanguage.resolve(languageRaw),
                          onReadiness: { result in
                              switch result {
                              case .success: homeReady = true; homeError = nil
                              case .failure: homeReady = false; homeError = "项目选择页未能加载，请重试。"
                              }
                          }) { action, id, name, _ in
            switch action {
            case "open": onOpen(id)
            case "create": onCreate(name)
            case "prompt": onPrompt(id, name)
            case "rename": onRename(id, name)
            case "delete":
                if let project = projects.first(where: { $0.id == id }) { onDelete(project) }
            case "library": onOpenLibrary()
            case "templates": onOpenTemplates()
            default: break
            }
        }
        .id(loadID)
        .onAppear { homeReady = false }
        .allowsHitTesting(homeReady)
        .accessibilityHidden(!homeReady)
        .overlay {
            if !homeReady {
                ZStack {
                    (colorScheme == .light ? Color.white : Color.black)
                    if let homeError {
                        VStack(spacing: 14) {
                            AppLocalizedText(homeError)
                            Button(localized: "重新加载") {
                                self.homeError = nil
                                loadID = UUID()
                            }
                        }
                    } else {
                        WorkspaceLoadingPlaceholder()
                    }
                }
                .accessibilityIdentifier("canvas-project-home-loading")
            }
        }
        .accessibilityIdentifier("canvas-project-home")
    }
}

struct CanvasHomeSnapshot {
    struct Media {
        var id: String
        var aspect: Double
        var type: String
        var text: String
        var ticket: String?
        var playbackTicket: String?
        var was: String?
        var json: [String: Any] {
            var value: [String: Any] = ["id": id, "aspect": aspect, "type": type, "text": text]
            if let ticket {
                let image = "clipslots-home://media/\(ticket)"
                value[type == "video" ? "poster" : "src"] = image
            }
            if let was { value["was"] = was }
            return value
        }
        func json(videoBaseURL: URL?) -> [String: Any] {
            var value = json
            if let playbackTicket, let videoBaseURL {
                value["src"] = videoBaseURL.appendingPathComponent("video/\(playbackTicket)").absoluteString
            }
            return value
        }
    }
    struct Project {
        var project: CanvasProject
        var outputs: [Media]
        var suggestion: String = ""
        var json: [String: Any] {
            // One native project is one canvas, hence one folder sheet.
            let sheets: [[String: Any]] = [outputs.first?.ticket.map { ["image": "clipslots-home://media/\($0)"] } ?? [:]]
            return ["id": project.id, "name": project.name,
                    "updatedAt": project.updatedAt.timeIntervalSince1970 * 1000,
                    "sheets": sheets.isEmpty ? [[:]] : sheets, "outputs": outputs.map(\.json),
                    "suggestion": suggestion]
        }
        func json(videoBaseURL: URL?) -> [String: Any] {
            var value = json
            value["outputs"] = outputs.map { $0.json(videoBaseURL: videoBaseURL) }
            return value
        }
    }
    var identity = UUID()
    var projects: [Project]
    var images: [String: Data] = [:]
    var videos: [String: URL] = [:]

    static func metadata(_ projects: [CanvasProject]) -> Self {
        .init(identity: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
              projects: projects.map { .init(project: $0, outputs: []) })
    }

    /// Previewing never adopts a project or rewrites its canvas document.
    /// Pending/current documents take precedence over the last disk snapshot.
    static func load(projects: [CanvasProject], root: URL, documents: [String: CanvasDocument]) -> Self {
        var result = Self(projects: [])
        let privateSlots = SpecialSlotStorage(baseDirectory: root.appendingPathComponent("canvas/private_slots"), role: .canvasPrivate)
        let groups = SpecialSlotStorage(baseDirectory: root.appendingPathComponent("special_slots"), role: .main)
        let slots = SlotStorage(slotsDir: root.appendingPathComponent("slots"))
        var bytes = 0
        for project in projects {
            if Task.isCancelled { break }
            let url = root.appendingPathComponent("canvas/projects/\(project.id)/canvas.json")
            let document = documents[project.id] ?? (try? Data(contentsOf: url))
                .flatMap { try? JSONDecoder().decode(CanvasDocument.self, from: $0) }
            let nodes = document?.nodes ?? []
            func savedPromptBody(_ node: CanvasNode) -> String {
                let group = node.groupId
                let content: SlotContent
                if group == SpecialSlotStorage.unfiledGroupId || group.hasPrefix(SpecialSlotStorage.canvasGroupPrefix) {
                    guard group == project.privateGroupId else { return "" }
                    content = privateSlots.get(node.slot, in: group)
                } else if group == "default" || group.isEmpty {
                    content = slots.get(node.slot)
                } else {
                    content = groups.get(node.slot, in: group)
                }
                return (content.plainText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let outbound = Set((document?.edges ?? []).map(\.fromNodeId))
            let spatial = nodes.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x > $1.x }
            let ordered = spatial.filter { !outbound.contains($0.id) } + spatial.filter { outbound.contains($0.id) }
            var candidates: [(CanvasNode, Media)] = []
            for node in ordered {
                if Task.isCancelled { break }
                let rendered = candidates.filter { $0.1.ticket != nil || $0.1.playbackTicket != nil }
                // Decode at most four selected outputs. A source is considered
                // only if the graph has no usable terminal media.
                if rendered.count >= 4 || (outbound.contains(node.id) && rendered.contains { !outbound.contains($0.0.id) }) { break }
                let isPrivate = node.groupId == SpecialSlotStorage.unfiledGroupId || node.groupId.hasPrefix(SpecialSlotStorage.canvasGroupPrefix)
                let content: SlotContent
                let cover: URL?
                if isPrivate {
                    content = privateSlots.get(node.slot, in: node.groupId)
                    cover = privateSlots.manualThumbnailURL(node.slot, in: node.groupId)
                } else if node.groupId.isEmpty || node.groupId == "default" {
                    content = slots.get(node.slot); cover = slots.manualThumbnailURL(slot: node.slot)
                } else {
                    content = groups.get(node.slot, in: node.groupId)
                    cover = groups.manualThumbnailURL(node.slot, in: node.groupId)
                }
                let primary = CanvasMediaPick.primary(node: node, attachments: content.attachments)
                let playable = primary?.canvasIsVideoLike == true ? primary?.canvasPlaybackURL : nil
                var image = (!node.kind.isMediaNode || primary != nil) ? cover.flatMap { thumbnail(url: $0) } : nil
                if image == nil {
                    let attachments = primary.map { [$0] } ?? (node.kind.isMediaNode ? [] : content.attachments)
                    for attachment in attachments {
                        if attachment.canvasIsVideoLike, let url = attachment.canvasPlaybackURL {
                            image = videoThumbnail(url: url)
                        } else if let url = attachment.canvasLocalURL {
                            image = thumbnail(url: url)
                        } else if let data = attachment.data { image = thumbnail(data: data) }
                        if image != nil { break }
                    }
                }
                if image == nil && !node.kind.isMediaNode {
                    for item in content.items.flatMap({ $0 }) where SlotContent.imagePasteboardTypes.contains(item.type) {
                        image = thumbnail(data: item.data)
                        if image != nil { break }
                    }
                }
                var media = Media(id: node.id, aspect: Double(max(1, node.width) / max(1, node.height)),
                                  type: playable != nil ? "video" : node.kind.rawValue,
                                  text: node.kind.isMediaNode ? "" : String((content.plainText ?? "").prefix(160)))
                if let (data, aspect) = image, bytes + data.count <= 48 * 1024 * 1024 {
                    let ticket = stableTicket(data)
                    if result.images[ticket] == nil { result.images[ticket] = data; bytes += data.count }
                    media.ticket = ticket; media.aspect = aspect; media.text = ""
                }
                if let playable {
                    let ticket = stableTicket(Data("\(node.id)|\(primary?.canvasSourceVersion ?? playable.path)".utf8))
                    result.videos[ticket] = playable
                    media.playbackTicket = ticket
                    media.text = ""
                    if image == nil, let primary, let size = CanvasMediaProbe.facts(for: primary).pixelSize,
                       abs(size.height) > 0 {
                        media.aspect = Double(abs(size.width) / abs(size.height))
                    }
                } else if node.kind.isMediaNode && media.ticket == nil {
                    media.type = "pending"; media.was = node.kind.rawValue
                }
                candidates.append((node, media))
            }
            let media = candidates.filter { $0.1.ticket != nil || $0.1.playbackTicket != nil }
            let terminal = media.filter { !outbound.contains($0.0.id) }
            var chosen = terminal.isEmpty ? media : terminal
            if chosen.isEmpty { chosen = candidates.filter { $0.1.type == "pending" } }
            if chosen.isEmpty { chosen = Array(candidates.filter { !$0.1.text.isEmpty }.prefix(1)) }
            let outputs = chosen.prefix(4).map(\.1)
            // Images/videos use their slot's body. textGenerationPrompt is an
            // instruction for text optimization, not the media prompt.
            let recentPrompt = nodes.filter { ($0.kind == .image || $0.kind == .video) && !$0.isMediaSource }
                .sorted { $0.updatedAt > $1.updatedAt }.prefix(6).lazy
                .map(savedPromptBody).first { !$0.isEmpty } ?? ""
            result.projects.append(.init(project: project, outputs: outputs,
                suggestion: String(recentPrompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600))))
        }
        let selected = Set(result.projects.flatMap(\.outputs).compactMap(\.playbackTicket))
        result.videos = result.videos.filter { selected.contains($0.key) }
        let posters = Set(result.projects.flatMap(\.outputs).compactMap(\.ticket))
        result.images = result.images.filter { posters.contains($0.key) }
        return result
    }

    private static func thumbnail(url: URL) -> (Data, Double)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return thumbnail(source: source)
    }
    /// Keep unaffected players mounted when an unrelated project refreshes.
    /// Tickets change when the poster bytes or original video version changes.
    private static func stableTicket(_ data: Data) -> String {
        var bytes = Array(SHA256.hash(data: data).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15])).uuidString
    }
    private static func thumbnail(data: Data) -> (Data, Double)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(source: source)
    }
    private static func thumbnail(source: CGImageSource) -> (Data, Double)? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640, kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) else { return nil }
        return encode(image)
    }
    private static func videoThumbnail(url: URL) -> (Data, Double)? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        guard let image = try? generator.copyCGImage(at: .zero, actualTime: nil) else { return nil }
        return encode(image)
    }
    private static func encode(_ image: CGImage) -> (Data, Double)? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return (data as Data, Double(image.width) / Double(image.height))
    }
}

final class CanvasHomeSchemeHandler: NSObject, WKURLSchemeHandler {
    var images: [String: Data] = [:]
    private let directory: URL
    private static let files: Set<String> = ["index.html", "shell.css", "reference-base.css", "reference-intent.css",
        "adapter.js", "reference-core.js", "home.js", "horizon.js", "horizon-turn.js",
        "Geist-Variable.ttf", "motion-default.webp", "motion-still.webp", "poster-canvas.png", "grain.svg"]

    init(directory: URL) { self.directory = directory }
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { task.didFailWithError(URLError(.badURL)); return }
        let name = String(url.path.dropFirst())
        let data: Data?
        let mime: String
        if url.host == "media", UUID(uuidString: name) != nil {
            data = images[name]; mime = "image/jpeg"
        } else if url.host == "app", Self.files.contains(name) {
            data = try? Data(contentsOf: directory.appendingPathComponent(name))
            switch (name as NSString).pathExtension {
            case "html": mime = "text/html"
            case "css": mime = "text/css"
            case "js": mime = "text/javascript"
            case "ttf": mime = "font/ttf"
            case "webp": mime = "image/webp"
            case "png": mime = "image/png"
            case "svg": mime = "image/svg+xml"
            default: mime = "application/octet-stream"
            }
        } else { data = nil; mime = "application/octet-stream" }
        guard let data else { task.didFailWithError(URLError(.resourceUnavailable)); return }
        task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: mime.hasPrefix("text/") ? "utf-8" : nil))
        task.didReceive(data); task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

struct CanvasHomeWebView: NSViewRepresentable {
    let snapshot: CanvasHomeSnapshot
    let activeID: String
    let light: Bool
    var language: AppInterfaceLanguage = .current()
    var onReadiness: (Result<Void, Error>) -> Void = { _ in }
    let onAction: (String, String, String, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.add(context.coordinator, name: "projectHome")
        if let directory = CanvasProjectHomeResources.directory {
            let handler = CanvasHomeSchemeHandler(directory: directory)
            configuration.setURLSchemeHandler(handler, forURLScheme: "clipslots-home")
            context.coordinator.handler = handler
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = view
        view.load(URLRequest(url: URL(string: "clipslots-home://app/index.html")!))
        context.coordinator.startDeadline()
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update()
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.evaluateJavaScript("window.projectHome?.dispose()")
        view.configuration.userContentController.removeScriptMessageHandler(forName: "projectHome")
        view.stopLoading(); view.navigationDelegate = nil
        coordinator.webView = nil; coordinator.handler?.images = [:]
        coordinator.invalidate()
        coordinator.videoServer.stop()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: CanvasHomeWebView
        weak var webView: WKWebView?
        var handler: CanvasHomeSchemeHandler?
        var ready = false
        let videoServer = CanvasHomeVideoServer()
        private var videoBaseURL: URL?
        private var identity: UUID?
        private var signature = ""
        private var lastLight: Bool?
        private var lastLanguage: AppInterfaceLanguage?
        private var renderTicket = UUID()
        private var deadline: DispatchWorkItem?
        private(set) var displayed = false
        init(_ parent: CanvasHomeWebView) {
            self.parent = parent
            super.init()
            videoServer.onReady = { [weak self] url in
                guard let self else { return }
                self.videoBaseURL = url
                self.identity = nil
                self.update()
            }
            videoServer.start()
        }
        deinit { videoServer.stop() }
        func startDeadline() {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.webView != nil, !self.displayed else { return }
                self.fail(URLError(.timedOut))
            }
            deadline = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
        }
        func invalidate() {
            deadline?.cancel(); deadline = nil
            renderTicket = UUID()
        }
        private func fail(_ error: Error) {
            invalidate()
            parent.onReadiness(.failure(error))
        }
        func update() {
            guard ready, let webView else { return }
            let next = parent.activeID + ":" + parent.snapshot.projects.map { "\($0.project.id):\($0.project.name)" }.joined(separator: "|")
            guard identity != parent.snapshot.identity || signature != next || lastLight != parent.light || lastLanguage != parent.language else { return }
            let onlyTheme = identity == parent.snapshot.identity && signature == next
            identity = parent.snapshot.identity; signature = next; lastLight = parent.light; lastLanguage = parent.language
            handler?.images = parent.snapshot.images
            videoServer.replace(parent.snapshot.videos)
            if onlyTheme {
                webView.callAsyncJavaScript("window.projectHome.setTheme(light); window.projectHome.setLanguage(language)",
                    arguments: ["light": parent.light, "language": parent.language.rawValue], in: nil, in: .page) { _ in }
            } else {
                let state: [String: Any] = [
                    "projects": parent.snapshot.projects.map { $0.json(videoBaseURL: videoBaseURL) }, "activeID": parent.activeID,
                    "revision": parent.snapshot.identity.uuidString,
                    "defaultName": CanvasProject.nextDefaultName(existing: parent.snapshot.projects.map(\.project.name)),
                    "light": parent.light, "language": parent.language.rawValue
                ]
                let ticket = UUID()
                renderTicket = ticket
                webView.callAsyncJavaScript("""
                    window.projectHome.setState(state);
                    await document.fonts.ready;
                    // WebKit suspends animation frames in an occluded window.
                    // Its hydrated DOM and font layout can still be prepared.
                    await new Promise(resolve => {
                        let first, second, finished = false;
                        const done = () => {
                            if (finished) return;
                            finished = true;
                            cancelAnimationFrame(first); cancelAnimationFrame(second);
                            document.removeEventListener("visibilitychange", changed);
                            resolve();
                        };
                        const changed = () => { if (document.hidden) done(); };
                        document.addEventListener("visibilitychange", changed);
                        if (document.hidden) done();
                        else first = requestAnimationFrame(() => second = requestAnimationFrame(done));
                    });
                    const home = window.projectHome.inspect();
                    if (!home.current || !home.cells?.length || !home.monitor?.width)
                        throw new Error("Project home has not completed layout");
                    return true;
                    """, arguments: ["state": state], in: nil, in: .page) { [weak self] result in
                    guard let self, self.webView != nil, self.renderTicket == ticket else { return }
                    switch result {
                    case .success:
                        self.deadline?.cancel(); self.deadline = nil
                        if !self.displayed {
                            self.displayed = true
                            self.parent.onReadiness(.success(()))
                        }
                    case .failure(let error): self.fail(error)
                    }
                }
            }
        }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.scheme == "clipslots-home",
                  message.frameInfo.request.url?.host == "app", let body = message.body as? [String: Any],
                  let action = body["action"] as? String else { return }
            if action == "ready" { ready = true; update(); return }
            let id = body["id"] as? String ?? ""
            let name = (body["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if ["open", "rename", "delete"].contains(action) || (action == "prompt" && !id.isEmpty),
               !parent.snapshot.projects.contains(where: { $0.project.id == id }) { return }
            if ["create", "rename"].contains(action), name.isEmpty || name.count > 100 { return }
            if action == "prompt", name.isEmpty || name.utf8.count > 12_000 { return }
            guard ["open", "create", "prompt", "rename", "delete", "library", "templates"].contains(action) else { return }
            parent.onAction(action, id, name, body["light"] as? Bool ?? false)
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(navigationAction.request.url?.absoluteString == "clipslots-home://app/index.html" ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail(URLError(.cannotLoadFromNetwork)) }
    }
}
