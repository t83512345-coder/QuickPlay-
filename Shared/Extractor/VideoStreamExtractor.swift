import Foundation
import WebKit
import UIKit

@MainActor
final class VideoStreamExtractor: NSObject, ObservableObject {
    @Published private(set) var statusText: String = "準備解析影片…"
    @Published private(set) var foundCount: Int = 0

    private var webView: WKWebView?
    private var hostView: UIView?
    private weak var attachmentView: UIView?
    private var continuation: CheckedContinuation<ExtractionResult, Error>?
    private var collected: [String: VideoStream] = [:]
    private var headers = PlaybackHeaders.default
    private var pageTitle = ""
    private var drmDetected = false
    private var pageURL: URL?
    private var timeoutTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private var cancelled = false
    private var isCompleting = false
    private let sniffTimeout: TimeInterval
    private let settleDelay: TimeInterval

    init(sniffTimeout: TimeInterval = 14, settleDelay: TimeInterval = 1.6) {
        self.sniffTimeout = sniffTimeout
        self.settleDelay = settleDelay
        super.init()
    }

    func cancel() {
        cancelled = true
        timeoutTask?.cancel()
        settleTask?.cancel()
        finish(.failure(ExtractionError.cancelled))
        tearDownWebView()
    }

    func extract(from url: URL, attachingTo host: UIView? = nil) async throws -> ExtractionResult {
        attachmentView = host
        cancelled = false
        isCompleting = false
        collected.removeAll()
        drmDetected = false
        pageTitle = url.host ?? url.absoluteString
        pageURL = url
        headers = PlaybackHeaders(
            referer: url.absoluteString,
            origin: originString(for: url),
            userAgent: AppIdentity.chromeUserAgent,
            cookie: nil
        )
        foundCount = 0
        statusText = "準備解析影片…"

        if MediaURLDetector.isDirectMediaURL(url), MediaURLDetector.isPlayableByAVPlayer(url) {
            let kind = MediaURLDetector.kind(for: url)
            let stream = VideoStream(
                url: url,
                kind: kind,
                label: MediaURLDetector.label(for: url, kind: kind),
                source: "direct",
                score: MediaURLDetector.score(for: url, kind: kind) + 80
            )
            return ExtractionResult(
                pageURL: url,
                pageTitle: url.lastPathComponent,
                streams: [stream],
                headers: headers,
                drmDetected: false
            )
        }

        if shouldProbeContentType(url), let probed = try? await probeDirectMedia(url) {
            return probed
        }

        if cancelled {
            throw ExtractionError.cancelled
        }

        statusText = "正在載入頁面並尋找影片…"
        return try await sniff(pageURL: url)
    }

