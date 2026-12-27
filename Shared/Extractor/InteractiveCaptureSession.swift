import Foundation
import WebKit
import UIKit

@MainActor
final class InteractiveCaptureSession: NSObject, ObservableObject {
    @Published private(set) var pageTitle: String = ""
    @Published private(set) var currentURL: URL?
    @Published private(set) var statusText: String = "請在網頁中關閉彈窗或點擊播放，QuickPlay 會即時偵測影片串流。"
    @Published private(set) var liveStreams: [VideoStream] = []
    @Published private(set) var headers = PlaybackHeaders.default
    @Published private(set) var drmDetected = false
    @Published var autoTakeover = false

    let pageURL: URL
    private(set) var webView: WKWebView?

    private var collected: [String: VideoStream] = [:]
    private var lastMainFrameMeta: StreamEvidence?
    private var lastIFrameMeta: StreamEvidence?
    private var cookieRefreshTask: Task<Void, Never>?

    init(pageURL: URL) {
        self.pageURL = pageURL
        self.currentURL = pageURL
        self.pageTitle = pageURL.host ?? pageURL.absoluteString
        self.headers = PlaybackHeaders(
            referer: pageURL.absoluteString,
            origin: WebCookieSupport.originString(for: pageURL),
            userAgent: AppIdentity.safariUserAgent,
            cookie: nil
        )
        super.init()
    }

    var preferredStreams: [VideoStream] {
        MediaURLDetector.preferredStreams(from: liveStreams)
    }

    var bestNonAdStream: VideoStream? {
        preferredStreams.first(where: { !$0.isAdSuspect }) ?? preferredStreams.first
    }

    func makeWebView() -> WKWebView {
        if let webView {
            return webView
        }

        let controller = WKUserContentController()
        controller.add(self, name: StreamSnifferScript.handlerName)
        let script = WKUserScript(
            source: StreamSnifferScript.source(interactive: true),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        controller.addUserScript(script)

        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = AppIdentity.safariUserAgent
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        self.webView = webView

        var request = URLRequest(url: pageURL, timeoutInterval: 30)
        request.setValue(AppIdentity.safariUserAgent, forHTTPHeaderField: "User-Agent")
        webView.load(request)
        return webView
    }

    func reload() {
        collected.removeAll()
        liveStreams = []
        drmDetected = false
        statusText = "正在重新載入網頁…"
        webView?.reload()
    }

    func goBack() {
        webView?.goBack()
    }

    func snapshotForPlayback() async -> ExtractionResult {
        await refreshCookies()
        let streams = rankedStreams()
        return ExtractionResult(
            pageURL: currentURL ?? pageURL,
            pageTitle: pageTitle,
            streams: streams,
            headers: headers,
            drmDetected: drmDetected
        )
    }

    func tearDown() {
        cookieRefreshTask?.cancel()
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: StreamSnifferScript.handlerName)
        webView = nil
    }

    private func rankedStreams() -> [VideoStream] {
        let playable = Array(collected.values)
            .filter { MediaURLDetector.isPlayableByAVPlayer($0.url) }
            .sorted { $0.score > $1.score }
        let preferred = MediaURLDetector.preferredStreams(from: playable)
        let ads = playable.filter { stream in
            stream.isAdSuspect && !preferred.contains(where: { $0.id == stream.id })
        }
        return preferred + ads
    }

    private func publishStreams() {
        liveStreams = rankedStreams()
        let mainCount = liveStreams.filter { !$0.isAdSuspect }.count
        if drmDetected && mainCount == 0 {
            statusText = "偵測到受保護播放器。若畫面可播放，仍可能無法被 QuickPlay 接管。"
        } else if mainCount > 0 {
            statusText = "偵測到 \(mainCount) 個影片串流，可接管播放。"
        } else if liveStreams.contains(where: \.isAdSuspect) {
            statusText = "目前只偵測到疑似廣告影片，請繼續點擊主影片播放。"
        } else {
            statusText = "請在網頁中關閉彈窗或點擊播放，QuickPlay 會即時偵測影片串流。"
        }
    }

