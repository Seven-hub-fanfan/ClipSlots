import AppKit
import WebKit

/// The loopback editor receives only recognized text. Audio stays in the
/// on-device Speech session and never goes to its Node server or model provider.
@MainActor final class CinemapVoiceBridge {
    private let input = AgentVoiceInput()
    private var token: UUID?
    private var send: (([String: String]) -> Void)?

    func start(token: UUID, locale: Locale, live: Bool,
               onUpdate: @escaping ([String: String]) -> Void) -> Bool {
        guard self.token == nil else { return false }
        self.token = token
        send = onUpdate
        input.start(locale: locale, stopAfterSilence: live, onCompletion: { [weak self] text, error in
            guard self?.token == token else { return }
            self?.token = nil
            self?.send = nil
            onUpdate(["id": token.uuidString.lowercased(), "phase": "final", "text": text,
                      "error": error ?? ""])
        }) { [weak self] text in
            guard self?.token == token else { return }
            onUpdate(["id": token.uuidString.lowercased(), "phase": "partial", "text": text])
        }
        return true
    }

    func stop(token: UUID, cancel: Bool) {
        guard self.token == token else { return }
        if cancel { reset() }
        else { input.stop() }
    }

    func reset() {
        guard let token else { return }
        self.token = nil
        input.cancel()
        let update = send
        send = nil
        update?(["id": token.uuidString.lowercased(), "phase": "cancelled"])
    }
}

final class CinemapVoiceMessageProxy: NSObject, WKScriptMessageHandlerWithReply {
    private weak var owner: CinemapWorkspaceOwner?
    init(_ owner: CinemapWorkspaceOwner) { self.owner = owner }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let owner else { replyHandler(nil, "Cinemap workspace closed"); return }
        owner.receiveVoice(message, reply: replyHandler)
    }
}
