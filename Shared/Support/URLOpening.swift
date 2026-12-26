import Foundation
import UIKit

enum URLOpening {
    /// Opens a URL from either the main app or an Action Extension.
    /// Extensions must not call `UIApplication.shared`; they walk the responder chain instead.
    static func open(_ url: URL, from responder: UIResponder?, completion: ((Bool) -> Void)? = nil) {
        #if QUICKPLAY_EXTENSION
        let opened = openViaResponderChain(url, from: responder)
        completion?(opened)
        #else
        openInMainApp(url, completion: completion)
        #endif
    }

    static func canOpen(_ url: URL) -> Bool {
        #if QUICKPLAY_EXTENSION
        return true
        #else
        return UIApplication.shared.canOpenURL(url)
        #endif
    }

    #if !QUICKPLAY_EXTENSION
    private static func openInMainApp(_ url: URL, completion: ((Bool) -> Void)?) {
        UIApplication.shared.open(url, options: [:], completionHandler: completion)
    }
    #endif

    @discardableResult
    private static func openViaResponderChain(_ url: URL, from responder: UIResponder?) -> Bool {
        let selector = NSSelectorFromString("openURL:")
        var current = responder
        while let node = current {
            if node.responds(to: selector) {
                node.perform(selector, with: url)
                return true
            }
            current = node.next
        }
        return false
    }
}

enum ChromeLauncher {
    static func returnToChrome(from responder: UIResponder?, completion: ((Bool) -> Void)? = nil) {
        #if QUICKPLAY_EXTENSION
        URLOpening.open(AppIdentity.chromeURL, from: responder) { success in
            if success {
                completion?(true)
            } else {
                URLOpening.open(AppIdentity.chromeSecureURL, from: responder, completion: completion)
            }
        }
        #else
        if UIApplication.shared.canOpenURL(AppIdentity.chromeURL) {
            UIApplication.shared.open(AppIdentity.chromeURL, options: [:], completionHandler: completion)
        } else {
            UIApplication.shared.open(AppIdentity.chromeSecureURL, options: [:], completionHandler: completion)
        }
        #endif
    }
}

enum DeepLink {
    static func playURL(
        for pageURL: URL,
        timestamp: Double? = nil,
        source: String = "chrome",
        enableAISubtitles: Bool = false
    ) -> URL? {
        var components = URLComponents()
        components.scheme = AppIdentity.urlScheme
        components.host = "play"
        var items = [
            URLQueryItem(name: "url", value: pageURL.absoluteString),
            URLQueryItem(name: "source", value: source)
        ]
        if let timestamp, timestamp.isFinite, timestamp > 0 {
            items.append(URLQueryItem(name: "t", value: String(timestamp)))
        }
        if enableAISubtitles {
            items.append(URLQueryItem(name: "ai", value: "1"))
        }
        components.queryItems = items
        return components.url
    }

    static func parse(_ url: URL) -> (pageURL: URL, timestamp: Double?, source: String?, enableAISubtitles: Bool)? {
        guard url.scheme == AppIdentity.urlScheme else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = components?.queryItems ?? []
        guard let raw = items.first(where: { $0.name == "url" })?.value,
              let pageURL = URL(string: raw) else {
            return nil
        }
        let timestamp = items.first(where: { $0.name == "t" })?.value.flatMap(Double.init)
        let source = items.first(where: { $0.name == "source" })?.value
        let enableAI = items.first(where: { $0.name == "ai" })?.value == "1"
        return (pageURL, timestamp, source, enableAI)
    }
}
