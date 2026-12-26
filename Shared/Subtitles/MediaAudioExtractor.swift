import AVFoundation
import CommonCrypto
import Foundation

struct ExtractedAudioWindow {
    var buffer: AVAudioPCMBuffer
    var start: Double
    var duration: Double
    var fileURL: URL?
    var mimeType: String
    var fileName: String
}

enum MediaAudioExtractor {
    private static let cache = ExtractorCache()

    static func extractProgressiveWindow(
        url: URL,
        headers: PlaybackHeaders,
        start: Double,
        duration: Double
    ) async throws -> ExtractedAudioWindow {
        let windowStart = max(0, start)
        do {
            let asset = AVURLAsset(url: url, options: headers.avURLAssetOptions)
            try await waitUntilAssetReady(asset)
            if try await assetHasProtectedContent(asset) {
                throw SubtitleRuntimeError.drmProtected
            }
            let buffer = try await readPCM(asset: asset, start: windowStart, duration: duration)
            return ExtractedAudioWindow(
                buffer: buffer,
                start: windowStart,
                duration: duration,
                fileURL: nil,
                mimeType: "audio/wav",
                fileName: "chunk.wav"
            )
        } catch {
            let firstError = error
            let local: URL
            do {
                local = try await downloadProgressiveFile(url: url, headers: headers)
            } catch {
                throw SubtitleRuntimeError.audioUnavailable(
                    "無法擷取 MP4 音訊：\(firstError.localizedDescription)；備援下載也失敗：\(error.localizedDescription)"
                )
            }
            defer { try? FileManager.default.removeItem(at: local) }
            let asset = AVURLAsset(url: local)
            if try await assetHasProtectedContent(asset) {
                throw SubtitleRuntimeError.drmProtected
            }
            let buffer = try await readPCM(asset: asset, start: windowStart, duration: duration)
            return ExtractedAudioWindow(
                buffer: buffer,
                start: windowStart,
                duration: duration,
                fileURL: nil,
                mimeType: "audio/wav",
                fileName: "chunk.wav"
            )
        }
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
        var selected = resolved.segments.filter { segment in
            segment.end > windowStart && segment.start < windowEnd
        }
        if selected.isEmpty {
            selected = Array(resolved.segments.suffix(2))
        }
        guard let first = selected.first else {
            throw SubtitleRuntimeError.audioUnavailable("目前播放位置附近沒有可下載的 HLS 片段。")
        }

        var assembled = Data()
        var usedMap = false
        if let mapURL = first.mapURL {
            assembled.append(try await cachedInitSegment(mapURL, headers: headers, range: first.mapByteRange, key: first.mapKey, sequence: first.sequence))
            usedMap = true
        }

        for segment in selected {
            var payload = try await downloadSegment(segment, headers: headers)
            if MPEGTSDemuxer.looksLikeTransportStream(payload) {
                let demuxed = try MPEGTSDemuxer.demuxAudio(from: payload)
                assembled.append(demuxed.data)
            } else {
                assembled.append(payload)
            }
        }

        let sample = try classifyAssembledAudio(assembled, firstSegment: first, usedMap: usedMap)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("quickplay-hls-\(UUID().uuidString).\(sample.fileExtension)")
        try sample.data.write(to: tempURL, options: .atomic)

        do {
            let buffer = try await decodeFile(tempURL, start: usedMap ? max(0, windowStart - first.start) : 0, duration: duration)
            return ExtractedAudioWindow(
                buffer: buffer,
                start: windowStart,
                duration: duration,
                fileURL: tempURL,
                mimeType: sample.mimeType,
                fileName: "chunk.\(sample.fileExtension)"
            )
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    static func cleanup(_ window: ExtractedAudioWindow) {
        if let fileURL = window.fileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private static func waitUntilAssetReady(_ asset: AVURLAsset) async throws {
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            do {
                let playable = try await asset.load(.isPlayable)
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                if playable || !tracks.isEmpty {
                    return
                }
            } catch {
                // Keep waiting until timeout; the caller will surface the last decode error.
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    private static func downloadProgressiveFile(url: URL, headers: PlaybackHeaders) async throws -> URL {
        let data = try await PlaybackHTTPClient.download(url, headers: headers)
        let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
        let local = FileManager.default.temporaryDirectory
            .appendingPathComponent("quickplay-prog-\(UUID().uuidString).\(ext)")
        try data.write(to: local, options: .atomic)
        return local
    }

    private static func decodeFile(_ url: URL, start: Double, duration: Double) async throws -> AVAudioPCMBuffer {
        if let fileBuffer = try? readPCMWithAudioFile(url) {
            return fileBuffer
        }
        let asset = AVURLAsset(url: url)
        try await waitUntilAssetReady(asset)
        if try await assetHasProtectedContent(asset) {
            throw SubtitleRuntimeError.drmProtected
        }
        return try await readPCM(asset: asset, start: start, duration: duration)
    }

    private static func readPCMWithAudioFile(_ url: URL) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0, let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw SubtitleRuntimeError.audioUnavailable("音訊檔沒有可讀取的樣本。")
        }
        try file.read(into: input)
        guard let converted = AudioPCM.convertToWhisperPCM(input) else {
            throw SubtitleRuntimeError.audioUnavailable("無法把擷取的音訊轉成辨識格式。")
        }
        return converted
    }

    private static func classifyAssembledAudio(
        _ data: Data,
        firstSegment: HLSSegment,
        usedMap: Bool
    ) throws -> DemuxedAudioFile {
        if data.isEmpty {
            throw SubtitleRuntimeError.audioUnavailable("HLS 片段沒有可用的音訊資料。")
        }
        if usedMap || looksLikeFMP4(data) {
            return DemuxedAudioFile(data: data, fileExtension: "m4a", mimeType: "audio/mp4")
        }
        if data.count >= 2, data[0] == 0xFF, (data[1] & 0xF0) == 0xF0 {
            return DemuxedAudioFile(data: data, fileExtension: "aac", mimeType: "audio/aac")
        }
        let ext = firstSegment.url.pathExtension.lowercased()
        if ext == "aac" {
            return DemuxedAudioFile(data: data, fileExtension: "aac", mimeType: "audio/aac")
        }
        if ext == "mp3" {
            return DemuxedAudioFile(data: data, fileExtension: "mp3", mimeType: "audio/mpeg")
        }
        if ext == "m4s" || ext == "mp4" || ext == "m4a" || ext == "cmfa" {
            return DemuxedAudioFile(data: data, fileExtension: "m4a", mimeType: "audio/mp4")
        }
        return DemuxedAudioFile(data: data, fileExtension: "aac", mimeType: "audio/aac")
    }

    private static func looksLikeFMP4(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let brand = String(data: data.subdata(in: 4..<8), encoding: .ascii) ?? ""
        return brand == "ftyp" || brand == "moof" || brand == "styp" || brand == "mdat"
    }

    private static func assetHasProtectedContent(_ asset: AVURLAsset) async throws -> Bool {
        do {
            return try await asset.load(.hasProtectedContent)
        } catch {
            return false
        }
    }

    private static func readPCM(asset: AVAsset, start: Double, duration: Double) async throws -> AVAudioPCMBuffer {
        var tracks = try await asset.loadTracks(withMediaType: .audio)
        if tracks.isEmpty {
            _ = try? await asset.load(.tracks)
            tracks = try await asset.loadTracks(withMediaType: .audio)
        }
        guard let track = tracks.first else {
            throw SubtitleRuntimeError.audioUnavailable("無音訊軌道")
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

        if start > 0.05 {
            let startTime = CMTime(seconds: max(0, start), preferredTimescale: 600)
            let durationTime = CMTime(seconds: max(duration, 0.8), preferredTimescale: 600)
            reader.timeRange = CMTimeRange(start: startTime, duration: durationTime)
        }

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
        if let cached = await cache.playlist(for: url) {
            return cached
        }
        let text = try await PlaybackHTTPClient.downloadText(url, headers: headers)
        let playlist: HLSMediaPlaylist
        if text.contains("#EXT-X-STREAM-INF") || text.contains("#EXT-X-MEDIA:") {
            if let audioURI = preferredAudioRenditionURI(in: text, base: url) {
                let mediaText = try await PlaybackHTTPClient.downloadText(audioURI, headers: headers)
                playlist = parseMediaPlaylist(mediaText, base: audioURI)
            } else if let variant = lowestBandwidthVariantURI(in: text, base: url) {
                let mediaText = try await PlaybackHTTPClient.downloadText(variant, headers: headers)
                if mediaText.contains("#EXT-X-STREAM-INF") {
                    playlist = try await resolveMediaPlaylist(from: variant, headers: headers)
                } else {
                    playlist = parseMediaPlaylist(mediaText, base: variant)
                }
            } else {
                playlist = parseMediaPlaylist(text, base: url)
            }
        } else {
            playlist = parseMediaPlaylist(text, base: url)
        }
        await cache.store(playlist, for: url)
        return playlist
    }

    private static func parseMediaPlaylist(_ text: String, base: URL) -> HLSMediaPlaylist {
        var playlist = HLSMediaPlaylist()
        var pendingDuration: Double = 0
        var pendingMap: URL?
        var pendingMapRange: ClosedRange<Int>?
        var pendingByteRange: (length: Int, offset: Int?)?
        var currentKey: HLSKeyInfo?
        var currentMapKey: HLSKeyInfo?
        var sequence = 0
        var cursor: Double = 0
        var nextByteOffset = 0
        var sawDRM = false

        if let mediaSequence = firstMatch(in: text, pattern: #"#EXT-X-MEDIA-SEQUENCE:(\d+)"#) {
            sequence = Int(mediaSequence) ?? 0
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXT-X-MAP:") {
                if let uri = attribute("URI", in: line) {
                    pendingMap = resolveURL(uri, base: base)
                    pendingMapRange = parseByteRange(attribute("BYTERANGE", in: line), defaultOffset: 0)
                    currentMapKey = currentKey
                }
                continue
            }

            if line.hasPrefix("#EXT-X-KEY:") {
                let method = attribute("METHOD", in: line)?.uppercased() ?? "NONE"
                if method == "NONE" {
                    currentKey = nil
                } else if method == "AES-128" {
                    if let uri = attribute("URI", in: line), let keyURL = resolveURL(uri, base: base) {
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

            if line.hasPrefix("#EXT-X-BYTERANGE:") {
                let value = String(line.dropFirst("#EXT-X-BYTERANGE:".count))
                pendingByteRange = parseByteRangeComponents(value, defaultOffset: nextByteOffset)
                continue
            }

            if line.hasPrefix("#") { continue }

            guard let segmentURL = resolveURL(line, base: base) else { continue }
            var byteRange: ClosedRange<Int>?
            if let pendingByteRange {
                let offset = pendingByteRange.offset ?? nextByteOffset
                byteRange = offset...(offset + pendingByteRange.length - 1)
                nextByteOffset = offset + pendingByteRange.length
            }
            let segment = HLSSegment(
                url: segmentURL,
                start: cursor,
                duration: pendingDuration,
                sequence: sequence,
                mapURL: pendingMap,
                mapByteRange: pendingMapRange,
                mapKey: currentMapKey,
                byteRange: byteRange,
                key: currentKey
            )
            playlist.segments.append(segment)
            cursor += pendingDuration
            sequence += 1
            pendingDuration = 0
            pendingByteRange = nil
        }

        playlist.isDRM = sawDRM
        return playlist
    }

    private static func preferredAudioRenditionURI(in text: String, base: URL) -> URL? {
        var fallback: URL?
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("#EXT-X-MEDIA:"), line.contains("TYPE=AUDIO") else { continue }
            guard let uri = attribute("URI", in: line), let url = resolveURL(uri, base: base) else { continue }
            if line.contains("DEFAULT=YES") {
                return url
            }
            if fallback == nil {
                fallback = url
            }
        }
        return fallback
    }

    private static func lowestBandwidthVariantURI(in text: String, base: URL) -> URL? {
        let lines = text.components(separatedBy: .newlines)
        var best: (bandwidth: Int, url: URL)?
        for (index, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("#EXT-X-STREAM-INF") else { continue }
            let bandwidth = Int(attribute("BANDWIDTH", in: line) ?? "") ?? Int.max
            guard index + 1 < lines.count else { continue }
            let next = lines[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !next.isEmpty, !next.hasPrefix("#"), let url = resolveURL(next, base: base) else { continue }
            if best == nil || bandwidth < best!.bandwidth {
                best = (bandwidth, url)
            }
        }
        return best?.url
    }

    private static func cachedInitSegment(
        _ url: URL,
        headers: PlaybackHeaders,
        range: ClosedRange<Int>?,
        key: HLSKeyInfo?,
        sequence: Int
    ) async throws -> Data {
        if range == nil, let cached = await cache.initSegment(for: url) {
            return cached
        }
        var data = try await PlaybackHTTPClient.download(url, headers: headers, range: range)
        if let key {
            data = try await decryptAES128(data, keyInfo: key, sequence: sequence, headers: headers)
        }
        await cache.storeInitSegment(data, for: url)
        return data
    }

    private static func downloadSegment(_ segment: HLSSegment, headers: PlaybackHeaders) async throws -> Data {
        var payload = try await PlaybackHTTPClient.download(segment.url, headers: headers, range: segment.byteRange)
        if let key = segment.key {
            payload = try await decryptAES128(payload, keyInfo: key, sequence: segment.sequence, headers: headers)
        }
        return payload
    }

    private static func decryptAES128(
        _ data: Data,
        keyInfo: HLSKeyInfo,
        sequence: Int,
        headers: PlaybackHeaders
    ) async throws -> Data {
        let key: Data
        if let cached = await cache.key(for: keyInfo.url) {
            key = cached
        } else {
            key = try await PlaybackHTTPClient.download(keyInfo.url, headers: headers)
            await cache.storeKey(key, for: keyInfo.url)
        }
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

    private static func resolveURL(_ raw: String, base: URL) -> URL? {
        if let absolute = URL(string: raw), absolute.scheme != nil {
            return absolute
        }
        return URL(string: raw, relativeTo: base)?.absoluteURL
    }

    private static func parseByteRange(_ raw: String?, defaultOffset: Int) -> ClosedRange<Int>? {
        guard let raw else { return nil }
        guard let parsed = parseByteRangeComponents(raw, defaultOffset: defaultOffset) else { return nil }
        let offset = parsed.offset ?? defaultOffset
        return offset...(offset + parsed.length - 1)
    }

    private static func parseByteRangeComponents(_ raw: String, defaultOffset: Int) -> (length: Int, offset: Int?)? {
        let parts = raw.split(separator: "@")
        guard let length = Int(parts[0]), length > 0 else { return nil }
        if parts.count > 1, let offset = Int(parts[1]) {
            return (length, offset)
        }
        return (length, defaultOffset)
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

private actor ExtractorCache {
    private var playlists: [String: (playlist: HLSMediaPlaylist, storedAt: Date)] = [:]
    private var initSegments: [String: Data] = [:]
    private var keys: [String: Data] = [:]

    func playlist(for url: URL) -> HLSMediaPlaylist? {
        guard let entry = playlists[url.absoluteString] else { return nil }
        if Date().timeIntervalSince(entry.storedAt) > 4 {
            playlists.removeValue(forKey: url.absoluteString)
            return nil
        }
        return entry.playlist
    }

    func store(_ playlist: HLSMediaPlaylist, for url: URL) {
        playlists[url.absoluteString] = (playlist, Date())
    }

    func initSegment(for url: URL) -> Data? {
        initSegments[url.absoluteString]
    }

    func storeInitSegment(_ data: Data, for url: URL) {
        initSegments[url.absoluteString] = data
    }

    func key(for url: URL) -> Data? {
        keys[url.absoluteString]
    }

    func storeKey(_ data: Data, for url: URL) {
        keys[url.absoluteString] = data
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
    var mapByteRange: ClosedRange<Int>?
    var mapKey: HLSKeyInfo?
    var byteRange: ClosedRange<Int>?
    var key: HLSKeyInfo?
    var end: Double { start + duration }
}

private struct HLSKeyInfo {
    var url: URL
    var ivHex: String?
}
