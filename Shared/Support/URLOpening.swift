import Foundation
import UIKit

enum URLOpening {
    /// Opens a URL from either the main app or an Action Extension.
    /// Extensions must not call `UIApplication.shared`; they walk the responder chain instead.
    static func open(
        _ url: URL,
        from responder: UIResponder?,
        extensionContext: NSExtensionContext? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        #if QUICKPLAY_EXTENSION
        openFromExtension(url, from: responder, extensionContext: extensionContext, completion: completion)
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

    #if QUICKPLAY_EXTENSION
    private static func openFromExtension(
        _ url: URL,
        from responder: UIResponder?,
        extensionContext: NSExtensionContext?,
        completion: ((Bool) -> Void)?
    ) {
        if let application = findApplication(from: responder) {
            application.open(url, options: [:]) { success in
                if success {
                    completion?(true)
                } else {
                    openWithExtensionContext(url, extensionContext: extensionContext, completion: completion)
                }
            }
            return
        }

        openWithExtensionContext(url, extensionContext: extensionContext, completion: completion)
    }

    private static func findApplication(from responder: UIResponder?) -> UIApplication? {
        var current = responder
        while let node = current {
            if let application = node as? UIApplication {
                return application
            }
            current = node.next
        }
        return nil
    }

    private static func openWithExtensionContext(
        _ url: URL,
        extensionContext: NSExtensionContext?,
        completion: ((Bool) -> Void)?
    ) {
        guard let extensionContext else {
            completion?(false)
            return
        }
        extensionContext.open(url) { success in
            completion?(success)
        }
    }
    #endif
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
        enableAISubtitles: Bool = false,
        streamURL: URL? = nil,
        referer: String? = nil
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
        if let streamURL {
            items.append(URLQueryItem(name: "stream", value: streamURL.absoluteString))
        }
        if let referer, !referer.isEmpty {
            items.append(URLQueryItem(name: "referer", value: referer))
        }
        components.queryItems = items
        return components.url
    }

    static func homeURL() -> URL? {
        var components = URLComponents()
        components.scheme = AppIdentity.urlScheme
        components.host = "home"
        return components.url
    }

    static func isHome(_ url: URL) -> Bool {
        url.scheme == AppIdentity.urlScheme && (url.host == "home" || url.path == "/home")
    }

    static func parse(_ url: URL) -> (pageURL: URL, timestamp: Double?, source: String?, enableAISubtitles: Bool, streamURL: URL?, referer: String?)? {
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
        let streamURL = items.first(where: { $0.name == "stream" })?.value.flatMap(URL.init(string:))
        let referer = items.first(where: { $0.name == "referer" })?.value
        return (pageURL, timestamp, source, enableAI, streamURL, referer)
    }
}
