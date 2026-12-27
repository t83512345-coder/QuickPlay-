import AVFoundation
import Combine
import Foundation

@MainActor
final class SubtitleSession: ObservableObject {
    @Published var isEnabled = false
    @Published var originalText = ""
    @Published var translatedText = ""
    @Published var statusText: String?
    @Published var promptText: String?
    @Published var captureMode: SubtitleCaptureMode = .idle
    @Published var showHandoffPrompt = false
    @Published var translationTick = 0

    private weak var player: AVPlayer?
    private var streamURL: URL?
    private var headers = PlaybackHeaders.default
    private var isHLS = false

    private let audioTap = PlayerAudioTap()
    private let speechRecognizer = AppleSpeechRecognizer()
    private let whisperRecognizer = BundledWhisperRecognizer()
    private var translationFallbackTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    private var fallbackTask: Task<Void, Never>?
    private var cloudTask: Task<Void, Never>?
    private var hideCueTask: Task<Void, Never>?
    private var receivedTapBuffer = false
    private var usingFallback = false
    private var lastKnownTime: Double = 0
    private var lastExtractedEnd: Double = 0
    private var pendingCloudPCM: AVAudioPCMBuffer?
    private var pendingCloudStart: Double = 0
    private var cloudBusy = false
    private var cues: [SubtitleCue] = []
    private var lastOriginalForTranslation = ""
    private var cancellables: Set<AnyCancellable> = []
    private var lastEngineSignature = ""
    private var settingsRestartTask: Task<Void, Never>?
    private var translationGeneration = 0

