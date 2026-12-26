import Foundation
import WebKit
import UIKit

@MainActor
final class VideoStreamExtractor: NSObject, ObservableObject {
    @Published private(set) var statusText: String = "準備解析影片…"
    @Published private(set) var foundCount: Int = 0
    @Published private(set) var liveStreams: [VideoStream] = []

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
    private var upgradeTask: Task<Void, Never>?
    private var cancelled = false
    private var isCompleting = false
    private var didDeliverResult = false
    private var firstCandidateAt: Date?
    private var lastMainFrameMeta: StreamEvidence?
    private var lastIFrameMeta: StreamEvidence?
    private var loadedIFrameURLs: Set<String> = []
    private let sniffTimeout: TimeInterval
    private let settleDelay: TimeInterval
    private let upgradeWindow: TimeInterval
    private let minimumSearchWindow: TimeInterval

    init(
        sniffTimeout: TimeInterval = 14,
        settleDelay: TimeInterval = 9,
        upgradeWindow: TimeInterval = 6,
        minimumSearchWindow: TimeInterval = 8.5
    ) {
        self.sniffTimeout = sniffTimeout
        self.settleDelay = settleDelay
        self.upgradeWindow = upgradeWindow
        self.minimumSearchWindow = minimumSearchWindow
        super.init()
    }

    func cancel() {
        cancelled = true
        timeoutTask?.cancel()
        settleTask?.cancel()
        upgradeTask?.cancel()
        finish(.failure(ExtractionError.cancelled))
        tearDownWebView()
    }

