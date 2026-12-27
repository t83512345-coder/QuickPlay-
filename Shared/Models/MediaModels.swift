import Foundation

enum StreamKind: String, Codable {
    case hls
    case mp4
    case mov
    case other
}

struct StreamEvidence: Equatable, Hashable {
    var renderedWidth: Double?
    var renderedHeight: Double?
    var videoWidth: Double?
    var videoHeight: Double?
    var duration: Double?
    var muted: Bool?
    var loop: Bool?
    var autoplay: Bool?
    var controls: Bool?
    var adContext: Bool
    var inIFrame: Bool
    var frameHref: String?

    static let empty = StreamEvidence(
        renderedWidth: nil,
        renderedHeight: nil,
        videoWidth: nil,
        videoHeight: nil,
        duration: nil,
        muted: nil,
        loop: nil,
        autoplay: nil,
        controls: nil,
        adContext: false,
        inIFrame: false,
        frameHref: nil
    )

    var displayWidth: Double {
        max(renderedWidth ?? 0, videoWidth ?? 0)
    }

    var displayHeight: Double {
        max(renderedHeight ?? 0, videoHeight ?? 0)
    }

    var hasKnownSize: Bool {
        displayWidth > 1 && displayHeight > 1
    }

    mutating func merge(_ other: StreamEvidence) {
        renderedWidth = maxOptional(renderedWidth, other.renderedWidth)
        renderedHeight = maxOptional(renderedHeight, other.renderedHeight)
        videoWidth = maxOptional(videoWidth, other.videoWidth)
        videoHeight = maxOptional(videoHeight, other.videoHeight)
        if let otherDuration = other.duration, otherDuration.isFinite, otherDuration > 0 {
            duration = max(duration ?? 0, otherDuration)
        }
        muted = other.muted ?? muted
        loop = other.loop ?? loop
        autoplay = other.autoplay ?? autoplay
        controls = other.controls ?? controls
        adContext = adContext || other.adContext
        inIFrame = inIFrame || other.inIFrame
        if frameHref == nil || frameHref?.isEmpty == true {
            frameHref = other.frameHref
        }
    }

    private func maxOptional(_ lhs: Double?, _ rhs: Double?) -> Double? {
        switch (lhs, rhs) {
        case let (left?, right?):
            return max(left, right)
        case let (left?, nil):
            return left
        case let (nil, right?):
            return right
        default:
            return nil
        }
    }
}

struct VideoStream: Identifiable, Equatable, Hashable {
    let id: String
    let url: URL
    let kind: StreamKind
    let label: String
    let source: String
    let score: Int
    let evidence: StreamEvidence
    let isAdSuspect: Bool
    let referer: String?
    let origin: String?

    init(
        url: URL,
        kind: StreamKind,
        label: String,
        source: String,
        score: Int,
        evidence: StreamEvidence = .empty,
        isAdSuspect: Bool = false,
        referer: String? = nil,
        origin: String? = nil
    ) {
        self.id = url.absoluteString
        self.url = url
        self.kind = kind
        self.label = label
        self.source = source
        self.score = score
        self.evidence = evidence
        self.isAdSuspect = isAdSuspect
        self.referer = referer
        self.origin = origin
    }

    var host: String {
        url.host ?? url.absoluteString
    }

    var isLowConfidence: Bool {
        if isAdSuspect { return true }
        if let duration = evidence.duration, duration > 0, duration < 45 { return true }
        if evidence.muted == true && evidence.loop == true { return true }
        if evidence.hasKnownSize && evidence.displayWidth < 220 && evidence.displayHeight < 140 { return true }
        if evidence.adContext { return true }
        return score < 640
    }

    var isHighConfidence: Bool {
        if isAdSuspect || evidence.adContext { return false }
        if kind == .hls && score >= 820 { return true }
        if let duration = evidence.duration, duration >= 45, score >= 720 { return true }
        if evidence.controls == true, let duration = evidence.duration, duration >= 60 { return true }
        if evidence.displayWidth >= 280, let duration = evidence.duration, duration >= 45 { return true }
        return score >= 880
    }