    private func refreshCookies() async {
        guard let webView else { return }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        if let header = WebCookieSupport.cookieHeader(from: cookies) {
            headers.cookie = header
        }
        if let current = webView.url?.absoluteString, !current.isEmpty {
            headers.referer = current
            currentURL = webView.url
        }
        headers.userAgent = AppIdentity.safariUserAgent
        if headers.origin == nil, let url = webView.url {
            headers.origin = WebCookieSupport.originString(for: url)
        }
    }

    private func scheduleCookieRefresh() {
        cookieRefreshTask?.cancel()
        cookieRefreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            await self?.refreshCookies()
        }
    }

    private func ingestStream(
        urlString: String,
        source: String,
        evidence: StreamEvidence,
        referer: String?,
        origin: String?
    ) {
        guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return
        }
        if url.absoluteString.lowercased().contains("blob:") { return }

        var kind = MediaURLDetector.kind(for: url)
        let looksMedia = MediaURLDetector.isDirectMediaURL(url) || kind != .other
        let trustedSource = ["video-element", "play", "src-setter", "fetch", "xhr", "script", "meta", "ldjson"].contains(source)
        guard looksMedia || trustedSource else { return }

        if kind == .other && ["fetch", "xhr", "script", "meta", "ldjson"].contains(source) {
            kind = url.absoluteString.lowercased().contains("mp4") ? .mp4 : .hls
        }
        guard kind != .other || looksMedia else { return }
        guard MediaURLDetector.isPlayableByAVPlayer(url) || kind != .other else { return }

        var mergedEvidence = evidence
        if source != "video-element" && source != "play" && source != "src-setter" {
            if evidence.inIFrame, let lastIFrameMeta {
                mergedEvidence.merge(lastIFrameMeta)
            }
        }

        if let current = collected[url.absoluteString] {
            var nextEvidence = current.evidence
            nextEvidence.merge(mergedEvidence)
            let score = MediaURLDetector.score(for: url, kind: kind, evidence: nextEvidence, source: current.source == "network" ? source : current.source)
            let ad = MediaURLDetector.isAdSuspect(url: url, evidence: nextEvidence, score: score)
            collected[url.absoluteString] = VideoStream(
                url: url,
                kind: kind,
                label: MediaURLDetector.label(for: url, kind: kind, evidence: nextEvidence, isAdSuspect: ad),
                source: preferredSource(current.source, source),
                score: score,
                evidence: nextEvidence,
                isAdSuspect: ad,
                referer: current.referer ?? referer,
                origin: current.origin ?? origin
            )
        } else {
            let score = MediaURLDetector.score(for: url, kind: kind, evidence: mergedEvidence, source: source)
            let ad = MediaURLDetector.isAdSuspect(url: url, evidence: mergedEvidence, score: score)
            collected[url.absoluteString] = VideoStream(
                url: url,
                kind: kind,
                label: MediaURLDetector.label(for: url, kind: kind, evidence: mergedEvidence, isAdSuspect: ad),
                source: source,
                score: score,
                evidence: mergedEvidence,
                isAdSuspect: ad,
                referer: referer,
                origin: origin
            )
        }

        publishStreams()
        scheduleCookieRefresh()
    }

    private func applyBlobVideoMeta(_ evidence: StreamEvidence) {
        if evidence.inIFrame {
            var current = lastIFrameMeta ?? .empty
            current.merge(evidence)
            lastIFrameMeta = current
        } else {
            var current = lastMainFrameMeta ?? .empty
            current.merge(evidence)
            lastMainFrameMeta = current
        }

        let candidates = collected.values.filter { stream in
            stream.evidence.inIFrame == evidence.inIFrame || stream.source == "fetch" || stream.source == "xhr" || stream.source == "network"
        }
        guard let target = pickBlobAssociationTarget(from: Array(candidates), evidence: evidence) else { return }
        ingestStream(
            urlString: target.url.absoluteString,
            source: target.source,
            evidence: evidence,
            referer: target.referer,
            origin: target.origin
        )
    }

    private func pickBlobAssociationTarget(from streams: [VideoStream], evidence: StreamEvidence) -> VideoStream? {
        let sameFrame = streams.filter { $0.evidence.inIFrame == evidence.inIFrame || $0.evidence.frameHref == evidence.frameHref }
        let pool = sameFrame.isEmpty ? streams : sameFrame
        if evidence.adContext || ((evidence.duration ?? 0) > 0 && (evidence.duration ?? 0) < 45 && evidence.muted == true) {
            return pool.filter { $0.kind == .mp4 || $0.isAdSuspect }.sorted { $0.score < $1.score }.first
        }
        return pool.sorted { lhs, rhs in
            if lhs.kind == .hls && rhs.kind != .hls { return true }
            if rhs.kind == .hls && lhs.kind != .hls { return false }
            return lhs.score > rhs.score
        }.first
    }

    private func preferredSource(_ current: String, _ incoming: String) -> String {
        let rank = ["video-element": 5, "play": 4, "src-setter": 3, "fetch": 2, "xhr": 2, "network": 1]
        return (rank[incoming] ?? 0) >= (rank[current] ?? 0) ? incoming : current
    }

    private func evidence(from body: [String: Any]) -> StreamEvidence {
        StreamEvidence(
            renderedWidth: doubleValue(body["width"]),
            renderedHeight: doubleValue(body["height"]),
            videoWidth: doubleValue(body["videoWidth"]),
            videoHeight: doubleValue(body["videoHeight"]) ?? doubleValue(body["quality"]),
            duration: doubleValue(body["duration"]),
            muted: boolValue(body["muted"]),
            loop: boolValue(body["loop"]),
            autoplay: boolValue(body["autoplay"]),
            controls: boolValue(body["controls"]),
            adContext: boolValue(body["adContext"]) ?? false,
            inIFrame: boolValue(body["inIFrame"]) ?? false,
            frameHref: body["frameHref"] as? String
        )
    }

    private func doubleValue(_ raw: Any?) -> Double? {
        if let value = raw as? Double { return value }
        if let value = raw as? Int { return Double(value) }
        if let value = raw as? NSNumber { return value.doubleValue }
        if let value = raw as? String { return Double(value) }
        return nil
    }

    private func boolValue(_ raw: Any?) -> Bool? {
        if let value = raw as? Bool { return value }
        if let value = raw as? NSNumber { return value.boolValue }
        if let value = raw as? String {
            let lowered = value.lowercased()
            if ["true", "1", "yes"].contains(lowered) { return true }
            if ["false", "0", "no"].contains(lowered) { return false }
        }
        return nil
    }
}

