#if DEBUG
import SwiftUI
import AppKit
import ClipSlotsKit

private actor ModelListFixtureTransport: ModelHTTPTransport {
    private(set) var requests: [URLRequest] = []
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        requests.append(request)
        let count = requests.count
        try await Task.sleep(for: .milliseconds(400))
        if count == 2 { return (Data(), 403) }
        return (Data(#"{"data":[{"id":"deepseek-chat","display_name":"DeepSeek Chat"},{"id":"deepseek-reasoner"}]}"#.utf8), 200)
    }
}

@MainActor enum ModelProfileListRegression {
    static func run(root: URL, check: (Bool, String) -> Void) async {
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let transport = ModelListFixtureTransport()
        let models = ModelWorkspaceStore(repository: .init(root: root.appendingPathComponent("models")),
                                         service: .init(transport: transport))
        var profile = ModelProfile()
        profile.name = "已有 API"; profile.model = "original-manual-id"
        profile.endpoint = "http://127.0.0.1:8123/v1/chat/completions"
        profile.requiresKey = false
        let original = models.document
        let host = NSHostingView(rootView: ModelProfileEditor(profile: profile, models: models))
        let window = NSWindow(contentRect: NSRect(x: 70, y: 70, width: 640, height: 740),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.close() }
        func find(_ id: String) -> AnyObject? {
            var seen = Set<ObjectIdentifier>()
            func search(_ node: AnyObject, depth: Int = 0) -> AnyObject? {
                guard depth < 40, seen.insert(ObjectIdentifier(node)).inserted else { return nil }
                if node.accessibilityIdentifier?() == id { return node }
                let children = (node.accessibilityChildren?() ?? []) + ((node as? NSView)?.subviews ?? [])
                for child in children {
                    if let match = search(child as AnyObject, depth: depth + 1) { return match }
                }
                return nil
            }
            for visible in NSApp.windows.reversed() where visible.isVisible {
                if let node = search(visible) { return node }
            }
            return search(host)
        }
        func settled(_ id: String) async -> AnyObject? {
            for _ in 0..<30 {
                if let result = find(id) { return result }
                try? await Task.sleep(for: .milliseconds(70))
            }
            return nil
        }
        func modelID() -> String? {
            (find("model-profile-id") as? NSObject)?.accessibilityAttributeValue(.value) as? String
        }
        func capture(_ view: NSView, _ name: String) {
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: root.appendingPathComponent(name))
        }
        let initialButton = await settled("model-profile-fetch-list")
        check(initialButton != nil, "API editor shows Fetch models beside the editable model ID")
        check(await transport.requests.isEmpty, "opening an editor does not query the service")
        capture(host, "model-editor-light.png")
        _ = initialButton?.accessibilityPerformPress?()
        let loading = await settled("model-profile-list-loading")
        check(loading != nil, "pressing Fetch models shows immediate feedback")
        let first = await settled("model-profile-list-item-deepseek-chat")
        check(first != nil && find("model-profile-list-item-deepseek-reasoner") != nil &&
              find("model-profile-list-search") != nil, "both service IDs and a search input appear")
        if let popup = window.childWindows?.first(where: \.isVisible)?.contentView {
            capture(popup, "model-list-light.png")
        }
        check(modelID() == "original-manual-id",
              "loading results does not override the manual ID")
        _ = first?.accessibilityPerformPress?()
        try? await Task.sleep(for: .milliseconds(180))
        check(modelID() == "deepseek-chat",
              "picking a model applies its exact ID")
        check(models.document == original, "choosing an ID does not save model configuration")
        _ = find("model-profile-fetch-list")?.accessibilityPerformPress?()
        let failed = await settled("model-profile-list-error")
        check(failed != nil, "permission failure appears inside the model picker")
        check(modelID() == "deepseek-chat",
              "failed fetch preserves the previously picked ID")
        let requests = await transport.requests
        check(requests.count == 2 && requests.allSatisfy {
            $0.httpMethod == "GET" && $0.url?.path == "/v1/models" && $0.httpBody == nil
        }, "native selection sends only explicit model-list GET requests")
    }
}
#endif
