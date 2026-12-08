import SwiftUI
import WebKit
import ClipSlotsKit

/// TapNow desktop-contracts exports header height 38. The original desktop
/// navigation host is 28px tall and vertically centered in that header.
enum CinemapDesktopChrome {
    static let headerHeight: CGFloat = 38
    static let navigationHeight: CGFloat = 28
    static let navigationTopInset = (headerHeight - navigationHeight) / 2
    static let brandWidth: CGFloat = 182
    // sidebar-width-CZJwnPCv.js: desktop default 264, clamped to 200...420.
    static let sidebarWidth: CGFloat = 264
}

struct CinemapWorkspaceView: View {
    @ObservedObject var owner: CinemapWorkspaceOwner
    let root: URL
    @Environment(\.colorScheme) private var scheme
    @AppStorage(AppInterfaceLanguage.preferenceKey) private var languageRaw = AppInterfaceLanguage.chinese.rawValue
    var body: some View {
        CinemapWebHost(owner: owner, root: root, dark: scheme == .dark, language: AppInterfaceLanguage.resolve(languageRaw))
            .allowsHitTesting(owner.homeReady)
            .accessibilityHidden(!owner.homeReady)
            .overlay {
                if !owner.homeReady {
                    ZStack {
                        AppTheme.canvasSurface
                        if let error = owner.loadFailure {
                            Text(error).foregroundStyle(.secondary)
                        } else {
                            WorkspaceLoadingPlaceholder()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: WorkspaceStageMetrics.radius, style: .continuous))
                    .allowsHitTesting(false)
                }
            }
            .accessibilityIdentifier("cinemap-workspace")
            .overlay(alignment: .topTrailing) {
                if let message = owner.credentialMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            if owner.credentialNeedsAuthorization {
                                Button(action: owner.authorizeModel) {
                                    Text(owner.authorizingModel ? "等待系统授权…" : "授权访问模型密钥")
                                }
                                .disabled(owner.authorizingModel)
                            }
                            Spacer()
                            Button("关闭", action: owner.dismissCredentialMessage)
                        }
                    }
                    .padding(12)
                    .frame(width: 320)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.top, 42)
                    .padding(.trailing, 16)
                }
            }
            .onAppear { owner.setActive(true) }
            .onDisappear { owner.setActive(false) }
    }
}

private struct CinemapWebHost: NSViewRepresentable {
    let owner: CinemapWorkspaceOwner
    let root: URL
    let dark: Bool
    let language: AppInterfaceLanguage
    func makeNSView(context: Context) -> WKWebView {
        owner.setLanguage(language)
        let view = owner.mount(root: root, dark: dark)
        // WebKit owns a remote layer tree. Round that live surface in place so
        // the outer SwiftUI stage doesn't need to composite the 3D client.
        view.wantsLayer = true
        view.layer?.cornerCurve = .continuous
        view.layer?.cornerRadius = WorkspaceStageMetrics.radius
        view.layer?.masksToBounds = true
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) { owner.setTheme(dark); owner.setLanguage(language) }
}

