import AppKit
import SwiftUI

struct ClipFlowAccountDetails: View {
    @ObservedObject var store: ClipFlowAccountStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    private var dark: Bool { colorScheme == .dark }
    private var operation: Bool { store.operation != nil }
    private func text(_ zh: String, _ en: String) -> String { locale.identifier.hasPrefix("en") ? en : zh }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                WorkspaceIdentityBadge(name: store.identity?.email, symbol: "person", size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    if let identity = store.identity {
                        Text(verbatim: identity.email).textSelection(.enabled)
                    } else {
                        AppLocalizedText("本地账户")
                    }
                }
                .font(.system(size: 15, weight: .semibold))
            }
            if !store.isConfigured {
                AppLocalizedText("此版本暂未开通账号服务").foregroundStyle(.secondary)
            } else if store.identity == nil && operation {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: text("正在确认登录…", "Checking your sign-in…"))
                }.frame(minHeight: 44)
            } else if store.identity == nil {
                if store.waitingForBrowser {
                    Text(verbatim: text("在浏览器验证后返回 ClipFlow。", "Finish in the browser, then return to ClipFlow."))
                        .foregroundStyle(.secondary)
                }
                Button { store.openWebsite() } label: {
                    HStack {
                        Text(verbatim: store.waitingForBrowser ? text("重新打开登录网页", "Reopen sign-in page") :
                                text("前往官网登录", "Sign in on the website"))
                        Image(systemName: "arrow.up.right").accessibilityHidden(true)
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 16).frame(height: 36)
                    .foregroundStyle(dark ? Color.black : Color.white)
                    .background(dark ? Color(white: 0.93) : Color(white: 0.11), in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain).accessibilityIdentifier("clipflow-account-web-login")
                if store.waitingForBrowser { Button(localized: "取消") { store.abandonAttempt() }.buttonStyle(.link) }
            }
            if let issue = store.issue {
                Text(verbatim: message(issue.error)).font(.system(size: 13))
                    .foregroundStyle(.red).multilineTextAlignment(.center)
                if issue.operation == .restore && issue.error != .sessionExpired {
                    Button(localized: "重试") { Task { await store.restoreIfNeeded() } }
                }
            }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.elevatedBackground(colorScheme), in: RoundedRectangle(cornerRadius: 12))
        .task { await store.restoreIfNeeded() }
    }

    private func message(_ error: ClipFlowAccountError) -> String {
        switch error {
        case .browserUnavailable: return text("无法打开浏览器，请重试。", "Couldn’t open the browser. Try again.")
        case .denied: return text("已取消网页授权。", "Website authorization was cancelled.")
        case .expired, .sessionExpired: return text("登录已过期，请重新登录。", "Your sign-in expired. Try again.")
        case .keychain: return text("无法访问 macOS 钥匙串。", "Couldn’t access the macOS Keychain.")
        case .network: return text("连接不到账号服务，请检查网络。", "Couldn’t reach the account service.")
        case .server: return text("账号服务暂不可用，请稍后重试。", "The account service is unavailable. Try again shortly.")
        }
    }
}
