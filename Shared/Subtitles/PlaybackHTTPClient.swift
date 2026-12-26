import Foundation

/// Downloads playlist and media bytes with the same HTTP headers AVURLAsset uses for playback.
enum PlaybackHTTPClient {
    static func download(
        _ url: URL,
        headers: PlaybackHeaders,
        range: ClosedRange<Int>? = nil
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.cachePolicy = .reloadIgnoringLocalCacheData
        apply(headers, to: &request)
        if let range {
            request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        }

        let (data, response) = try await SessionBox.shared.data(for: request, headers: headers)
        if let http = response as? HTTPURLResponse {
            let ok = (200...299).contains(http.statusCode) || http.statusCode == 206
            if !ok {
                throw SubtitleRuntimeError.audioUnavailable(
                    "下載音訊失敗（HTTP \(http.statusCode)）：\(shortURL(url))"
                )
            }
        }
        if data.isEmpty {
            throw SubtitleRuntimeError.audioUnavailable("下載音訊得到空白回應：\(shortURL(url))")
        }
        return data
    }

    static func downloadText(_ url: URL, headers: PlaybackHeaders) async throws -> String {
        let data = try await download(url, headers: headers)
        if let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
            return text
        }
        throw SubtitleRuntimeError.audioUnavailable("無法讀取播放清單：\(shortURL(url))")
    }

    static func apply(_ headers: PlaybackHeaders, to request: inout URLRequest) {
        request.setValue(headers.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        if let referer = headers.referer, !referer.isEmpty {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        if let origin = headers.origin, !origin.isEmpty {
            request.setValue(origin, forHTTPHeaderField: "Origin")
        }
        if let cookie = headers.cookie, !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
    }

    private static func shortURL(_ url: URL) -> String {
        let text = url.absoluteString
        if text.count <= 80 { return text }
        return String(text.prefix(77)) + "…"
    }
}

private final class SessionBox: NSObject, URLSessionTaskDelegate {
    static let shared = SessionBox()

    private let lock = NSLock()
    private var headersByTask: [Int: PlaybackHeaders] = [:]
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func data(for request: URLRequest, headers: PlaybackHeaders) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: (data ?? Data(), response ?? URLResponse()))
            }
            lock.lock()
            headersByTask[task.taskIdentifier] = headers
            lock.unlock()
            task.resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        let headers = headersByTask[task.taskIdentifier]
        lock.unlock()
        var redirected = request
        if let headers {
            PlaybackHTTPClient.apply(headers, to: &redirected)
        }
        completionHandler(redirected)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        headersByTask.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
    }
}
