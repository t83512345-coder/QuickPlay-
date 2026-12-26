import AVFoundation
import CommonCrypto
import Foundation

struct ExtractedAudioWindow {
    var buffer: AVAudioPCMBuffer
    var start: Double
    var duration: Double
}

enum MediaAudioExtractor {
    static func extractProgressiveWindow(
        url: URL,
        headers: PlaybackHeaders,
        start: Double,
        duration: Double
    ) async throws -> ExtractedAudioWindow {
        let asset = AVURLAsset(url: url, options: headers.avURLAssetOptions)
        if try await assetHasProtectedContent(asset) {
            throw SubtitleRuntimeError.drmProtected
        }
        let windowStart = max(0, start)
        let buffer = try await readPCM(asset: asset, start: windowStart, duration: duration)
        return ExtractedAudioWindow(buffer: buffer, start: windowStart, duration: duration)
    }

    static func extractHLSWindow(
        playlistURL: URL,
        headers: PlaybackHeaders,
        start: Double,
        duration: Double
    ) async throws -> ExtractedAudioWindow {
        let resolved = try await resolveMediaPlaylist(from: playlistURL, headers: headers)
        if resolved.isDRM {
            throw SubtitleRuntimeError.drmProtected
        }
        guard !resolved.segments.isEmpty else {
            throw SubtitleRuntimeError.audioUnavailable("無法解析 HLS 播放清單，暫時不能擷取音訊。")
        }

        let windowStart = max(0, start)
        let windowEnd = windowStart + max(duration, 1.2)
        let selected = resolved.segments.filter { segment in
            segment.end > windowStart && segment.start < windowEnd
        }
        let targets = selected.isEmpty ? Array(resolved.segments.suffix(2)) : selected
        guard let first = targets.first else {
            throw SubtitleRuntimeError.audioUnavailable("目前播放位置附近沒有可下載的 HLS 片段。")
        }

        var media = Data()
        if let mapURL = first.mapURL {
            media.append(try await download(mapURL, headers: headers))
        }

        for segment in targets {
            var payload = try await download(segment.url, headers: headers)
            if let key = segment.key {
                payload = try await decryptAES128(payload, keyInfo: key, sequence: segment.sequence, headers: headers)
            }
            media.append(payload)
        }

        let ext = preferredExtension(for: first.url, hasMap: first.mapURL != nil)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("quickplay-hls-\(UUID().uuidString).\(ext)")
        try media.write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let asset = AVURLAsset(url: tempURL)
        if try await assetHasProtectedContent(asset) {
            throw SubtitleRuntimeError.drmProtected
        }

        let localStart = max(0, windowStart - first.start)
        let buffer = try await readPCM(asset: asset, start: localStart, duration: duration)
        return ExtractedAudioWindow(buffer: buffer, start: windowStart, duration: duration)
    }

    private static func assetHasProtectedContent(_ asset: AVURLAsset) async throws -> Bool {
        do {
            return try await asset.load(.hasProtectedContent)
        } catch {
            return false
        }
    }

    private static func readPCM(asset: AVAsset, start: Double, duration: Double) async throws -> AVAudioPCMBuffer {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else {
            throw SubtitleRuntimeError.audioUnavailable("這段媒體沒有可解碼的音軌。")
        }

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: AudioPCM.whisperSampleRate,
            AVNumberOfChannelsKey: 1
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw SubtitleRuntimeError.audioUnavailable("無法建立音訊解碼器。")
        }
        reader.add(output)

        let startTime = CMTime(seconds: max(0, start), preferredTimescale: 600)
        let durationTime = CMTime(seconds: max(duration, 0.8), preferredTimescale: 600)
        reader.timeRange = CMTimeRange(start: startTime, duration: durationTime)

        guard reader.startReading() else {
            throw SubtitleRuntimeError.audioUnavailable(reader.error?.localizedDescription ?? "音訊解碼失敗。")
        }

        var collected = Data()
        while reader.status == .reading {
            guard let sample = output.copyNextSampleBuffer() else { break }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var data = Data(count: length)
            data.withUnsafeMutableBytes { pointer in
                if let base = pointer.baseAddress {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
                }
            }
            collected.append(data)
        }

