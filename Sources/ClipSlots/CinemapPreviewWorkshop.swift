import AppKit
import WebKit

/// The preview room uses a separate website data store so loading models and
/// reading WebGL frames cannot monopolize the home page's WebContent run loop.
final class CinemapPreviewWorkshop: NSObject, WKNavigationDelegate {
    private final class Surface: WKWebView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private let surface: WKWebView
    private let entry: URL
    private let request: [String: Any]
    private var reply: ((Any?, String?) -> Void)?
    private var started = false
    private var bootDeadline: DispatchWorkItem?
    var job: String { request["job"] as? String ?? "" }

    init(parent: WKWebView, origin: URL, request: [String: Any], reply: @escaping (Any?, String?) -> Void) {
        self.request = request
        self.reply = reply
        entry = origin.appendingPathComponent("_host/adaptation/project-preview-worker.html")
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        surface = Surface(frame: CGRect(x: 0, y: 0, width: 8, height: 8), configuration: configuration)
        super.init()
        surface.navigationDelegate = self
        surface.setValue(false, forKey: "drawsBackground")
        surface.setAccessibilityElement(false)
        // Mount in the active window for WebKit's animation clock. Its body
        // and iframe are transparent; the view never receives pointer input.
        parent.addSubview(surface, positioned: .below, relativeTo: nil)
        let deadline = DispatchWorkItem { [weak self] in self?.complete(nil, "Preview workshop did not load") }
        bootDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: deadline)
        surface.load(URLRequest(url: entry))
    }

    func cancel() {
        guard reply != nil else { return }
        guard started else { complete([String: Any](), nil); return }
        // Don't tear down a partially loaded WebGL editor. Its worker drains
        // initialization, stops the writer and acknowledges the cancellation.
        surface.callAsyncJavaScript("""
        globalThis.clipFlowCancelledPreviewJob = job;
        globalThis.ClipSlotsPreviewWorker?.cancel(job);
        """, arguments: ["job": job],
                                    in: nil, in: .page, completionHandler: nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url
        if navigationAction.targetFrame?.isMainFrame == true {
            decisionHandler(url == entry ? .allow : .cancel)
        } else {
            decisionHandler(url?.scheme == entry.scheme && url?.host == entry.host && url?.port == entry.port ? .allow : .cancel)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !started, reply != nil else { return }
        started = true
        bootDeadline?.cancel()
        surface.callAsyncJavaScript("""
        try {
            await import('/_host/adaptation/project-preview-worker.mjs');
            if (globalThis.clipFlowCancelledPreviewJob === payload.job) return {};
            return await globalThis.ClipSlotsPreviewWorker.run(payload);
        } catch (error) {
            return {workshopError: String(error?.message ?? error)};
        }
        """, arguments: ["payload": request], in: nil, in: .page) { [weak self] result in
            switch result {
            case .success(let value):
                if let error = (value as? [String: Any])?["workshopError"] as? String {
                    self?.complete(nil, error)
                } else {
                    self?.complete(value, nil)
                }
            case .failure(let error):
                let detail = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
                self?.complete(nil, detail ?? error.localizedDescription)
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        complete(nil, "Preview workshop unavailable")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        complete(nil, "Preview workshop stopped")
    }

    private func complete(_ value: Any?, _ error: String?) {
        guard let callback = reply else { return }
        reply = nil
        bootDeadline?.cancel()
        surface.navigationDelegate = nil
        surface.stopLoading()
        surface.removeFromSuperview()
        callback(value, error)
    }
}

final class CinemapPreviewMessageProxy: NSObject, WKScriptMessageHandlerWithReply {
    private weak var owner: CinemapWorkspaceOwner?
    init(_ owner: CinemapWorkspaceOwner) { self.owner = owner }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let owner else { replyHandler(nil, "Preview workspace closed"); return }
        owner.receivePreview(message, reply: replyHandler)
    }
}