    var kindLabel: String {
        switch kind {
        case .hls: return "HLS"
        case .mp4: return "MP4"
        case .mov: return "MOV"
        case .other: return "媒體"
        }
    }

    var detailLine: String {
        var parts: [String] = [kindLabel]
        if evidence.displayWidth > 1, evidence.displayHeight > 1 {
            parts.append("\(Int(evidence.displayWidth.rounded()))×\(Int(evidence.displayHeight.rounded()))")
        }
        if let duration = evidence.duration, duration.isFinite, duration > 0 {
            parts.append(TimeFormatting.clock(duration))
        }
        parts.append(host)
        if isAdSuspect {
            parts.append("疑似廣告")
        }
        return parts.joined(separator: " · ")
    }

    func replacingScore(_ newScore: Int, label newLabel: String? = nil, evidence newEvidence: StreamEvidence? = nil, isAdSuspect newAd: Bool? = nil) -> VideoStream {
        VideoStream(
            url: url,
            kind: kind,
            label: newLabel ?? label,
            source: source,
            score: newScore,
            evidence: newEvidence ?? evidence,
            isAdSuspect: newAd ?? isAdSuspect,
            referer: referer,
            origin: origin
        )
    }
}

struct PlaybackHeaders: Equatable {
    var referer: String?
    var origin: String?
    var userAgent: String
    var cookie: String?

    static let `default` = PlaybackHeaders(
        referer: nil,
        origin: nil,
        userAgent: AppIdentity.chromeUserAgent,
        cookie: nil
    )

    var avURLAssetOptions: [String: Any] {
        var fields: [String: String] = [
            "User-Agent": userAgent
        ]
        if let referer, !referer.isEmpty {
            fields["Referer"] = referer
        }
        if let origin, !origin.isEmpty {
            fields["Origin"] = origin
        }
        if let cookie, !cookie.isEmpty {
            fields["Cookie"] = cookie
        }
        return ["AVURLAssetHTTPHeaderFieldsKey": fields]
    }

    func applying(stream: VideoStream) -> PlaybackHeaders {
        var copy = self
        if let referer = stream.referer, !referer.isEmpty {
            copy.referer = referer
        }
        if let origin = stream.origin, !origin.isEmpty {
            copy.origin = origin
        }
        return copy
    }
}

struct ExtractionResult: Equatable {
    var pageURL: URL
    var pageTitle: String
    var streams: [VideoStream]
    var headers: PlaybackHeaders
    var drmDetected: Bool

    var bestStream: VideoStream? {
        MediaURLDetector.preferredStreams(from: streams).first
    }

    var playableStreams: [VideoStream] {
        MediaURLDetector.preferredStreams(from: streams)
    }
}

enum ExtractionError: LocalizedError, Equatable {
    case invalidURL
    case cancelled
    case drmProtected
    case noPlayableStream
    case timeout
    case loadFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "網址無效，請確認後再試一次。"
        case .cancelled:
            return "已取消載入。"
        case .drmProtected:
            return "此影片使用 FairPlay 等數位版權保護（DRM），QuickPlay 無法播放。請回到 Chrome 繼續觀看。"
        case .noPlayableStream:
            return "找不到可播放的影片。此頁面可能使用了受保護的播放器，或影片尚未載入完成。"
        case .timeout:
            return "解析影片逾時。請確認網路後重試，或改用主 App 完整模式。"
        case .loadFailed(let message):
            return "無法載入頁面：\(message)"
        }
    }
}

enum MediaURLDetector {
    private static let mediaExtensions: Set<String> = [
        "mp4", "m4v", "mov", "m3u8", "m3u", "ts", "aac", "mp3", "m4a"
    ]

    private static let hardAdHosts: [String] = [
        "doubleclick.net",
        "googlesyndication.com",
        "googleadservices.com",
        "adservice.google.",
        "adnxs.com",
        "exoclick.com",
        "juicyads.com",
        "trafficjunky.com",
        "trafficjunky.net",
        "tsyndicate.com",
        "popads.net",
        "popcash.net",
        "taboola.com",
        "outbrain.com",
        "adform.net",
        "2mdn.net",
        "moatads.com",
        "amazon-adsystem.com",
        "adskeeper.com",
        "mgid.com",
        "revcontent.com",
        "adsafeprotected.com",
        "innity.com",
        "adcolony.com",
        "advertising.com",
        "adsymptotic.com",
        "adsrvr.org",
        "ad-delivery.net",
        "adserver",
        "adsystem"
    ]