    init() {
        speechRecognizer.onPartial = { [weak self] text in
            Task { @MainActor in
                self?.applyRecognized(text, isFinal: false)
            }
        }
        speechRecognizer.onFinal = { [weak self] text in
            Task { @MainActor in
                self?.applyRecognized(text, isFinal: true)
            }
        }
        speechRecognizer.onError = { [weak self] message in
            Task { @MainActor in
                self?.statusText = "語音辨識暫時中斷：\(message)"
            }
        }
        whisperRecognizer.onPartial = { [weak self] text in
            Task { @MainActor in
                self?.applyRecognized(text, isFinal: false)
            }
        }
        whisperRecognizer.onFinal = { [weak self] text in
            Task { @MainActor in
                self?.applyRecognized(text, isFinal: true)
            }
        }
        whisperRecognizer.onError = { [weak self] message in
            Task { @MainActor in
                self?.statusText = "內建 Whisper 暫時中斷：\(message)"
            }
        }
        audioTap.onFirstBuffer = { [weak self] in
            Task { @MainActor in
                self?.receivedTapBuffer = true
                self?.captureMode = .liveTap
                if self?.statusText?.contains("擷取") == true {
                    self?.statusText = nil
                }
            }
        }
        audioTap.onBuffer = { [weak self] buffer in
            Task { @MainActor in
                self?.handlePCM(buffer, at: self?.player?.currentTime().seconds ?? 0)
            }
        }

        lastEngineSignature = Self.engineSignature(AppSettings.shared)
        AppSettings.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.scheduleSettingsRestart()
            }
            .store(in: &cancellables)
    }

    func bind(player: AVPlayer, streamURL: URL?, headers: PlaybackHeaders) {
        self.player = player
        self.streamURL = streamURL
        self.headers = headers
        isHLS = Self.isHLSStream(streamURL)
    }

    func toggle() {
        if isEnabled {
            stop()
        } else {
            Task { await start() }
        }
    }

    func start() async {
        guard let player, let item = player.currentItem else {
            statusText = "播放器尚未就緒，請稍後再開啟 AI 字幕。"
            return
        }

        stopInternal(clearPublished: false)
        isEnabled = true
        originalText = ""
        translatedText = ""
        promptText = nil
        statusText = "正在啟動 AI 字幕…"
        receivedTapBuffer = false
        usingFallback = false
        lastExtractedEnd = 0
        pendingCloudPCM = nil
        cues.removeAll()
        lastKnownTime = player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0
        await waitUntilItemReady(item)

        let settings = AppSettings.shared
        if settings.subtitleEngine == .gemini {
            if settings.geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                statusText = "請先在設定填入 Gemini API Key。"
                isEnabled = false
                return
            }
        } else if settings.subtitleEngine == .cloudAPI {
            if settings.cloudAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                statusText = SubtitleRuntimeError.missingAPIKey.localizedDescription
                isEnabled = false
                return
            }
            if settings.resolvedAPIBaseURL.isEmpty {
                statusText = SubtitleRuntimeError.missingBaseURL.localizedDescription
                isEnabled = false
                return
            }
        } else {
            do {
                try await startOnDeviceRecognizer(settings: settings)
            } catch {
                statusText = error.localizedDescription
                isEnabled = false
                return
            }
            prepareAppleTranslationPrompt()
        }

        if isHLS {
            usingFallback = true
            captureMode = .hlsFallback
            statusText = "HLS 串流改用片段解碼擷取音訊…"
            startFallbackLoop()
        } else {
            if let attachError = await audioTap.attach(to: item) {
                statusText = "\(attachError)，準備改用備援擷取…"
                await beginFallback(reason: "\(attachError)，正在改用 MP4 備援解碼…")
            } else {
                captureMode = .liveTap
                statusText = settings.subtitleEngine.usesRemoteAudioAPI ? "AI 字幕已開啟，正在辨識語音…" : "AI 字幕已開啟"
                startWatchdog()
            }
        }
        lastEngineSignature = Self.engineSignature(settings)
    }

    func stop() {
        stopInternal(clearPublished: true)
    }

    func playbackDidReset(player: AVPlayer, streamURL: URL?, headers: PlaybackHeaders) {
        bind(player: player, streamURL: streamURL, headers: headers)
        guard isEnabled else { return }
        Task { await start() }
    }

    func tick(currentTime: Double, isPlaying: Bool) {
        guard isEnabled else { return }
        if currentTime.isFinite {
            if abs(currentTime - lastKnownTime) > 1.8 {
                handleSeek(to: currentTime)
            }
            lastKnownTime = currentTime
        }
        refreshVisibleCue(at: currentTime)
        if usingFallback, isPlaying, fallbackTask == nil {
            startFallbackLoop()
        }
    }

    func applyAppleTranslation(_ text: String, for original: String) {
        guard original == originalText || original == lastOriginalForTranslation else { return }
        translatedText = text
        promptText = nil
        if var last = cues.last, last.original == original {
            last.translated = text
            cues[cues.count - 1] = last
        }
    }

    func appleTranslationUnavailable(_ message: String) {
        promptText = nil
        fallbackTranslateCurrent(reason: message)
    }

    func fallbackTranslateCurrent(reason: String? = nil) {
        let source = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEnabled, !source.isEmpty else { return }
        guard AppSettings.shared.subtitleDisplayMode != .originalOnly else { return }
        if AppSettings.shared.subtitleSourceLanguage.isAlreadyTraditionalChinese {
            translatedText = source
            return
        }
        translationFallbackTask?.cancel()
        let generation = translationGeneration
        translationFallbackTask = Task { [weak self] in
            do {
                let translated = try await InstantTranslationClient.translateToTraditionalChinese(
                    source,
                    sourceLanguage: AppSettings.shared.subtitleSourceLanguage.translationSourceIdentifier
                )
                await MainActor.run {
                    guard let self, !Task.isCancelled else { return }
                    guard self.translationGeneration == generation else { return }
                    guard self.originalText == source || self.lastOriginalForTranslation == source else { return }
                    self.translatedText = translated
                    self.promptText = nil
                    if reason != nil {
                        self.statusText = nil
                    }
                }
            } catch {
                if Task.isCancelled { return }
                let nsError = error as NSError
                if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
                await MainActor.run {
                    guard let self, self.translationGeneration == generation else { return }
                    self.promptText = reason ?? "翻譯暫時無法使用，先顯示原文。"
                }
            }
        }
    }

    var visiblePrimaryText: String {
        let settings = AppSettings.shared
        switch settings.subtitleDisplayMode {
        case .bilingual, .chineseOnly:
            if !translatedText.isEmpty { return translatedText }
            return originalText
        case .originalOnly:
            return originalText
        }
    }

    var visibleSecondaryText: String? {
        guard AppSettings.shared.subtitleDisplayMode == .bilingual else { return nil }
        guard !translatedText.isEmpty, !originalText.isEmpty, translatedText != originalText else { return nil }
        return originalText
    }

    private func startWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, !Task.isCancelled, self.isEnabled else { return }
            if !self.receivedTapBuffer {
                await self.beginFallback(reason: "即時音訊擷取 2.5 秒內沒有收到資料，正在改用 MP4 備援解碼…")
            }
        }
    }

    private func beginFallback(reason: String) async {
        guard isEnabled else { return }
        if isHLS, !AppSettings.shared.hlsAudioFallbackEnabled {
            statusText = "HLS 即時音訊擷取不可用。可在設定開啟「HLS 音訊擷取備援」。"
            return
        }
        usingFallback = true
        captureMode = isHLS ? .hlsFallback : .assetFallback
        statusText = reason
        audioTap.detach(from: player?.currentItem)
        startFallbackLoop()
    }

    private func startFallbackLoop() {
        fallbackTask?.cancel()
        fallbackTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.isEnabled, self.usingFallback {
                let playing = self.player?.timeControlStatus == .playing
                let current = self.player?.currentTime().seconds ?? self.lastKnownTime
                if playing, current.isFinite {
                    await self.extractFallbackWindow(around: current)
                }
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
        }
    }

    private func extractFallbackWindow(around current: Double) async {
        guard let streamURL else {
            statusText = "找不到目前串流網址，無法擷取音訊。"
            return
        }
        if lastExtractedEnd > current + 0.35 {
            return
        }
        let start = max(current - 0.15, lastExtractedEnd > 0 ? lastExtractedEnd - 0.12 : current)
        let duration = AppIdentity.isAppExtension ? 5.5 : 8.0
        do {
            let window: ExtractedAudioWindow
            if isHLS {
                window = try await MediaAudioExtractor.extractHLSWindow(
                    playlistURL: streamURL,
                    headers: headers,
                    start: start,
                    duration: duration
                )
            } else {
                window = try await MediaAudioExtractor.extractProgressiveWindow(
                    url: streamURL,
                    headers: headers,
                    start: start,
                    duration: duration
                )
            }
            await consumeExtractedWindow(window)
            MediaAudioExtractor.cleanup(window)
            lastExtractedEnd = window.start + max(window.duration, duration * 0.75)
            if statusText?.contains("改用") == true || statusText?.contains("片段") == true || statusText?.contains("解碼") == true {
                statusText = nil
            }
        } catch let error as SubtitleRuntimeError {
            statusText = error.localizedDescription
            if case .drmProtected = error {
                stopInternal(clearPublished: false)
                isEnabled = false
            }
        } catch {
            statusText = "無法擷取音訊：\(error.localizedDescription)"
        }
    }

    private func consumeExtractedWindow(_ window: ExtractedAudioWindow) async {
        if !AppSettings.shared.subtitleEngine.usesRemoteAudioAPI {
            feedPCMInSlices(window.buffer, at: window.start)
            return
        }
        if cloudBusy { return }
        cloudBusy = true
        do {
            let transcript = try await transcribeRemoteWindow(window)
            await applyCloudTranscript(transcript, chunkStart: window.start)
        } catch {
            statusText = error.localizedDescription
        }
        cloudBusy = false
    }

    private func feedPCMInSlices(_ buffer: AVAudioPCMBuffer, at time: Double) {
        _ = time
        appendOnDeviceAudio(buffer)
    }

    private func handlePCM(_ buffer: AVAudioPCMBuffer, at time: Double) {
        guard isEnabled else { return }
        let settings = AppSettings.shared
        if !settings.subtitleEngine.usesRemoteAudioAPI {
            appendOnDeviceAudio(buffer)
            return
        }

        if pendingCloudPCM == nil {
            pendingCloudStart = time.isFinite ? time : lastKnownTime
        }
        pendingCloudPCM = AudioPCM.append(buffer, onto: pendingCloudPCM)
        let framesNeeded = AVAudioFrameCount(AudioPCM.whisperSampleRate * 3.2)
        guard let pending = pendingCloudPCM, pending.frameLength >= framesNeeded else { return }
        guard let sliced = AudioPCM.slice(pending, maxFrames: framesNeeded) else { return }
        pendingCloudPCM = sliced.tail
        enqueueCloudChunk(sliced.head, start: pendingCloudStart)
        pendingCloudStart += 3.2
    }

    private func enqueueCloudChunk(_ buffer: AVAudioPCMBuffer, start: Double) {
        guard !cloudBusy else { return }
        guard let wav = AudioPCM.wavData(fromInt16Mono: buffer) else { return }
        cloudBusy = true
        cloudTask = Task { [weak self] in
            guard let self else { return }
            do {
                let transcript = try await self.transcribeRemoteWAV(wav)
                await self.applyCloudTranscript(transcript, chunkStart: start)
            } catch {
                await MainActor.run {
                    self.statusText = error.localizedDescription
                }
            }
            await MainActor.run {
                self.cloudBusy = false
            }
        }
    }

    private func transcribeRemoteWindow(_ window: ExtractedAudioWindow) async throws -> WhisperTranscript {
        if let fileURL = window.fileURL, let fileData = try? Data(contentsOf: fileURL), !fileData.isEmpty {
            do {
                return try await transcribeRemoteFile(fileData, fileName: window.fileName, mimeType: window.mimeType)
            } catch {
                let message = error.localizedDescription
                if message.contains("Gemini API Key") || message.contains("過於頻繁") || message.contains("沒有權限") {
                    throw error
                }
                guard let wav = AudioPCM.wavData(fromInt16Mono: window.buffer) else { throw error }
                return try await transcribeRemoteWAV(wav)
            }
        }
        guard let wav = AudioPCM.wavData(fromInt16Mono: window.buffer) else {
            throw SubtitleRuntimeError.audioUnavailable("無法把擷取的音訊轉成 API 可上傳的格式。")
        }
        return try await transcribeRemoteWAV(wav)
    }

    private func transcribeRemoteWAV(_ wav: Data) async throws -> WhisperTranscript {
        try await transcribeRemoteFile(wav, fileName: "chunk.wav", mimeType: "audio/wav")
    }

    private func transcribeRemoteFile(_ fileData: Data, fileName: String, mimeType: String) async throws -> WhisperTranscript {
        let settings = AppSettings.shared
        if settings.subtitleEngine == .gemini {
            return try await GeminiSubtitleClient.transcribeAndTranslate(
                fileData: fileData,
                mimeType: mimeType,
                language: settings.subtitleSourceLanguage,
                settings: settings
            )
        }
        return try await CloudSubtitleClient.transcribe(
            fileData: fileData,
            fileName: fileName,
            mimeType: mimeType,
            language: settings.subtitleSourceLanguage.whisperLanguageCode,
            settings: settings
        )
    }

    private func applyCloudTranscript(_ transcript: WhisperTranscript, chunkStart: Double) async {
        let pieces: [WhisperSegment]
        if transcript.segments.isEmpty, !transcript.text.isEmpty {
            pieces = [WhisperSegment(start: 0, end: 3.2, text: transcript.text)]
        } else {
            pieces = transcript.segments
        }

        for piece in pieces {
            let split = SubtitleCueFormatter.sentences(from: piece.text)
            let span = max(piece.end - piece.start, 0.8)
            let slice = span / Double(max(split.count, 1))
            for (index, sentence) in split.enumerated() {
                var translated: String?
                if AppSettings.shared.subtitleDisplayMode != .originalOnly {
                    if AppSettings.shared.subtitleSourceLanguage.isAlreadyTraditionalChinese {
                        translated = sentence
                    } else if AppSettings.shared.subtitleEngine == .gemini {
                        if split.count == 1 {
                            translated = piece.translation
                        } else if let ready = piece.translation {
                            let translatedParts = SubtitleCueFormatter.sentences(from: ready)
                            translated = index < translatedParts.count ? translatedParts[index] : ready
                        }
                    } else {
                        translated = try? await CloudSubtitleClient.translateToTraditionalChinese(sentence, settings: AppSettings.shared)
                    }
                }
                let start = piece.start + slice * Double(index)
                let cue = SubtitleCue(
                    original: sentence,
                    translated: translated,
                    start: chunkStart + start,
                    end: chunkStart + start + max(slice, 0.8)
                )
                cues.append(cue)
            }
        }
        let cueLimit = AppIdentity.isAppExtension ? 20 : 40
        if cues.count > cueLimit {
            cues.removeFirst(cues.count - cueLimit)
        }
        refreshVisibleCue(at: player?.currentTime().seconds ?? lastKnownTime)
        if statusText == "AI 字幕已開啟，正在辨識語音…" || statusText == "已改用備援音訊擷取" {
            statusText = nil
        }
    }

    private func applyRecognized(_ text: String, isFinal: Bool) {
        let cue = SubtitleCueFormatter.latestCue(from: text)
        guard !cue.isEmpty else { return }

        let cueChanged = cue != originalText
        originalText = cue
        lastOriginalForTranslation = cue
        if cueChanged {
            translatedText = ""
            translationFallbackTask?.cancel()
            translationGeneration += 1
        }
        if !AppSettings.shared.subtitleEngine.usesRemoteAudioAPI {
            if AppSettings.shared.subtitleSourceLanguage.isAlreadyTraditionalChinese {
                translatedText = cue
            } else if AppSettings.shared.subtitleDisplayMode != .originalOnly, cueChanged || translatedText.isEmpty {
                translationTick += 1
                if #unavailable(iOS 18.0) {
                    fallbackTranslateCurrent()
                } else {
                    let snapshot = cue
                    let generation = translationGeneration
                    Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 900_000_000)
                        guard let self, self.originalText == snapshot, self.translationGeneration == generation, self.translatedText.isEmpty else { return }
                        self.fallbackTranslateCurrent()
                    }
                }
            }
        }
        scheduleCueHide()
        if statusText == "AI 字幕已開啟" || statusText == "正在啟動 AI 字幕…" {
            statusText = nil
        }
        _ = isFinal
    }

    private func refreshVisibleCue(at time: Double) {
        guard AppSettings.shared.subtitleEngine.usesRemoteAudioAPI else { return }
        guard time.isFinite else { return }
        if let cue = cues.last(where: { time + 0.15 >= $0.start && time - 0.35 <= $0.end + 1.1 }) {
            originalText = cue.original
            translatedText = cue.translated ?? ""
        }
    }

    private func handleSeek(to time: Double) {
        lastExtractedEnd = max(0, time - 0.2)
        pendingCloudPCM = nil
        cues.removeAll { $0.end < time - 1 || $0.start > time + 8 }
        originalText = ""
        translatedText = ""
        if !AppSettings.shared.subtitleEngine.usesRemoteAudioAPI {
            speechRecognizer.stop()
            whisperRecognizer.stop()
            Task {
                try? await startOnDeviceRecognizer(settings: AppSettings.shared)
            }
        }
    }

    private func prepareAppleTranslationPrompt() {
        if AppSettings.shared.subtitleDisplayMode != .originalOnly,
           !AppSettings.shared.subtitleSourceLanguage.isAlreadyTraditionalChinese {
            promptText = "翻譯：自動（本機離線＋免 Key 即時備援）"
        }
    }

    private func startOnDeviceRecognizer(settings: AppSettings) async throws {
        if settings.subtitleEngine == .bundledWhisper, BundledWhisperSupport.canUseBundledWhisper {
            do {
                try whisperRecognizer.start(languageCode: settings.subtitleSourceLanguage.whisperLanguageCode)
                statusText = "內建 Whisper 已開啟"
                return
            } catch {
                statusText = "內建 Whisper 無法啟動，改用 iOS 語音辨識…"
            }
        } else if settings.subtitleEngine == .bundledWhisper {
            statusText = AppIdentity.isAppExtension
                ? "Action Extension 改用 iOS 語音辨識；完整模式可使用內建 Whisper。"
                : "尚未內建 Whisper 模型，改用 iOS 語音辨識…"
        }
        try await speechRecognizer.start(localeIdentifier: settings.subtitleSourceLanguage.speechLocaleIdentifier)
    }

    private func appendOnDeviceAudio(_ buffer: AVAudioPCMBuffer) {
        if AppSettings.shared.subtitleEngine == .bundledWhisper, BundledWhisperSupport.canUseBundledWhisper {
            whisperRecognizer.append(buffer)
            return
        }
        if let converted = AudioPCM.convertToWhisperPCM(buffer) {
            speechRecognizer.append(converted)
        } else {
            speechRecognizer.append(buffer)
        }
    }

    private func scheduleSettingsRestart() {
        settingsRestartTask?.cancel()
        settingsRestartTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !Task.isCancelled, self.isEnabled else { return }
            let signature = Self.engineSignature(AppSettings.shared)
            guard signature != self.lastEngineSignature else { return }
            await self.start()
        }
    }

    private func waitUntilItemReady(_ item: AVPlayerItem) async {
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            if item.status == .readyToPlay || item.status == .failed {
                return
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
    }

    private static func isHLSStream(_ url: URL?) -> Bool {
        guard let url else { return false }
        if MediaURLDetector.kind(for: url) == .hls { return true }
        let absolute = url.absoluteString.lowercased()
        return absolute.contains(".m3u8") || absolute.contains("mpegurl") || absolute.contains("m3u8?")
    }

    private static func engineSignature(_ settings: AppSettings) -> String {
        [
            settings.subtitleEngine.rawValue,
            settings.subtitleSourceLanguage.rawValue,
            settings.subtitleDisplayMode.rawValue,
            settings.cloudAPIProvider.rawValue,
            settings.cloudAPIKey,
            settings.resolvedAPIBaseURL,
            settings.whisperModel,
            settings.translationModel,
            settings.geminiAPIKey,
            settings.geminiModel,
            settings.hlsAudioFallbackEnabled ? "1" : "0"
        ].joined(separator: "|")
    }

    private func scheduleCueHide() {
        hideCueTask?.cancel()
        hideCueTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled else { return }
            if !AppSettings.shared.subtitleEngine.usesRemoteAudioAPI {
                self.originalText = ""
                self.translatedText = ""
                self.translationFallbackTask?.cancel()
            }
        }
    }

    private func stopInternal(clearPublished: Bool) {
        watchdogTask?.cancel()
        fallbackTask?.cancel()
        cloudTask?.cancel()
        hideCueTask?.cancel()
        watchdogTask = nil
        fallbackTask = nil
        cloudTask = nil
        hideCueTask = nil
        translationFallbackTask?.cancel()
        translationFallbackTask = nil
        speechRecognizer.stop()
        whisperRecognizer.stop()
        audioTap.detach(from: player?.currentItem)
        pendingCloudPCM = nil
        cloudBusy = false
        usingFallback = false
        receivedTapBuffer = false
        captureMode = .idle
        cues.removeAll()
        if clearPublished {
            isEnabled = false
            originalText = ""
            translatedText = ""
            statusText = nil
            promptText = nil
        }
    }
}
