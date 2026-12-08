import Foundation

/// Packaged stable builds name a private release repository and open it in the browser.
/// A missing or invalid stable setting never falls back to a development release.
struct ClipFlowUpdateFeed {
    private static let development = "Seven-hub-fanfan/ClipSlots"

    let repository: String
    let latestAPI: URL?
    let releasesPage: String

    init?(bundle: Bundle) {
        self.init(channel: bundle.object(forInfoDictionaryKey: "ClipFlowReleaseChannel") as? String,
                  repository: bundle.object(forInfoDictionaryKey: "ClipFlowUpdateRepository") as? String)
    }

    init?(channel: String?, repository: String?) {
        let selected: String
        switch channel {
        case nil, "development":
            selected = Self.development
            latestAPI = URL(string: "https://api.github.com/repos/\(selected)/releases/latest")
            releasesPage = "https://github.com/\(selected)/releases/latest"
        case "stable":
            guard let repository,
                  repository.range(of: #"\A[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?/ClipFlow\z"#,
                                   options: .regularExpression) != nil else { return nil }
            selected = repository
            latestAPI = nil
            releasesPage = "https://github.com/\(selected)/releases"
        default:
            return nil
        }
        self.repository = selected
    }
}
