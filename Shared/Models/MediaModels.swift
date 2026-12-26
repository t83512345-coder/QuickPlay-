import Foundation

enum StreamKind: String, Codable {
    case hls
    case mp4
    case mov
    case other
}

struct VideoStream: Identifiable, Equatable, Hashable {
    let id: String
    let url: URL
    let kind: StreamKind
    let label: String
    let source: String
    let score: Int

    init(url: URL, kind: StreamKind, label: String, source: String, score: Int) {
        self.id = url.absoluteString
        self.url = url
        self.kind = kind
        self.label = label
        self.source = source
        self.score = score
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
}

struct ExtractionResult: Equatable {
    var pageURL: URL
    var pageTitle: String
    var streams: [VideoStream]
    var headers: PlaybackHeaders
    var drmDetected: Bool

    var bestStream: VideoStream? {
        streams.sorted { $0.score > $1.score }.first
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

    static func label(for url: URL, kind: StreamKind) -> String {
        let absolute = url.absoluteString.lowercased()
        let quality: String
        if absolute.contains("2160") || absolute.contains("4k") {
            quality = "2160p"
        } else if absolute.contains("1080") {
            quality = "1080p"
        } else if absolute.contains("720") {
            quality = "720p"
        } else if absolute.contains("480") {
            quality = "480p"
        } else if absolute.contains("360") {
            quality = "360p"
        } else {
            quality = ""
        }

        switch kind {
        case .hls:
            return quality.isEmpty ? "HLS 串流" : "HLS \(quality)"
        case .mp4:
            return quality.isEmpty ? "MP4 影片" : "MP4 \(quality)"
        case .mov:
            return quality.isEmpty ? "MOV 影片" : "MOV \(quality)"
        case .other:
            return url.lastPathComponent.isEmpty ? "媒體串流" : url.lastPathComponent
        }
    }

    static func score(for url: URL, kind: StreamKind) -> Int {
        var value: Int
        switch kind {
        case .hls: value = 900
        case .mp4: value = 700
        case .mov: value = 650
        case .other: value = 200
        }

        let absolute = url.absoluteString.lowercased()
        if absolute.contains("master") || absolute.contains("playlist") || absolute.contains("index.m3u8") {
            value += 40
        }
        if absolute.contains("2160") || absolute.contains("4k") { value += 50 }
        else if absolute.contains("1080") { value += 40 }
        else if absolute.contains("720") { value += 30 }
        else if absolute.contains("480") { value += 20 }
        else if absolute.contains("360") { value += 10 }

        if absolute.contains("preview") || absolute.contains("trailer") || absolute.contains("sprite") {
            value -= 80
        }
        return value
    }
}

struct PlaybackRequest: Equatable {
    var pageURL: URL
    var startAt: Double?
    var source: String
}
