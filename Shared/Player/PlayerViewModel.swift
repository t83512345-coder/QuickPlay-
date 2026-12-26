import AVFoundation
import Combine
import Foundation
import UIKit

@MainActor
final class PlayerViewModel: ObservableObject {
    let player = AVPlayer()

    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var isLive = false
    @Published var rate: Float = 1.0
    @Published var isLocked = false
    @Published var showControls = true
    @Published var isScrubbing = false
    @Published var scrubTarget: Double = 0
    @Published var scrubDelta: Double = 0
    @Published var seekFlashText: String?
    @Published var seekFlashSide: SeekFlashSide = .right
    @Published var longPressActive = false
    @Published var errorMessage: String?
    @Published var resumeToast: String?
    @Published var isBuffering = false
    @Published var videoTitle: String = ""
    @Published var brightnessHUD: Double?
    @Published var volumeHUD: Double?
    @Published var fillsScreen = false
    @Published var playbackGeneration = 0

    enum SeekFlashSide {
        case left, right
    }

    private(set) var pageURL: URL?
    private(set) var streamURL: URL?
    private(set) var headers = PlaybackHeaders.default
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var bufferObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var hideControlsTask: Task<Void, Never>?
    private var seekFlashTask: Task<Void, Never>?
    private var accumulatedSeek: Double = 0
    private var lastSeekSide: SeekFlashSide?
    private var lastSeekAt: Date?
    private var rateBeforeLongPress: Float = 1.0
    private var wasPlayingBeforeScrub = false
    private var didApplyResume = false
    private var preferredStart: Double?
    private var historySaveTask: Task<Void, Never>?
    private var lastPreviewSeekAt: Date?
    private var brightnessStart: CGFloat = 0.5
    private var volumeStart: Float = 0.5
    private var levelHUDTask: Task<Void, Never>?

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        observePlayer()
    }

    deinit {
        // Observers are removed in `teardown()` from the main actor before release.
    }

    func load(
        pageURL: URL,
        stream: VideoStream,
        headers: PlaybackHeaders,
        title: String,
        startAt: Double?
    ) {
        teardownItemObservers()
        self.pageURL = pageURL
        self.streamURL = stream.url
        self.headers = headers
        self.videoTitle = title
        self.preferredStart = startAt
        self.didApplyResume = false
        self.errorMessage = nil
        self.currentTime = 0
        self.duration = 0
        self.isLive = false
        self.brightnessHUD = nil
        self.volumeHUD = nil

        configureAudioSession()

        let asset = AVURLAsset(url: stream.url, options: headers.avURLAssetOptions)
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        observeItem(item)
        playbackGeneration += 1
        player.play()
        isPlaying = true
        rate = 1.0
        player.rate = 1.0
        scheduleControlsHide()
        startHistoryAutosave()
    }

    func togglePlayPause() {
        guard !isLocked else { return }
        if player.timeControlStatus == .playing {
            player.pause()
            isPlaying = false
            showControls = true
        } else {
            player.play()
            player.rate = rate
            isPlaying = true
            scheduleControlsHide()
        }
    }

    func setSpeed(_ newRate: Float) {
        rate = newRate
        if isPlaying {
            player.rate = newRate
        }
    }

    func seek(to seconds: Double, precise: Bool = true) {
        let clamped = clampTime(seconds)
        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        let tolerance = precise ? CMTime.zero : CMTime(seconds: 0.15, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance)
        currentTime = clamped
    }

    func skip(by delta: Double) {
        seek(to: currentTime + delta)
    }

    func handleDoubleTap(isRightSide: Bool) {
        guard !isLocked else { return }
        let step = Double(AppSettings.shared.seekStep.rawValue)
        let side: SeekFlashSide = isRightSide ? .right : .left
        let signed = isRightSide ? step : -step

        if let lastSeekSide, lastSeekSide == side, let lastSeekAt, Date().timeIntervalSince(lastSeekAt) < 0.85 {
            accumulatedSeek += signed
        } else {
            accumulatedSeek = signed
        }
        lastSeekSide = side
        lastSeekAt = Date()

        skip(by: signed)
        seekFlashSide = side
        let total = abs(accumulatedSeek)
        seekFlashText = (accumulatedSeek >= 0 ? "+" : "-") + "\(Int(total))秒"
        seekFlashTask?.cancel()
        seekFlashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            self?.seekFlashText = nil
            self?.accumulatedSeek = 0
        }
        showControls = true
        scheduleControlsHide()
    }

    func beginScrub() {
        guard !isLocked, duration > 0, !isLive else { return }
        isScrubbing = true
        wasPlayingBeforeScrub = isPlaying
        scrubTarget = currentTime
        scrubDelta = 0
        lastPreviewSeekAt = nil
        player.pause()
        showControls = true
        hideControlsTask?.cancel()
    }

    func updateScrub(translationX: CGFloat, viewWidth: CGFloat) {
        guard isScrubbing, viewWidth > 1, duration > 0 else { return }
        let sensitivity = AppSettings.shared.scrubSensitivity.secondsPerFullWidth
        let delta = Double(translationX / viewWidth) * sensitivity
        scrubDelta = delta
        scrubTarget = clampTime(currentTime + delta)
        previewSeekIfNeeded()
    }

    func updateScrub(toProgress progress: Double) {
        guard duration > 0, !isLive else { return }
        if !isScrubbing {
            beginScrub()
        }
        let clamped = min(max(progress, 0), 1)
        scrubTarget = clampTime(clamped * duration)
        scrubDelta = scrubTarget - currentTime
        previewSeekIfNeeded()
    }

    func endScrub() {
        guard isScrubbing else { return }
        seek(to: scrubTarget, precise: true)
        isScrubbing = false
        lastPreviewSeekAt = nil
        if wasPlayingBeforeScrub {
            player.play()
            player.rate = rate
            isPlaying = true
        }
        scheduleControlsHide()
    }

    func beginBrightnessAdjust() {
        guard !isLocked else { return }
        brightnessStart = BrightnessController.current
        brightnessHUD = Double(brightnessStart)
        hideControlsTask?.cancel()
    }

    func updateBrightness(translationY: CGFloat, viewHeight: CGFloat) {
        guard !isLocked, viewHeight > 1 else { return }
        let delta = Double(-translationY / viewHeight)
        let next = min(max(Double(brightnessStart) + delta, 0.01), 1)
        BrightnessController.set(CGFloat(next))
        brightnessHUD = next
    }

    func endBrightnessAdjust() {
        scheduleLevelHUDHide()
        scheduleControlsHide()
    }

    func beginVolumeAdjust() {
        guard !isLocked else { return }
        volumeStart = SystemVolumeController.shared.current
        volumeHUD = Double(volumeStart)
        hideControlsTask?.cancel()
    }

    func updateVolume(translationY: CGFloat, viewHeight: CGFloat) {
        guard !isLocked, viewHeight > 1 else { return }
        let delta = Float(-translationY / viewHeight)
        let next = min(max(volumeStart + delta, 0), 1)
        SystemVolumeController.shared.set(next)
        volumeHUD = Double(next)
    }

    func endVolumeAdjust() {
        scheduleLevelHUDHide()
        scheduleControlsHide()
    }

    func toggleFillMode() {
        fillsScreen.toggle()
        userInteracted()
    }

    func skipByConfiguredStep(forward: Bool) {
        handleDoubleTap(isRightSide: forward)
    }

    func beginLongPress() {
        guard !isLocked else { return }
        longPressActive = true
        rateBeforeLongPress = rate
        let boosted = Float(AppSettings.shared.longPressSpeed.rawValue)
        if !isPlaying {
            player.play()
            isPlaying = true
        }
        player.rate = boosted
        showControls = true
    }

    func endLongPress() {
        guard longPressActive else { return }
        longPressActive = false
        player.rate = isPlaying ? rateBeforeLongPress : 0
        rate = rateBeforeLongPress
        scheduleControlsHide()
    }

    func toggleLock() {
        isLocked.toggle()
        showControls = true
        if !isLocked {
            scheduleControlsHide()
        }
    }

    func toggleControls() {
        if isLocked {
            showControls = true
            return
        }
        showControls.toggle()
        if showControls {
            scheduleControlsHide()
        }
    }

    func userInteracted() {
        showControls = true
        scheduleControlsHide()
    }

    func persistProgress() {
        guard let pageURL else { return }
        PlaybackHistory.shared.upsert(
            pageURL: pageURL,
            streamURL: streamURL,
            title: videoTitle,
            position: currentTime,
            duration: duration
        )
    }

    func teardown() {
        persistProgress()
        historySaveTask?.cancel()
        hideControlsTask?.cancel()
        seekFlashTask?.cancel()
        levelHUDTask?.cancel()
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        teardownItemObservers()
        player.replaceCurrentItem(with: nil)
        deactivateAudioSessionIfNeeded()
    }

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.2, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self, !self.isScrubbing else { return }
                let seconds = time.seconds
                if seconds.isFinite {
                    self.currentTime = seconds
                }
                if let itemDuration = self.player.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0 {
                    self.duration = itemDuration
                    self.isLive = false
                } else if self.player.currentItem?.duration.isIndefinite == true {
                    self.isLive = true
                }
            }
        }

        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                self?.isPlaying = player.timeControlStatus == .playing
                self?.isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            }
        }
    }

    private func observeItem(_ item: AVPlayerItem) {
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                switch item.status {
                case .readyToPlay:
                    let itemDuration = item.duration.seconds
                    if itemDuration.isFinite, itemDuration > 0 {
                        self.duration = itemDuration
                        self.isLive = false
                    } else {
                        self.isLive = true
                    }
                    self.applyResumeIfNeeded()
                case .failed:
                    self.errorMessage = item.error?.localizedDescription ?? "播放失敗，請改選其他來源或稍後再試。"
                    self.isPlaying = false
                default:
                    break
                }
            }
        }

        bufferObservation = item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                self?.isBuffering = item.isPlaybackBufferEmpty
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.showControls = true
                if let pageURL = self?.pageURL {
                    ResumeStore.clear(url: pageURL)
                }
            }
        }
    }

    private func applyResumeIfNeeded() {
        guard !didApplyResume else { return }
        didApplyResume = true
        let resume = preferredStart
            ?? pageURL.flatMap { ResumeStore.position(for: $0) }
            ?? streamURL.flatMap { ResumeStore.position(for: $0) }
        guard let resume, resume > 3 else { return }
        if duration > 0, resume >= duration - 5 { return }
        seek(to: resume)
        resumeToast = "已從 \(TimeFormatting.clock(resume)) 繼續播放"
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            self?.resumeToast = nil
        }
    }

    private func teardownItemObservers() {
        statusObservation = nil
        bufferObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    private func clampTime(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        if duration > 0 {
            return min(max(0, seconds), duration)
        }
        return max(0, seconds)
    }

    private func previewSeekIfNeeded() {
        let now = Date()
        if let lastPreviewSeekAt, now.timeIntervalSince(lastPreviewSeekAt) < 0.05 {
            return
        }
        lastPreviewSeekAt = now
        seek(to: scrubTarget, precise: false)
    }

    private func scheduleLevelHUDHide() {
        levelHUDTask?.cancel()
        levelHUDTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            self?.brightnessHUD = nil
            self?.volumeHUD = nil
        }
    }

    private func scheduleControlsHide() {
        hideControlsTask?.cancel()
        guard !isLocked else { return }
        hideControlsTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            guard let self, self.isPlaying, !self.isScrubbing, !self.longPressActive else { return }
            guard self.brightnessHUD == nil, self.volumeHUD == nil else { return }
            self.showControls = false
        }
    }

    private func startHistoryAutosave() {
        historySaveTask?.cancel()
        historySaveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                self?.persistProgress()
            }
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
            try session.setActive(true)
        } catch {
            // Playback can still proceed with the default session.
        }
        setIdleTimerDisabled(true)
    }

    private func deactivateAudioSessionIfNeeded() {
        setIdleTimerDisabled(false)
        #if !QUICKPLAY_EXTENSION
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
    }

    private func setIdleTimerDisabled(_ disabled: Bool) {
        #if !QUICKPLAY_EXTENSION
        UIApplication.shared.isIdleTimerDisabled = disabled
        #endif
    }
}