        if reader.status == .failed {
            throw SubtitleRuntimeError.audioUnavailable(reader.error?.localizedDescription ?? "音訊解碼失敗。")
        }
        guard !collected.isEmpty else {
            throw SubtitleRuntimeError.audioUnavailable("這段時間沒有解出可用的音訊。")
        }

        let frames = collected.count / MemoryLayout<Int16>.size
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: AudioPCM.whisperSampleRate,
            channels: 1,
            interleaved: true
        ),
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            throw SubtitleRuntimeError.audioUnavailable("無法建立音訊緩衝區。")
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        collected.withUnsafeBytes { pointer in
            if let src = pointer.baseAddress, let dst = buffer.int16ChannelData?[0] {
                memcpy(dst, src, collected.count)
            }
        }
        return buffer
    }

    private static func resolveMediaPlaylist(from url: URL, headers: PlaybackHeaders) async throws -> HLSMediaPlaylist {
        let text = try await downloadText(url, headers: headers)
        if text.contains("#EXT-X-STREAM-INF") || text.contains("#EXT-X-MEDIA:") {
            if let audioURI = firstAudioRenditionURI(in: text, base: url) {
                let mediaText = try await downloadText(audioURI, headers: headers)
                return parseMediaPlaylist(mediaText, base: audioURI)
            }
            if let variant = firstVariantURI(in: text, base: url) {
                let mediaText = try await downloadText(variant, headers: headers)
                if mediaText.contains("#EXT-X-STREAM-INF") {
                    return try await resolveMediaPlaylist(from: variant, headers: headers)
                }
                return parseMediaPlaylist(mediaText, base: variant)
            }
        }
        return parseMediaPlaylist(text, base: url)
    }

    private static func parseMediaPlaylist(_ text: String, base: URL) -> HLSMediaPlaylist {
        var playlist = HLSMediaPlaylist()
        var pendingDuration: Double = 0
        var pendingMap: URL?
        var currentKey: HLSKeyInfo?
        var sequence = 0
        var cursor: Double = 0
        var sawDRM = false

        if let mediaSequence = firstMatch(in: text, pattern: #"#EXT-X-MEDIA-SEQUENCE:(\d+)"#) {
            sequence = Int(mediaSequence) ?? 0
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXT-X-MAP:") {
                if let uri = attribute("URI", in: line) {
                    pendingMap = URL(string: uri, relativeTo: base)?.absoluteURL
                }
                continue
            }

            if line.hasPrefix("#EXT-X-KEY:") {
                let method = attribute("METHOD", in: line)?.uppercased() ?? "NONE"
                if method == "NONE" {
                    currentKey = nil
                } else if method == "AES-128" {
                    if let uri = attribute("URI", in: line),
                       let keyURL = URL(string: uri, relativeTo: base)?.absoluteURL {
                        currentKey = HLSKeyInfo(url: keyURL, ivHex: attribute("IV", in: line))
                    }
                } else {
                    sawDRM = true
                }
                continue
            }

            if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count)
                let number = value.split(separator: ",").first.map(String.init) ?? "0"
                pendingDuration = Double(number) ?? 0
                continue
            }

            if line.hasPrefix("#") { continue }

            guard let segmentURL = URL(string: line, relativeTo: base)?.absoluteURL else { continue }
            let segment = HLSSegment(
                url: segmentURL,
                start: cursor,
                duration: pendingDuration,
                sequence: sequence,
                mapURL: pendingMap,
                key: currentKey
            )
            playlist.segments.append(segment)
            cursor += pendingDuration
            sequence += 1
            pendingDuration = 0
        }

        playlist.isDRM = sawDRM
        return playlist
    }

    private static func firstAudioRenditionURI(in text: String, base: URL) -> URL? {
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("#EXT-X-MEDIA:"), line.contains("TYPE=AUDIO") else { continue }
            if let uri = attribute("URI", in: line) {
                return URL(string: uri, relativeTo: base)?.absoluteURL
            }
        }
        return nil
    }

    private static func firstVariantURI(in text: String, base: URL) -> URL? {
        let lines = text.components(separatedBy: .newlines)
        for (index, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("#EXT-X-STREAM-INF") else { continue }
            if index + 1 < lines.count {
                let next = lines[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !next.isEmpty, !next.hasPrefix("#") {
                    return URL(string: next, relativeTo: base)?.absoluteURL
                }
            }
        }
        return nil
    }

    private static func decryptAES128(
        _ data: Data,
        keyInfo: HLSKeyInfo,
        sequence: Int,
        headers: PlaybackHeaders
    ) async throws -> Data {
        let key = try await download(keyInfo.url, headers: headers)
        guard key.count == kCCKeySizeAES128 else {
            throw SubtitleRuntimeError.audioUnavailable("HLS AES-128 金鑰長度不正確。")
        }
        let iv = ivData(from: keyInfo.ivHex, sequence: sequence)
        var output = Data(count: data.count + kCCBlockSizeAES128)
        var outputLength = 0
        let status = output.withUnsafeMutableBytes { outputBytes in
            data.withUnsafeBytes { dataBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            dataBytes.baseAddress,
                            data.count,
                            outputBytes.baseAddress,
                            outputBytes.count,
                            &outputLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw SubtitleRuntimeError.audioUnavailable("HLS 片段解密失敗。")
        }
        output.count = outputLength
        return output
    }

    private static func ivData(from hex: String?, sequence: Int) -> Data {
        if let hex {
            let cleaned = hex.replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            var data = Data()
            var index = cleaned.startIndex
            while index < cleaned.endIndex {
                let next = cleaned.index(index, offsetBy: 2, limitedBy: cleaned.endIndex) ?? cleaned.endIndex
                if let byte = UInt8(cleaned[index..<next], radix: 16) {
                    data.append(byte)
                }
                index = next
            }
            if data.count == kCCBlockSizeAES128 {
                return data
            }
        }
        var iv = Data(count: kCCBlockSizeAES128)
        var value = UInt64(sequence).bigEndian
        withUnsafeBytes(of: &value) { bytes in
            iv.replaceSubrange((kCCBlockSizeAES128 - 8)..<kCCBlockSizeAES128, with: bytes)
        }
        return iv
    }

    private static func download(_ url: URL, headers: PlaybackHeaders) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        apply(headers, to: &request)
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw SubtitleRuntimeError.audioUnavailable("下載音訊片段失敗（HTTP \(http.statusCode)）。")
        }
        return data
    }

    private static func downloadText(_ url: URL, headers: PlaybackHeaders) async throws -> String {
        let data = try await download(url, headers: headers)
        if let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
            return text
        }
        throw SubtitleRuntimeError.audioUnavailable("無法讀取 HLS 播放清單。")
    }

    private static func apply(_ headers: PlaybackHeaders, to request: inout URLRequest) {
        request.setValue(headers.userAgent, forHTTPHeaderField: "User-Agent")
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

    private static func preferredExtension(for url: URL, hasMap: Bool) -> String {
        let ext = url.pathExtension.lowercased()
        if ["ts", "aac", "mp3", "m4a", "mp4", "m4s", "cmfa"].contains(ext) {
            return ext
        }
        return hasMap ? "mp4" : "ts"
    }

    private static func attribute(_ name: String, in line: String) -> String? {
        let pattern = "\(name)=(\"([^\"]+)\"|([^,]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: range) else { return nil }
        if match.range(at: 2).location != NSNotFound, let swiftRange = Range(match.range(at: 2), in: line) {
            return String(line[swiftRange])
        }
        if match.range(at: 3).location != NSNotFound, let swiftRange = Range(match.range(at: 3), in: line) {
            return String(line[swiftRange])
        }
        return nil
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let swiftRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }
}

private struct HLSMediaPlaylist {
    var segments: [HLSSegment] = []
    var isDRM = false
}

private struct HLSSegment {
    var url: URL
    var start: Double
    var duration: Double
    var sequence: Int
    var mapURL: URL?
    var key: HLSKeyInfo?
    var end: Double { start + duration }
}

private struct HLSKeyInfo {
    var url: URL
    var ivHex: String?
}