/// Owns the original client and its loopback filesystem host for one window.
/// No template generator, styling or editor state machine is reimplemented here.
final class CinemapWorkspaceOwner: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private let processPool = WKProcessPool()
    private let websiteDataStore = WKWebsiteDataStore.nonPersistent()
    // Lightweight persistent chrome must not share the 3D client's content
    // process, otherwise its click handlers and original fluid motion stall.
    private let chromeProcessPool = WKProcessPool()
    private let chromeDataStore = WKWebsiteDataStore.nonPersistent()
    private var webView: WKWebView?
    private var previewWorkshop: CinemapPreviewWorkshop?
    private var voiceBridge: CinemapVoiceBridge?
    private var server: Process?
    private var output: Pipe?
    private var modelInput: Pipe?
    private var modelBridge: CinemapModelBridge?
    private var origin: URL?
    private var dark = false
    private var language = AppInterfaceLanguage.current()
    private var languageObserver: NSObjectProtocol?
    private var active = false
    private var ready = false
    @Published private(set) var homeReady = false
    @Published private(set) var allProjectsPresented = false
    @Published private(set) var projectDirectoryRevision = 0
    @Published private(set) var loadFailure: String?
    @Published private(set) var credentialMessage: String?
    @Published private(set) var credentialNeedsAuthorization = false
    @Published private(set) var authorizingModel = false
    private var credentialTask: Task<Void, Never>?
    private var readinessTimeout: DispatchWorkItem?
    private var termination: NSObjectProtocol?
    private var navigationWeb: WKWebView?
    private var sidebarWeb: WKWebView?
    #if DEBUG
    var regressionContentWebView: WKWebView? { webView }
    var regressionSidebarWebView: WKWebView? { sidebarWeb }
    var regressionSidebarReady: Bool { sidebarReady }
    #endif
    private var sidebarReady = false
    private var pendingProjectActions: [[String: Any]] = []
    private var pendingLibraryScene: String?
    private var sidebarTeamID = WorkspaceTeamDirectory.personalID
    private var lastSidebarPayload: Data?
    @Published var sidebarCollapsed = UserDefaults.standard.bool(forKey: "clipflow.projectSidebar.collapsed") {
        didSet {
            UserDefaults.standard.set(sidebarCollapsed, forKey: "clipflow.projectSidebar.collapsed")
            updateSidebar()
        }
    }
    @Published var sidebarWidth: CGFloat = {
        let width = UserDefaults.standard.double(forKey: "clipflow.projectSidebar.width")
        return width > 0 ? min(420, max(200, width)) : CinemapDesktopChrome.sidebarWidth
    }() {
        didSet { UserDefaults.standard.set(Double(sidebarWidth), forKey: "clipflow.projectSidebar.width") }
    }
    private var sidebarMode: WorkspaceMode = .cinemap
    private var sidebarAssetEntry = ""
    private var canvasNavigation: [String: Any] = ["home": true]
    private var canvasProjects: [[String: Any]] = []
    private weak var sidebarCanvas: CanvasStore?
    private var canvasSidebarAction: ((String, String, String) -> Void)?
    private var projectNavigation: [String: Any] = ["home": true]
    var onSavedAsset: ((URL) -> Void)?
    var onAssetCatalogueChanged: (() -> Void)?
    private var navigationReady = false
    private var lastNavigationPayload: Data?
    private var navigationMode: WorkspaceMode = .canvas
    private var navigationRequest: ((WorkspaceMode) -> Void)?
    private var navigationMotionRevision = -1
    private var navigationMotionDeadline: TimeInterval = 0
    private var navigationRequestRevision = 0
    var currentNavigationRequestRevision: Int { navigationRequestRevision }
    private var downloadDestinations: [ObjectIdentifier: (temporary: URL, destination: URL)] = [:]
    private var cancelledDownloads: Set<ObjectIdentifier> = []
    #if DEBUG || CINEMAP_INSPECTION
    private var regressionRoot: URL?
    private(set) var regressionConfirmations: [String] = []
    var regressionHostEvidence: [String: Any] {
        ["bundle": Bundle.main.bundleURL.path,
         "node": server?.executableURL?.path ?? "",
         "resources": CinemapResources.directory?.path ?? "",
         "running": server?.isRunning == true,
         "projectNavigation": projectNavigation,
         "active": active, "readinessTimeoutScheduled": readinessTimeout != nil]
    }
    #endif

    deinit {
        if let languageObserver { NotificationCenter.default.removeObserver(languageObserver) }
        modelBridge?.cancelAll()
        credentialTask?.cancel()
        readinessTimeout?.cancel()
        output?.fileHandleForReading.readabilityHandler = nil
        if let termination { NotificationCenter.default.removeObserver(termination) }
        if server?.isRunning == true { server?.terminate() }
    }

    override init() {
        super.init()
        // Shared chrome and a parked Cinemap client also receive live changes.
        languageObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
            object: nil, queue: .main) { [weak self] _ in self?.setLanguage(.current()) }
    }

    func mount(root: URL, dark: Bool) -> WKWebView {
        if let webView { setTheme(dark); return webView }
        let web = makeWebView()
        webView = web
        startServer(root: root, dark: dark)
        if let origin { web.load(URLRequest(url: homeURL(origin))) }
        return web
    }

    @MainActor
    private func libraryOrigin(root: URL) async throws -> URL {
        startServer(root: root, dark: dark)
        for _ in 0..<200 {
            if origin != nil || loadFailure != nil || server?.isRunning != true { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard let origin else {
            throw ModelWorkspaceError.invalid(loadFailure ?? "Cinemap 本机资源服务尚未就绪。")
        }
        return origin
    }

    @MainActor
    func createLibraryScene(starter: String, name: String, seed: Int = 1, root: URL) async throws {
        let origin = try await libraryOrigin(root: root)
        var request = URLRequest(url: origin.appendingPathComponent("api/scenes"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "action": "create", "starter": starter, "name": name,
            "data": ["app": "whitebox-workshop", "pending": true, "starter": starter, "seed": seed]
        ])
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              let id = response.value(forHTTPHeaderField: "X-ClipSlots-Scene-ID"), UUID(uuidString: id) != nil
        else { throw ModelWorkspaceError.invalid("Cinemap 未能导入该场景。") }
        openLibraryScene(id)
        onAssetCatalogueChanged?()
    }

    func directoryProjects(root: URL, workspaceID: String) async throws -> [WorkspaceProjectTile] {
        struct Row: Decodable {
            let id: String
            let name: String
            let updated_at: String?
            let workspace_id: String?
            let thumbnail: String?
        }
        struct Page: Decodable { let data: [Row]; let total: Int }
        let origin = try await libraryOrigin(root: root)
        let worker = Task.detached(priority: .userInitiated) {
            var projects: [WorkspaceProjectTile] = []
            var offset = 0
            var seen = Set<String>()
            let precise = ISO8601DateFormatter()
            precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let plain = ISO8601DateFormatter()
            while true {
                try Task.checkCancellation()
                let url = URL(string: "/api/scenes?offset=\(offset)", relativeTo: origin)!.absoluteURL
                let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8))
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw ModelWorkspaceError.invalid("项目列表读取失败，请重试。")
                }
                let page = try JSONDecoder().decode(Page.self, from: data)
                for row in page.data where UUID(uuidString: row.id) != nil
                    && (row.workspace_id ?? "personal") == workspaceID && seen.insert(row.id).inserted {
                    let cover = row.thumbnail.flatMap { value -> Data? in
                        guard value.utf8.count < 3_000_000, let split = value.firstIndex(of: ","),
                              ["data:image/png;base64", "data:image/jpeg;base64", "data:image/webp;base64"]
                                .contains(String(value[..<split])) else { return nil }
                        return Data(base64Encoded: String(value[value.index(after: split)...]))
                    }
                    projects.append(.init(id: row.id, name: row.name, updatedAt: row.updated_at.flatMap {
                        precise.date(from: $0) ?? plain.date(from: $0)
                    }, cover: cover))
                }
                offset += page.data.count
                if page.data.isEmpty || offset >= page.total { return projects }
            }
        }
        return try await withTaskCancellationHandler(operation: { try await worker.value },
                                                      onCancel: { worker.cancel() })
    }

    func openLibraryScene(_ id: String) {
        guard UUID(uuidString: id) != nil else { return }
        allProjectsPresented = false
        updateSidebar()
        pendingLibraryScene = id
        openPendingLibraryScene()
    }

    @MainActor
    func assetCatalogue(root: URL) async throws -> [WorkspaceAssets.Item] {
        struct Row: Decodable {
            let id: String
            let name: String
            let name_zh: String?
            let starter: String?
        }
        struct Page: Decodable { let data: [Row]; let total: Int }
        struct Model: Decodable { let id: String; let preset: String; let relative: String }
        let origin = try await libraryOrigin(root: root)
        let preferredLanguage = AppInterfaceLanguage.current()
        let resources = CinemapResources.directory
        return try await Task.detached(priority: .userInitiated) {
            func get(_ route: String) async throws -> Data {
                guard let url = URL(string: route, relativeTo: origin)?.absoluteURL else {
                    throw ModelWorkspaceError.invalid("Cinemap 素材地址无效")
                }
                let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8))
                guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                    throw ModelWorkspaceError.invalid("无法读取 Cinemap 本机素材")
                }
                return data
            }
            let decoder = JSONDecoder()
            let templates = try await decoder.decode([Row].self, from: get("/api/templates"))
            var scenes: [Row] = []
            while true {
                let page = try await decoder.decode(Page.self, from: get("/api/scenes?offset=\(scenes.count)"))
                scenes.append(contentsOf: page.data)
                if page.data.isEmpty || scenes.count >= page.total { break }
            }
            var seenScenes = Set<String>()
            var result = scenes.filter { UUID(uuidString: $0.id) != nil && seenScenes.insert($0.id).inserted }.map {
                WorkspaceAssets.Item(id: $0.id, title: $0.name, category: .scenes)
            }
            for row in templates where !row.id.isEmpty && row.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) }) {
                let cover = resources?.appendingPathComponent("www/template-covers/\(row.id).webp")
                let available = cover.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                result.append(.init(id: "template:\(row.id)", title: preferredLanguage == .english ? row.name : row.name_zh ?? row.name,
                                    category: .templates, cover: available, starter: row.starter ?? row.id))
            }
            if let resources, let data = try? Data(contentsOf: resources.appendingPathComponent("local-models.json")),
               let models = try? decoder.decode([Model].self, from: data) {
                for model in models where model.relative.hasPrefix("kit-files/") && !model.relative.contains("..") {
                    let file = resources.appendingPathComponent("www/\(model.relative)")
                    if FileManager.default.fileExists(atPath: file.path) {
                        result.append(.init(id: "model:\(model.id)", title: model.preset, category: .model, file: file))
                    }
                }
            }
            return result
        }.value
    }

    private func openPendingLibraryScene() {
        guard active, homeReady, let id = pendingLibraryScene else { return }
        pendingLibraryScene = nil
        send("navigate", ["kind": "project", "id": id])
    }

    func mountSidebar(root: URL, dark: Bool) -> WKWebView {
        setTheme(dark)
        if let sidebarWeb { updateSidebar(); return sidebarWeb }
        let web = makeWebView(chrome: true)
        sidebarWeb = web
        startServer(root: root, dark: dark)
        if let origin { web.load(URLRequest(url: origin.appendingPathComponent("_host/navigation/sidebar.html"))) }
        return web
    }

    func configureSidebar(mode: WorkspaceMode, canvas: CanvasStore, assets: WorkspaceAssets? = nil,
                          teamID: String = WorkspaceTeamDirectory.personalID,
                          onAction: @escaping (String, String, String) -> Void) {
        sidebarMode = mode
        sidebarTeamID = teamID
        sidebarAssetEntry = canvas.isLibraryExpanded
            ? (assets?.source == .canvas && assets?.canvasTab == .templates ? "templates" : "assets") : ""
        canvasNavigation = ["home": canvas.projectHomePresented, "id": canvas.activeProjectId,
                            "all": canvas.projectHomePresented && canvas.allProjectsPresented]
        canvasProjects = canvas.projects(in: teamID).map {
            ["id": $0.id, "name": $0.name, "updatedAt": $0.updatedAt.timeIntervalSince1970 * 1000]
        }
        canvasSidebarAction = onAction
        sidebarCanvas = canvas
        updateSidebar()
    }

    private func updateSidebar() {
        guard sidebarReady,
              let data = try? JSONSerialization.data(withJSONObject: [
                "dark": dark, "active": active, "project": projectNavigation.merging(["all": allProjectsPresented]) { _, new in new },
                "mode": sidebarMode.rawValue, "canvasProject": canvasNavigation,
                "teamID": sidebarTeamID,
                "canvasProjects": canvasProjects, "collapsed": sidebarCollapsed,
                "assetEntry": sidebarAssetEntry,
                "language": AppInterfaceLanguage.current().rawValue
              ], options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        guard data != lastSidebarPayload else { return }
        lastSidebarPayload = data
        sidebarWeb?.evaluateJavaScript("window.ClipSlotsCinemapSidebar?.update(\(json));", completionHandler: nil)
    }

    func switchTeam() {
        pendingLibraryScene = nil
        pendingProjectActions.removeAll()
        projectDirectoryRevision &+= 1
        if homeReady {
            send("navigate", ["kind": "home"])
            send("refreshProjectList", [:])
        }
        onAssetCatalogueChanged?()
    }

    func mountNavigation(root: URL, dark: Bool, mode: WorkspaceMode,
                         request: @escaping (WorkspaceMode) -> Void) -> WKWebView {
        navigationRequest = request
        navigationMode = mode
        setTheme(dark)
        if let navigationWeb { updateNavigation(); return navigationWeb }
        let web = makeWebView(chrome: true)
        navigationWeb = web
        startServer(root: root, dark: dark)
        // Showing navigation must not also cold-start the heavy 3D client.
        // Cinemap mounts and then parks its own client on first entry.
        if let origin { web.load(URLRequest(url: origin.appendingPathComponent("_host/navigation/index.html"))) }
        return web
    }

    func updateNavigation(mode: WorkspaceMode, dark: Bool, revision: Int,
                          request: @escaping (WorkspaceMode) -> Void) {
        // A queued SwiftUI update can still describe the previously committed
        // page after a newer web click. Its captured revision must not acquire
        // the new request's acknowledgement number.
        if revision >= navigationRequestRevision { navigationMode = mode }
        navigationRequest = request
        setTheme(dark)
        updateNavigation()
    }
    /// WebKit reports the original mask's terminal frame. Keep native page
    /// construction out of that animation's presentation interval. The bounded
    /// fallback also permits navigation when WebKit is suspended/terminated.
    @MainActor
    func waitForNavigationMotion() async {
        while !Task.isCancelled && ProcessInfo.processInfo.systemUptime < navigationMotionDeadline {
            await CanvasDisplayClock.shared.nextFrame()
        }
    }
    private func updateNavigation() {
        guard navigationReady,
              let data = try? JSONSerialization.data(withJSONObject: [
                "mode": navigationMode.rawValue, "dark": dark,
                "revision": navigationRequestRevision,
                "labels": Dictionary(uniqueKeysWithValues: WorkspaceMode.editorModes.map {
                    ($0.rawValue, AppInterfaceStrings.text($0.title))
                }),
                "hints": Dictionary(uniqueKeysWithValues: WorkspaceMode.editorModes.map {
                    ($0.rawValue, AppInterfaceStrings.text($0.helpTitle))
                })
              ], options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return }
        guard data != lastNavigationPayload else { return }
        lastNavigationPayload = data
        navigationWeb?.evaluateJavaScript("window.ClipSlotsCinemapNavigation?.update(\(json));", completionHandler: nil)
    }
    private func homeURL(_ origin: URL) -> URL {
        URL(string: "/?embed=tapnow&home=horizon&lang=\(language == .english ? "en" : "zh")&embed_contract=1.1&sw=off&theme=\(dark ? "dark" : "light")",
            relativeTo: origin)!.absoluteURL
    }
    private func makeWebView(chrome: Bool = false) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.processPool = chrome ? chromeProcessPool : processPool
        configuration.websiteDataStore = chrome ? chromeDataStore : websiteDataStore
        configuration.userContentController.add(CinemapMessageProxy(self), name: "cinemap")
        // The original Horizon turntable uses a muted inline video when its
        // renderer supports it. Starting that preview isn't an editor gesture.
        if !chrome {
            configuration.userContentController.addUserScript(WKUserScript(source: """
                window.addEventListener('click', event => {
                    if (event.defaultPrevented || !event.composedPath().some(node => node.matches?.('#assetsLink'))) return;
                    event.preventDefault();
                    event.stopImmediatePropagation();
                    window.webkit.messageHandlers.cinemap.postMessage({action: 'openSharedAssets'});
                }, true);
                """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            configuration.mediaTypesRequiringUserActionForPlayback = []
            configuration.userContentController.addScriptMessageHandler(CinemapPreviewMessageProxy(self),
                                                                         contentWorld: .page, name: "cinemapPreview")
            configuration.userContentController.addScriptMessageHandler(CinemapVoiceMessageProxy(self),
                                                                         contentWorld: .page, name: "cinemapVoice")
        }
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        return web
    }
    private func startServer(root: URL, dark: Bool) {
        guard server == nil else { return }
        self.dark = dark
        #if DEBUG || CINEMAP_INSPECTION
        regressionRoot = root
        #endif
        guard let resources = CinemapResources.directory else {
            loadFailure = "缺少 Cinemap 原版客户端资源。"
            webView?.loadHTMLString("<p>缺少 Cinemap 原版客户端资源。</p>", baseURL: nil)
            return
        }
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/cinemap-node").path,
            "/opt/homebrew/bin/node", "/usr/local/bin/node",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("bin/node-v22/bin/node").path
        ]
        guard let node = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            loadFailure = "Cinemap 本机宿主需要 Node.js 22 或更高版本。"
            webView?.loadHTMLString("<p>Cinemap 原版客户端的本机宿主需要 Node.js 22 或更高版本。</p>", baseURL: nil)
            return
        }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: node)
        var environment = ProcessInfo.processInfo.environment
        if environment["CLIPSLOTS_PREVIEW_ENCODER"] == nil,
           let executable = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("clipflow-cli"),
           FileManager.default.isExecutableFile(atPath: executable.path) {
            environment["CLIPSLOTS_PREVIEW_ENCODER"] = executable.path
        }
        process.environment = environment
        process.arguments = [
            resources.appendingPathComponent("server.mjs").path,
            "--data", root.appendingPathComponent("cinemap-original", isDirectory: true).path,
            "--workspaces", root.appendingPathComponent("workspace-teams.json").path,
            "--theme", dark ? "dark" : "light", "--native-model-bridge"
        ]
        let input = Pipe()
        process.standardInput = input
        modelInput = input
        modelBridge = CinemapModelBridge(root: root) { [weak self] message in
            guard let self, !self.authorizingModel else { return }
            self.credentialMessage = message
            self.credentialNeedsAuthorization = message != nil
        }
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        if ProcessInfo.processInfo.environment["CLIPSLOTS_CINEMAP_REGRESSION"] == "1" {
            let logURL = root.appendingPathComponent("original-host.log")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            if let handle = try? FileHandle(forWritingTo: logURL) { process.standardError = handle }
        }
        output = pipe
        server = process
        termination = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak process] _ in
            if process?.isRunning == true { process?.terminate() }
        }
        var bytes = Data()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let part = handle.availableData
            guard !part.isEmpty else { handle.readabilityHandler = nil; return }
            bytes.append(part)
            guard bytes.count <= 2 * 1024 * 1024 else { handle.readabilityHandler = nil; return }
            while let end = bytes.firstIndex(of: 10) {
                let line = Data(bytes.prefix(upTo: end))
                bytes.removeSubrange(...end)
                guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                DispatchQueue.main.async {
                    guard let owner = self else { return }
                    if let request = record["modelRequest"] as? [String: Any] {
                        owner.modelBridge?.receive(request) { [weak owner] data in
                            guard owner?.server?.isRunning == true else { return }
                            try? owner?.modelInput?.fileHandleForWriting.write(contentsOf: data)
                        }
                    } else if let value = record["url"] as? String,
                              let url = URL(string: value), url.scheme == "http",
                              url.host == "127.0.0.1", let port = url.port, owner.origin == nil {
                        owner.origin = URL(string: "http://127.0.0.1:\(port)")
                        if let origin = owner.origin {
                            owner.webView?.load(URLRequest(url: owner.homeURL(origin)))
                            owner.navigationWeb?.load(URLRequest(url: origin.appendingPathComponent("_host/navigation/index.html")))
                            owner.sidebarWeb?.load(URLRequest(url: origin.appendingPathComponent("_host/navigation/sidebar.html")))
                        }
                    }
                }
            }
        }
        do { try process.run() }
        catch {
            loadFailure = "Cinemap 本机资源服务启动失败。"
            pipe.fileHandleForReading.readabilityHandler = nil
            webView?.loadHTMLString("<p>Cinemap 本机资源服务启动失败。</p>", baseURL: nil)
        }
    }

    func setTheme(_ value: Bool) {
        guard dark != value else { return }
        dark = value
        if ready { send("theme", ["dark": dark]) }
        updateNavigation()
        updateSidebar()
    }
    func setLanguage(_ value: AppInterfaceLanguage) {
        guard language != value else { return }
        language = value
        if ready { send("language", ["language": language == .english ? "en" : "zh"]) }
        updateNavigation()
        updateSidebar()
    }
    func authorizeModel() {
        guard let modelBridge, !authorizingModel else { return }
        authorizingModel = true
        credentialTask = Task { @MainActor [weak self] in
            defer {
                self?.authorizingModel = false
                self?.credentialTask = nil
            }
            do {
                try await modelBridge.authorize()
                try Task.checkCancellation()
                self?.credentialNeedsAuthorization = false
                self?.credentialMessage = "已可访问模型密钥。请重新发送刚才的指令。"
            } catch is CancellationError {
            } catch {
                self?.credentialNeedsAuthorization = true
                self?.credentialMessage = error.localizedDescription
            }
        }
    }
    func dismissCredentialMessage() {
        credentialTask?.cancel()
        credentialMessage = nil
    }
    func setActive(_ value: Bool) {
        active = value
        if !value { previewWorkshop?.cancel(); voiceBridge?.reset() }
        // A parked/prewarmed WKWebView can suspend animation frames. Its
        // readiness deadline starts when shown, not while the user is on Canvas.
        readinessTimeout?.cancel()
        readinessTimeout = nil
        if active && !homeReady {
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.active, !self.homeReady else { return }
                self.loadFailure = "Cinemap 未能完成加载，请重新打开窗口。"
            }
            readinessTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: timeout)
        }
        if ready { send("active", ["active": active]) }
        updateSidebar()
        openPendingLibraryScene()
    }
    private func send(_ type: String, _ payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript("window.ClipSlotsCinemapHost?.receive('\(type)',\(json))", completionHandler: nil)
    }
    private func isLocal(_ url: URL?) -> Bool {
        guard let url, let origin else { return false }
        return url.scheme == origin.scheme && url.host == origin.host && url.port == origin.port
    }
    func receiveVoice(_ message: WKScriptMessage, reply: @escaping (Any?, String?) -> Void) {
        let frame = message.frameInfo
        guard let webView, message.webView === webView, !frame.isMainFrame,
              let url = frame.request.url, isLocal(url),
              url.path == "/v/8cf146fc4a/app/procgen/editor.html",
              let body = message.body as? [String: Any],
              let id = body["id"] as? String, let token = UUID(uuidString: id),
              let action = body["action"] as? String else {
            reply(nil, "Cinemap voice request rejected"); return
        }
        switch action {
        case "start":
            guard active, webView.window?.isKeyWindow == true,
                  let project = projectNavigation["id"] as? String,
                  URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .contains(where: { $0.name == "project" && $0.value == project }) == true else {
                reply(nil, "请先打开当前世界再使用麦克风。"); return
            }
            let bridge = voiceBridge ?? CinemapVoiceBridge()
            voiceBridge = bridge
            let started = bridge.start(token: token, locale: Locale(identifier: language == .english ? "en-US" : "zh-CN"),
                                       live: body["live"] as? Bool == true) { [weak webView] state in
                webView?.callAsyncJavaScript("window.ClipFlowNativeSpeech?.update(state)", arguments: ["state": state],
                                             in: frame, in: .page, completionHandler: nil)
            }
            reply(started, started ? nil : "麦克风正在使用。")
        case "stop", "cancel":
            voiceBridge?.stop(token: token, cancel: action == "cancel")
            reply(true, nil)
        default:
            reply(nil, "Unknown CineMap voice action")
        }
    }
    func receivePreview(_ message: WKScriptMessage, reply: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, isLocal(message.frameInfo.request.url),
              let webView, message.webView === webView,
              let body = message.body as? [String: Any],
              let token = body["job"] as? String, UUID(uuidString: token) != nil else {
            reply(nil, "Preview request rejected"); return
        }
        if body["action"] as? String == "cancel" {
            if previewWorkshop?.job == token { previewWorkshop?.cancel() }
            reply(true, nil)
            return
        }
        guard body["action"] as? String == "render", let id = body["id"] as? String,
              !id.isEmpty, id.count <= 180, let origin, active, webView.window != nil, previewWorkshop == nil else {
            reply(nil, "Preview workshop unavailable"); return
        }
        previewWorkshop = CinemapPreviewWorkshop(parent: webView, origin: origin, request: [
            "job": token, "id": id, "posterOnly": body["posterOnly"] as? Bool ?? false,
            "draft": body["draft"] as? Bool ?? false,
            "lang": language == .english ? "en" : "zh"
        ]) { [weak self] value, error in
            self?.previewWorkshop = nil
            reply(value, error)
        }
    }
    fileprivate func receive(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, isLocal(message.frameInfo.request.url),
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }
        if action == "sidebarReady", message.webView === sidebarWeb {
            sidebarReady = true
            updateSidebar()
        } else if action == "projectNavigation", message.webView === webView,
                  let project = body["project"] as? [String: Any] {
            if projectNavigation["id"] as? String != project["id"] as? String { voiceBridge?.reset() }
            projectNavigation = project
            updateSidebar()
            if allProjectsPresented { projectDirectoryRevision &+= 1 }
            onAssetCatalogueChanged?()
        } else if action == "openSharedAssets", message.webView === webView, active {
            canvasSidebarAction?("assets", "", "")
        } else if action == "navigate", message.webView === sidebarWeb,
                  let kind = body["kind"] as? String,
                  ["home", "all", "project", "assets", "templates"].contains(kind) {
            let target = (body["mode"] as? String).flatMap(WorkspaceMode.init(rawValue:)) ?? sidebarMode
            if kind == "assets" || kind == "templates" { canvasSidebarAction?(kind, "", ""); return }
            if target == .canvas {
                canvasSidebarAction?(kind, body["id"] as? String ?? "", "")
            } else if target == .cinemap {
                navigationRequest?(.cinemap)
                if kind == "all" {
                    allProjectsPresented = true
                    projectDirectoryRevision &+= 1
                    updateSidebar()
                } else if kind == "project", let id = body["id"] as? String {
                    openLibraryScene(id)
                } else if kind == "home" {
                    allProjectsPresented = false
                    updateSidebar()
                    send("navigate", ["kind": "home"])
                }
            }
        } else if action == "canvasProjectTrash", message.webView === sidebarWeb, sidebarMode == .canvas,
                  let kind = body["kind"] as? String, ["list", "restore", "purge"].contains(kind),
                  let requestID = body["requestID"] as? String, UUID(uuidString: requestID) != nil,
                  let canvas = sidebarCanvas {
            let ids = (body["ids"] as? [String]) ?? []
            guard ids.allSatisfy({ UUID(uuidString: $0) != nil || ($0.hasPrefix("legacy-") && $0.count < 100) }),
                  Set(ids).count == ids.count else { return }
            Task { @MainActor [weak self, weak canvas] in
                guard let self, let canvas else { return }
                var failures: [String] = []
                if kind == "restore" {
                    for id in ids {
                        do { try canvas.restoreProjectFromTrash(id) }
                        catch { failures.append(error.localizedDescription) }
                    }
                } else if kind == "purge" {
                    failures = await canvas.permanentlyDeleteProjectsFromTrash(ids)
                }
                var payload: [String: Any] = ["requestID": requestID]
                do {
                    payload["rows"] = try canvas.loadProjectTrash().filter {
                        ($0.project.workspaceID ?? WorkspaceTeamDirectory.personalID) == self.sidebarTeamID
                    }.map {
                        ["id": $0.id, "name": $0.project.name, "updatedAt": $0.deletedAt.timeIntervalSince1970 * 1000]
                    }
                } catch { failures.append(error.localizedDescription) }
                payload["error"] = failures.first ?? ""
                if self.sidebarReady {
                    _ = try? await self.sidebarWeb?.callAsyncJavaScript(
                        "window.ClipSlotsCinemapSidebar?.receiveTrash(payload)",
                        arguments: ["payload": payload], contentWorld: .page)
                }
            }
        } else if action == "cinemapTrashChanged", message.webView === sidebarWeb {
            projectDirectoryRevision &+= 1
            onAssetCatalogueChanged?()
            if homeReady { send("refreshProjectList", [:]) }
        } else if action == "canvasProjectAction", message.webView === sidebarWeb,
                  let kind = body["kind"] as? String, ["create", "rename", "delete"].contains(kind) {
            let id = body["id"] as? String ?? ""
            let name = (body["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if kind != "create", !canvasProjects.contains(where: { $0["id"] as? String == id }) { return }
            if kind != "delete", name.isEmpty || name.count > 100 { return }
            canvasSidebarAction?(kind, id, name)
        } else if action == "cinemapProjectAction", message.webView === sidebarWeb,
                  body["kind"] as? String == "create", sidebarMode == .cinemap,
                  let name = (body["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, name.count <= 100, let root = sidebarCanvas?.workspaceDataRoot {
            Task {
                do { try await createLibraryScene(starter: "blank", name: name, root: root) }
                catch {
                    projectNavigation["error"] = error.localizedDescription
                    updateSidebar()
                }
            }
        } else if action == "cinemapProjectAction", message.webView === sidebarWeb,
                  let kind = body["kind"] as? String, ["rename", "delete", "reset", "restore"].contains(kind),
                  let id = body["id"] as? String, UUID(uuidString: id) != nil {
            let name = (body["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if kind == "rename", name.isEmpty || name.count > 100 { return }
            navigationRequest?(.cinemap)
            let payload: [String: Any] = ["kind": kind, "id": id, "name": name]
            if homeReady { send("projectAction", payload) }
            else { pendingProjectActions.append(payload) }
        } else if action == "sidebarCollapse", message.webView === sidebarWeb,
                  let collapsed = body["collapsed"] as? Bool {
            sidebarCollapsed = collapsed
        } else if action == "navigationReady", message.webView === navigationWeb {
            navigationReady = true
            navigationMotionRevision = -1
            navigationMotionDeadline = 0
            navigationRequestRevision = 0
            lastNavigationPayload = nil
            updateNavigation()
        } else if action == "navigationMotion", message.webView === navigationWeb,
                  let revision = body["revision"] as? Int,
                  let active = body["active"] as? Bool {
            if active && revision >= navigationMotionRevision {
                navigationMotionRevision = revision
                // The unchanged original's longest four-tab motion is < 1s.
                navigationMotionDeadline = ProcessInfo.processInfo.systemUptime + 1.2
            } else if !active && revision == navigationMotionRevision {
                navigationMotionDeadline = 0
            }
        } else if action == "workspace", let raw = body["mode"] as? String,
                  let mode = WorkspaceMode(rawValue: raw), mode.isSelectable {
            if message.webView === navigationWeb {
                guard let revision = body["revision"] as? Int,
                      revision >= navigationRequestRevision else { return }
                navigationRequestRevision = revision
                navigationMode = mode
            }
            navigationRequest?(mode)
            if message.webView === navigationWeb { updateNavigation() }
        } else if action == "bridgeReady" {
            ready = true
            send("language", ["language": language == .english ? "en" : "zh"])
            send("theme", ["dark": dark])
            send("active", ["active": active])
        } else if action == "ready" {
            send("language", ["language": language == .english ? "en" : "zh"])
            homeReady = true
            loadFailure = nil
            readinessTimeout?.cancel()
            readinessTimeout = nil
            send("theme", ["dark": dark])
            send("active", ["active": active])
            for payload in pendingProjectActions { send("projectAction", payload) }
            pendingProjectActions.removeAll()
            openPendingLibraryScene()
        } else if action == "appearance", let value = body["dark"] as? Bool, value != dark {
            setTheme(value)
            AppearanceDefaults.currentRawValue = value ? "dark" : "light"
            NSApp.appearance = NSAppearance(named: value ? .darkAqua : .aqua)
        }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        guard webView === self.webView, (error as NSError).code != NSURLErrorCancelled else { return }
        loadFailure = "Cinemap 页面加载失败：\(error.localizedDescription)"
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url
        let localBlob = url?.scheme == "blob" && isLocal(URL(string: String(url!.absoluteString.dropFirst(5))))
        if navigationAction.shouldPerformDownload && (isLocal(url) || localBlob) {
            decisionHandler(.download)
        } else {
            decisionHandler(isLocal(url) || url?.absoluteString == "about:blank" ? .allow : .cancel)
        }
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(!navigationResponse.canShowMIMEType && isLocal(navigationResponse.response.url) ? .download : .allow)
    }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        func choose(_ destination: URL?) {
            guard let destination else {
                cancelledDownloads.insert(ObjectIdentifier(download))
                completionHandler(nil)
                return
            }
            cancelledDownloads.remove(ObjectIdentifier(download))
            let temporary = destination.deletingLastPathComponent()
                .appendingPathComponent(".cinemap-export-\(UUID().uuidString)")
            downloadDestinations[ObjectIdentifier(download)] = (temporary, destination)
            completionHandler(temporary)
        }
        #if DEBUG || CINEMAP_INSPECTION
        let env = ProcessInfo.processInfo.environment
        if env["CLIPSLOTS_CINEMAP_REGRESSION"] == "1",
           let folder = env["CLIPSLOTS_CINEMAP_DOWNLOAD_DIR"],
           folder.hasPrefix("/private/tmp/clipslots-cinemap-") {
            choose(URL(fileURLWithPath: folder).appendingPathComponent(URL(fileURLWithPath: suggestedFilename).lastPathComponent))
            return
        }
        #endif
        let panel = NSSavePanel()
        panel.nameFieldStringValue = URL(fileURLWithPath: suggestedFilename).lastPathComponent
        panel.canCreateDirectories = true
        if let window = webView?.window {
            panel.beginSheetModal(for: window) { choose($0 == .OK ? panel.url : nil) }
        } else {
            panel.begin { choose($0 == .OK ? panel.url : nil) }
        }
    }
    func downloadDidFinish(_ download: WKDownload) {
        guard let files = downloadDestinations.removeValue(forKey: ObjectIdentifier(download)) else { return }
        do {
            if FileManager.default.fileExists(atPath: files.destination.path) {
                _ = try FileManager.default.replaceItemAt(files.destination, withItemAt: files.temporary)
            } else {
                try FileManager.default.moveItem(at: files.temporary, to: files.destination)
            }
            onSavedAsset?(files.destination)
        } catch {
            let alert = NSAlert()
            alert.messageText = "导出文件未能保存到所选位置"
            alert.informativeText = "完整文件保留在：\(files.temporary.path)\n\(error.localizedDescription)"
            if let window = webView?.window { alert.beginSheetModal(for: window) }
        }
    }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if cancelledDownloads.remove(ObjectIdentifier(download)) != nil { return }
        if let files = downloadDestinations.removeValue(forKey: ObjectIdentifier(download)) {
            try? FileManager.default.removeItem(at: files.temporary)
        }
        let alert = NSAlert()
        alert.messageText = "导出未完成"
        alert.informativeText = error.localizedDescription
        if let window = webView?.window { alert.beginSheetModal(for: window) }
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        #if DEBUG || CINEMAP_INSPECTION
        let env = ProcessInfo.processInfo.environment
        if env["CLIPSLOTS_CINEMAP_REGRESSION"] == "1",
           env["CLIPSLOTS_CINEMAP_AUTO_CONFIRM"] == "1",
           regressionRoot?.path.hasPrefix("/private/tmp/clipslots-cinemap-") == true {
            regressionConfirmations.append(message)
            completionHandler(true)
            return
        }
        #endif
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        guard let window = webView.window else { completionHandler(false); return }
        alert.beginSheetModal(for: window) { completionHandler($0 == .alertFirstButtonReturn) }
    }
}

private final class CinemapMessageProxy: NSObject, WKScriptMessageHandler {
    weak var owner: CinemapWorkspaceOwner?
    init(_ owner: CinemapWorkspaceOwner) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receive(message)
    }
}