    func extract(from url: URL, attachingTo host: UIView? = nil) async throws -> ExtractionResult {
        attachmentView = host
        cancelled = false
        isCompleting = false
        didDeliverResult = false
        collected.removeAll()
        liveStreams = []
        drmDetected = false
        pageTitle = url.host ?? url.absoluteString
        pageURL = url
        firstCandidateAt = nil
        lastMainFrameMeta = nil
        lastIFrameMeta = nil
        loadedIFrameURLs.removeAll()
        headers = PlaybackHeaders(
            referer: url.absoluteString,
            origin: originString(for: url),
            userAgent: AppIdentity.extractionUserAgent,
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
        request.setValue(AppIdentity.extractionUserAgent, forHTTPHeaderField: "User-Agent")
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
        webView.customUserAgent = AppIdentity.extractionUserAgent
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
        request.setValue(AppIdentity.extractionUserAgent, forHTTPHeaderField: "User-Agent")
        webView.load(request)
    }

    private func handleTimeout() {
        guard continuation != nil else { return }
        Task { await self.completeFromCollected(timedOut: true) }
    }

    private func scheduleSettleIfNeeded() {
        guard !collected.isEmpty else { return }
        if firstCandidateAt == nil {
            firstCandidateAt = Date()
        }
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((self?.settleDelay ?? 2.6) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.handleSettleWindow()
        }
    }

    private func handleSettleWindow() async {
        guard continuation != nil else { return }
        let ranked = MediaURLDetector.preferredStreams(from: rankedCollectedStreams())
        guard let best = ranked.first else { return }

        if best.isHighConfidence {
            await completeFromCollected(timedOut: false)
            return
        }

        let elapsed = Date().timeIntervalSince(firstCandidateAt ?? Date())
        if best.isLowConfidence {
            statusText = "已略過可能的廣告影片，繼續尋找主影片…"
            if elapsed < max(minimumSearchWindow, sniffTimeout - 0.4) {
                scheduleSettleIfNeeded()
                return
            }
        } else if elapsed < minimumSearchWindow {
            statusText = "尚未找到高信心主影片，繼續等待串流載入…"
            scheduleSettleIfNeeded()
            return
        }

        await completeFromCollected(timedOut: false)
    }

    private func completeFromCollected(timedOut: Bool) async {
        guard continuation != nil, let pageURL, !isCompleting else { return }
        isCompleting = true

        await refreshCookies()

        var streams = rankedCollectedStreams()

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

        let preferred = MediaURLDetector.preferredStreams(from: streams)
        let ads = streams.filter { stream in
            stream.isAdSuspect && !preferred.contains(where: { $0.id == stream.id })
        }
        streams = preferred + ads
        liveStreams = streams
        didDeliverResult = true

        let result = ExtractionResult(
            pageURL: pageURL,
            pageTitle: pageTitle,
            streams: streams,
            headers: headers,
            drmDetected: drmDetected
        )
        finish(.success(result))
        beginUpgradeWindow()
    }

    private func beginUpgradeWindow() {
        upgradeTask?.cancel()
        upgradeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((self?.upgradeWindow ?? 6) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.finishUpgradeWindow()
        }
    }

    private func finishUpgradeWindow() async {
        await refreshLiveStreams()
        tearDownWebView()
    }

    private func refreshLiveStreams() async {
        var streams = rankedCollectedStreams()
        if streams.contains(where: { $0.kind == .hls }) {
            streams = await filterOutFairPlay(streams)
        }
        let preferred = MediaURLDetector.preferredStreams(from: streams)
        let ads = streams.filter(\.isAdSuspect)
        liveStreams = preferred + ads.filter { ad in !preferred.contains(where: { $0.id == ad.id }) }
        foundCount = liveStreams.filter { !$0.isAdSuspect }.count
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

        var mergedEvidence = evidence
        if source != "video-element" && source != "play" && source != "src-setter" {
            if evidence.inIFrame, let lastIFrameMeta {
                mergedEvidence.merge(lastIFrameMeta)
            }
        }

        let existing = collected[url.absoluteString]
        let isNew = existing == nil
        if let current = existing {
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

        publishFoundCount()
        if didDeliverResult {
            Task { await self.refreshLiveStreams() }
        } else if isNew || settleTask == nil {
            scheduleSettleIfNeeded()
        }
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

    private func rankedCollectedStreams() -> [VideoStream] {
        Array(collected.values)
            .filter { MediaURLDetector.isPlayableByAVPlayer($0.url) }
            .sorted { $0.score > $1.score }
    }

    private func publishFoundCount() {
        let playable = rankedCollectedStreams()
        let mainCount = playable.filter { !$0.isAdSuspect }.count
        foundCount = mainCount > 0 ? mainCount : playable.count
        if playable.contains(where: { $0.isAdSuspect }) && mainCount == 0 {
            statusText = "找到可能的廣告影片，繼續尋找主影片…"
        } else if foundCount > 0 {
            statusText = "已找到 \(foundCount) 個影片來源…"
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
        upgradeTask?.cancel()
        upgradeTask = nil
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

    private func considerPlayerIFrame(_ raw: String) {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return }
        let absolute = url.absoluteString
        guard !loadedIFrameURLs.contains(absolute) else { return }
        let lowered = absolute.lowercased()
        let looksPlayer = lowered.contains("embed") || lowered.contains("player") || lowered.contains("video") || MediaURLDetector.isDirectMediaURL(url)
        guard looksPlayer else { return }
        loadedIFrameURLs.insert(absolute)
        if MediaURLDetector.isDirectMediaURL(url) {
            ingestStream(urlString: absolute, source: "iframe", evidence: .empty, referer: pageURL?.absoluteString, origin: originString(for: url))
            return
        }
        guard collected.values.filter({ !$0.isAdSuspect }).isEmpty else { return }
        statusText = "正在檢查頁面內的影片播放器…"
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(AppIdentity.extractionUserAgent, forHTTPHeaderField: "User-Agent")
        if let referer = headers.referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        webView?.load(request)
    }

    private func originString(for url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host else { return nil }
        if let port = url.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    private func evidence(from body: [String: Any]) -> StreamEvidence {
        let quality = doubleValue(body["quality"])
        return StreamEvidence(
            renderedWidth: doubleValue(body["width"]),
            renderedHeight: doubleValue(body["height"]),
            videoWidth: doubleValue(body["videoWidth"]),
            videoHeight: doubleValue(body["videoHeight"]) ?? quality,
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
                ingestStream(
                    urlString: url,
                    source: kind,
                    evidence: evidence(from: body),
                    referer: (body["frameHref"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    origin: (body["frameOrigin"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                )
            }
        case "video-meta":
            applyBlobVideoMeta(evidence(from: body))
        case "iframe":
            if let url = body["url"] as? String {
                considerPlayerIFrame(url)
            }
        case "drm":
            drmDetected = true
            statusText = "偵測到受保護的播放器…"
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
                if let cookie = body["cookie"] as? String, !cookie.isEmpty {
                    headers.cookie = cookie
                }
                if let ua = body["userAgent"] as? String, !ua.isEmpty {
                    headers.userAgent = ua
                }
            } else if let cookie = body["cookie"] as? String, !cookie.isEmpty {
                if headers.cookie?.isEmpty ?? true {
                    headers.cookie = cookie
                }
            }
        default:
            break
        }
    }
}

extension VideoStreamExtractor: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.statusText = self.collected.isEmpty ? "頁面已載入，持續尋找影片…" : self.statusText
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