    private static let adURLTokens: [String] = [
        "doubleclick",
        "googlesyndication",
        "adservice",
        "googleads",
        "vast",
        "vpaid",
        "preroll",
        "pre-roll",
        "outstream",
        "exoclick",
        "juicyads",
        "trafficjunky",
        "tsyndicate",
        "popads",
        "adnxs",
        "taboola",
        "outbrain",
        "/ads/",
        "/ad/",
        "/adserver",
        "ad_break",
        "adbreak",
        "advert",
        "sponsor"
    ]

    private static let weakAdTokens: [String] = [
        "banner",
        "promo",
        "sidebar",
        "widget"
    ]

    static func isDirectMediaURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if mediaExtensions.contains(ext) {
            return true
        }
        let absolute = url.absoluteString.lowercased()
        if absolute.contains(".m3u8") || absolute.contains(".mp4") || absolute.contains(".m4v") {
            return true
        }
        return false
    }

    static func kind(for url: URL) -> StreamKind {
        let absolute = url.absoluteString.lowercased()
        if absolute.contains(".m3u8") || absolute.contains("mpegurl") {
            return .hls
        }
        if absolute.contains(".mp4") || absolute.contains(".m4v") {
            return .mp4
        }
        if absolute.contains(".mov") {
            return .mov
        }
        switch url.pathExtension.lowercased() {
        case "m3u8", "m3u": return .hls
        case "mp4", "m4v": return .mp4
        case "mov": return .mov
        default: return .other
        }
    }

    static func isPlayableByAVPlayer(_ url: URL) -> Bool {
        switch kind(for: url) {
        case .hls, .mp4, .mov:
            return true
        case .other:
            let ext = url.pathExtension.lowercased()
            return ["ts", "aac", "mp3", "m4a"].contains(ext)
        }
    }

    static func isHardAdURL(_ url: URL) -> Bool {
        let absolute = url.absoluteString.lowercased()
        let host = (url.host ?? "").lowercased()
        if hardAdHosts.contains(where: { host.contains($0) || absolute.contains($0) }) {
            return true
        }
        return false
    }

    static func isLikelyAdURL(_ url: URL) -> Bool {
        if isHardAdURL(url) { return true }
        let absolute = url.absoluteString.lowercased()
        if adURLTokens.contains(where: { absolute.contains($0) }) {
            return true
        }
        return false
    }

    static func label(for url: URL, kind: StreamKind, evidence: StreamEvidence = .empty, isAdSuspect: Bool = false) -> String {
        let absolute = url.absoluteString.lowercased()
        var quality = ""
        let pixelHeight = Int((evidence.videoHeight ?? evidence.renderedHeight ?? 0).rounded())
        if pixelHeight >= 2000 || absolute.contains("2160") || absolute.contains("4k") {
            quality = "2160p"
        } else if pixelHeight >= 1000 || absolute.contains("1080") {
            quality = "1080p"
        } else if pixelHeight >= 700 || absolute.contains("720") {
            quality = "720p"
        } else if pixelHeight >= 460 || absolute.contains("480") {
            quality = "480p"
        } else if pixelHeight >= 340 || absolute.contains("360") {
            quality = "360p"
        }

        let base: String
        switch kind {
        case .hls:
            base = quality.isEmpty ? "HLS 串流" : "HLS \(quality)"
        case .mp4:
            base = quality.isEmpty ? "MP4 影片" : "MP4 \(quality)"
        case .mov:
            base = quality.isEmpty ? "MOV 影片" : "MOV \(quality)"
        case .other:
            base = url.lastPathComponent.isEmpty ? "媒體串流" : url.lastPathComponent
        }
        return isAdSuspect ? "\(base)（疑似廣告）" : base
    }

    static func score(for url: URL, kind: StreamKind, evidence: StreamEvidence = .empty, source: String = "") -> Int {
        var value: Int
        switch kind {
        case .hls: value = 920
        case .mp4: value = 700
        case .mov: value = 650
        case .other: value = 200
        }

        let absolute = url.absoluteString.lowercased()
        if absolute.contains("master") || absolute.contains("playlist") || absolute.contains("index.m3u8") {
            value += 50
        }
        if absolute.contains("2160") || absolute.contains("4k") { value += 50 }
        else if absolute.contains("1080") { value += 40 }
        else if absolute.contains("720") { value += 30 }
        else if absolute.contains("480") { value += 20 }
        else if absolute.contains("360") { value += 10 }

        if absolute.contains("preview") || absolute.contains("trailer") || absolute.contains("sprite") {
            value -= 80
        }

        if isHardAdURL(url) {
            value -= 900
        } else if isLikelyAdURL(url) {
            value -= 520
        } else if weakAdTokens.contains(where: { absolute.contains($0) }) {
            value -= 90
        }

        if source == "video-element" || source == "play" || source == "src-setter" {
            value += 25
        }

        if evidence.inIFrame && !evidence.adContext {
            value += 35
        }

        if evidence.hasKnownSize {
            let area = evidence.displayWidth * evidence.displayHeight
            if evidence.displayWidth >= 480 || evidence.displayHeight >= 270 || area >= 120_000 {
                value += 110
            } else if evidence.displayWidth >= 300 || evidence.displayHeight >= 180 {
                value += 55
            } else if evidence.displayWidth < 220 && evidence.displayHeight < 140 {
                value -= 220
            } else if evidence.displayWidth < 280 && evidence.displayHeight < 180 {
                value -= 120
            }
        }

        let pixelHeight = evidence.videoHeight ?? 0
        if pixelHeight >= 1000 { value += 40 }
        else if pixelHeight >= 700 { value += 25 }
        else if pixelHeight > 0 && pixelHeight < 240 { value -= 70 }

        if let duration = evidence.duration, duration.isFinite, duration > 0 {
            if duration >= 180 {
                value += 120
            } else if duration >= 45 {
                value += 80
            } else if duration < 20 {
                value -= 240
            } else if duration < 45 {
                value -= 170
            }
        }

        if evidence.controls == true {
            value += 45
        }
        if evidence.muted == true && evidence.loop == true {
            value -= 180
        } else if evidence.muted == true && evidence.autoplay == true && evidence.controls != true {
            value -= 110
        }
        if evidence.adContext {
            value -= 260
        }

        return value
    }

    static func isAdSuspect(url: URL, evidence: StreamEvidence, score: Int) -> Bool {
        if isHardAdURL(url) || isLikelyAdURL(url) || evidence.adContext {
            return true
        }
        if evidence.muted == true && evidence.loop == true && (evidence.duration ?? 0) > 0 && (evidence.duration ?? 0) < 45 {
            return true
        }
        if evidence.hasKnownSize,
           evidence.displayWidth < 220,
           evidence.displayHeight < 140,
           (evidence.duration ?? 0) > 0,
           (evidence.duration ?? 0) < 45 {
            return true
        }
        return score < 420
    }

    static func preferredStreams(from streams: [VideoStream]) -> [VideoStream] {
        let playable = streams.filter { isPlayableByAVPlayer($0.url) }
        let nonAds = playable.filter { !$0.isAdSuspect }
        let pool = nonAds.isEmpty ? playable : nonAds
        return pool.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.url.absoluteString < rhs.url.absoluteString
        }
    }

    static func rankedForPicker(from streams: [VideoStream]) -> (primary: [VideoStream], ads: [VideoStream]) {
        let sorted = streams.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.url.absoluteString < rhs.url.absoluteString
        }
        return (
            primary: sorted.filter { !$0.isAdSuspect },
            ads: sorted.filter(\.isAdSuspect)
        )
    }
}

struct PlaybackRequest: Equatable {
    var pageURL: URL
    var startAt: Double?
    var source: String
    var enableAISubtitles: Bool = false
    var preferredStreamURL: URL? = nil
    var referer: String? = nil
    var preferInteractiveCapture: Bool = false
}