extension InteractiveCaptureSession: WKScriptMessageHandler {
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
                ingestStream(
                    urlString: url,
                    source: body["kind"] as? String ?? "network",
                    evidence: evidence(from: body),
                    referer: (body["frameHref"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    origin: (body["frameOrigin"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                )
            }
        case "video-meta":
            applyBlobVideoMeta(evidence(from: body))
        case "iframe":
            break
        case "drm":
            drmDetected = true
            publishStreams()
        case "context":
            let inIFrame = boolValue(body["inIFrame"]) ?? false
            if !inIFrame {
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
                if let cookie = body["cookie"] as? String, !cookie.isEmpty, headers.cookie?.isEmpty ?? true {
                    headers.cookie = cookie
                }
                if let ua = body["userAgent"] as? String, !ua.isEmpty {
                    headers.userAgent = ua
                }
            }
        default:
            break
        }
    }
}

extension InteractiveCaptureSession: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            if let title = webView.title, !title.isEmpty {
                self.pageTitle = title
            }
            self.currentURL = webView.url
            await self.refreshCookies()
            self.publishStreams()
        }
    }
}

extension InteractiveCaptureSession: WKUIDelegate {
    nonisolated func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            Task { @MainActor in
                webView.load(URLRequest(url: url))
            }
        }
        return nil
    }
}