    private func probeDirectMedia(_ url: URL) async throws -> ExtractionResult? {
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "HEAD"
        request.setValue(AppIdentity.chromeUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(url.absoluteString, forHTTPHeaderField: "Referer")

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return nil }
        let mime = (http.mimeType ?? http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if mime.contains("mpegurl") || mime.contains("mp4") || mime.contains("video/") || mime.contains("quicktime") {
            let kind = MediaURLDetector.kind(for: url)
            let resolvedKind: StreamKind = mime.contains("mpegurl") ? .hls : (kind == .other ? .mp4 : kind)
            let stream = VideoStream(
                url: http.url ?? url,
                kind: resolvedKind,
                label: MediaURLDetector.label(for: url, kind: resolvedKind),
                source: "content-type",
                score: MediaURLDetector.score(for: url, kind: resolvedKind) + 60
            )
            return ExtractionResult(
                pageURL: url,
                pageTitle: url.lastPathComponent,
                streams: [stream],
                headers: headers,
                drmDetected: false
            )
        }
        return nil
    }

    private func sniff(pageURL: URL) async throws -> ExtractionResult {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            self.startWebView(pageURL: pageURL)
            self.timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64((self?.sniffTimeout ?? 14) * 1_000_000_000))
                await self?.handleTimeout()
            }
        }
    }

    private func startWebView(pageURL: URL) {
        tearDownWebView()

        let controller = WKUserContentController()
        controller.add(self, name: StreamSnifferScript.handlerName)
        let script = WKUserScript(
            source: StreamSnifferScript.source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        controller.addUserScript(script)

        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        webView.customUserAgent = AppIdentity.chromeUserAgent
        webView.navigationDelegate = self
        webView.isHidden = false
        webView.alpha = 0.02
        webView.isUserInteractionEnabled = false

        let host = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        host.isHidden = false
        host.alpha = 0.02
        host.isUserInteractionEnabled = false
        host.addSubview(webView)
        if let attachmentView {
            attachmentView.addSubview(host)
        }

        self.webView = webView
        self.hostView = host

        var request = URLRequest(url: pageURL, timeoutInterval: sniffTimeout)
        request.setValue(AppIdentity.chromeUserAgent, forHTTPHeaderField: "User-Agent")
        webView.load(request)
    }

    private func handleTimeout() {
        guard continuation != nil else { return }
        Task { await self.completeFromCollected(timedOut: true) }
    }

    private func scheduleSettleIfNeeded() {
        guard !collected.isEmpty else { return }
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((self?.settleDelay ?? 1.6) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.completeFromCollected(timedOut: false)
        }
    }

    private func completeFromCollected(timedOut: Bool) async {
        guard continuation != nil, let pageURL, !isCompleting else { return }
        isCompleting = true

        await refreshCookies()

        var streams = Array(collected.values).filter { MediaURLDetector.isPlayableByAVPlayer($0.url) }
        streams.sort { $0.score > $1.score }

        if streams.isEmpty {
            if drmDetected {
                finish(.failure(ExtractionError.drmProtected))
            } else if timedOut {
                finish(.failure(ExtractionError.timeout))
            } else {
                finish(.failure(ExtractionError.noPlayableStream))
            }
            tearDownWebView()
            return
        }

        if drmDetected {
            let playableHLS = await filterOutFairPlay(streams)
            if playableHLS.isEmpty {
                finish(.failure(ExtractionError.drmProtected))
                tearDownWebView()
                return
            }
            streams = playableHLS
        } else {
            streams = await filterOutFairPlay(streams)
            if streams.isEmpty {
                finish(.failure(ExtractionError.drmProtected))
                tearDownWebView()
                return
            }
        }

        let result = ExtractionResult(
            pageURL: pageURL,
            pageTitle: pageTitle,
            streams: streams,
            headers: headers,
            drmDetected: drmDetected
        )
        finish(.success(result))
        tearDownWebView()
    }

    private func filterOutFairPlay(_ streams: [VideoStream]) async -> [VideoStream] {
        var kept: [VideoStream] = []
        for stream in streams {
            if stream.kind != .hls {
                kept.append(stream)
                continue
            }
            if await playlistLooksLikeFairPlay(stream.url) {
                drmDetected = true
                continue
            }
            kept.append(stream)
        }
        return kept
    }

    private func playlistLooksLikeFairPlay(_ url: URL) async -> Bool {
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue(headers.userAgent, forHTTPHeaderField: "User-Agent")
        if let referer = headers.referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        if let cookie = headers.cookie, !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let text = String(data: data.prefix(64_000), encoding: .utf8)?.lowercased() else {
                return false
            }
            if text.contains("com.apple.streamingkeydelivery") || text.contains("skd://") {
                return true
            }
            if text.contains("sample-aes") && text.contains("keyformat") && text.contains("apple") {
                return true
            }
            return false
        } catch {
            return false
        }
    }

    private func refreshCookies() async {
        guard let webView else { return }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        if !cookies.isEmpty {
            let cookieHeader = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            if headers.cookie?.isEmpty ?? true {
                headers.cookie = cookieHeader
            } else if let existing = headers.cookie, !existing.contains(cookieHeader) {
                headers.cookie = existing + "; " + cookieHeader
            }
        }
    }

    private func ingestStream(urlString: String, source: String) {
        guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return
        }
        if url.absoluteString.lowercased().contains("blob:") { return }

        var kind = MediaURLDetector.kind(for: url)
        let looksMedia = MediaURLDetector.isDirectMediaURL(url) || kind != .other
        let trustedSource = ["video-element", "play", "src-setter", "fetch", "xhr"].contains(source)
        guard looksMedia || trustedSource else { return }

        if kind == .other && (source == "fetch" || source == "xhr") {
            kind = .hls
        }
        guard kind != .other || looksMedia else { return }

        let stream = VideoStream(
            url: url,
            kind: kind,
            label: MediaURLDetector.label(for: url, kind: kind),
            source: source,
            score: MediaURLDetector.score(for: url, kind: kind)
        )
        if collected[stream.id] == nil {
            collected[stream.id] = stream
            foundCount = collected.count
            statusText = "已找到 \(foundCount) 個影片來源…"
            scheduleSettleIfNeeded()
        }
    }

    private func finish(_ result: Result<ExtractionResult, Error>) {
        timeoutTask?.cancel()
        settleTask?.cancel()
        timeoutTask = nil
        settleTask = nil
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }

    private func tearDownWebView() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: StreamSnifferScript.handlerName)
        webView?.removeFromSuperview()
        hostView?.removeFromSuperview()
        webView = nil
        hostView = nil
    }

    private func shouldProbeContentType(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        if path.isEmpty || path == "/" { return false }
        if path.hasSuffix(".html") || path.hasSuffix(".htm") || path.hasSuffix(".php") || path.hasSuffix(".asp") {
            return false
        }
        return url.pathExtension.isEmpty || !["html", "htm", "php"].contains(url.pathExtension.lowercased())
    }

    private func originString(for url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host else { return nil }
        if let port = url.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }
}

