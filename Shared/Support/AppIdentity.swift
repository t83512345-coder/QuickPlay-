import Foundation

enum AppIdentity {
    static let appGroupID = "group.com.quickplay.shared"
    static let urlScheme = "quickplay"
    static let chromeURL = URL(string: "googlechrome://")!
    static let chromeSecureURL = URL(string: "googlechromes://")!

    /// Chrome on iOS user agent so pages serve the same mobile player Chrome would see.
    static let chromeUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/131.0.6778.73 Mobile/15E148 Safari/604.1"

    static let safariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    static var isAppExtension: Bool {
        Bundle.main.bundleURL.pathExtension == "appex"
    }
}