extension VideoStreamExtractor: WKScriptMessageHandler {
    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        Task { @MainActor in
            self.handle(message: message)
        }
    }

    private func handle(message: WKScriptMessage) {
        guard message.name == StreamSnifferScript.handlerName else { return }
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }

        switch type {
        case "stream":
            if let url = body["url"] as? String {
                let kind = body["kind"] as? String ?? "network"
                ingestStream(urlString: url, source: kind)
            }
        case "drm":
            drmDetected = true
            statusText = "偵測到受保護的播放器…"
        case "context":
            if let title = body["title"] as? String, !title.isEmpty {
                pageTitle = title
            }
            if let referer = body["referer"] as? String, !referer.isEmpty {
                headers.referer = referer
            } else if let href = body["href"] as? String {
                headers.referer = href
            }
            if let origin = body["origin"] as? String, !origin.isEmpty {
                headers.origin = origin
            }
            if let cookie = body["cookie"] as? String, !cookie.isEmpty {
                headers.cookie = cookie
            }
            if let ua = body["userAgent"] as? String, !ua.isEmpty {
                headers.userAgent = ua
            }
        default:
            break
        }
    }
}

extension VideoStreamExtractor: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.statusText = self.collected.isEmpty ? "頁面已載入，持續尋找影片…" : "已找到 \(self.foundCount) 個影片來源…"
            if let title = webView.title, !title.isEmpty {
                self.pageTitle = title
            }
            if !self.collected.isEmpty {
                self.scheduleSettleIfNeeded()
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            if self.collected.isEmpty {
                self.finish(.failure(ExtractionError.loadFailed(error.localizedDescription)))
                self.tearDownWebView()
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            if self.collected.isEmpty {
                self.finish(.failure(ExtractionError.loadFailed(error.localizedDescription)))
                self.tearDownWebView()
            }
        }
    }
}

private extension WKHTTPCookieStore {
    func allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }
}
