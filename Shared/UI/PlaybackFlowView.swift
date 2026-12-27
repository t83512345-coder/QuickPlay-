import SwiftUI
import UIKit

enum PlaybackPhase: Equatable {
    case idle
    case extracting
    case interactiveCapture
    case picking
    case playing
    case failed(String)
}

@MainActor
final class PlaybackCoordinator: ObservableObject {
    @Published var phase: PlaybackPhase = .idle
    @Published var extraction: ExtractionResult?
    @Published var selectedStream: VideoStream?
    @Published var request: PlaybackRequest?
    @Published var upgradeOffer: VideoStream?
    @Published var upgradeToast: String?

    let extractor = VideoStreamExtractor()
    let playerModel = PlayerViewModel()
    @Published var captureSession: InteractiveCaptureSession?

    private var extractTask: Task<Void, Never>?
    private var liveWatchTask: Task<Void, Never>?
    weak var hostView: UIView?

    func start(_ request: PlaybackRequest) {
        self.request = request
        extraction = nil
        selectedStream = nil
        upgradeOffer = nil
        upgradeToast = nil
        captureSession?.tearDown()
        captureSession = nil
        extractTask?.cancel()
        liveWatchTask?.cancel()
        if request.preferInteractiveCapture {
            openInteractiveCapture()
            return
        }
        phase = .extracting
        extractTask = Task { [weak self] in
            await self?.runExtraction(request)
        }
    }

    func openInteractiveCapture() {
        guard let request else { return }
        extractor.cancel()
        extractTask?.cancel()
        liveWatchTask?.cancel()
        playerModel.teardown()
        let session = InteractiveCaptureSession(pageURL: request.pageURL)
        session.autoTakeover = AppSettings.shared.interactiveAutoTakeover
        captureSession = session
        phase = .interactiveCapture
    }

    func playCaptured(result: ExtractionResult, stream: VideoStream) {
        extraction = result
        captureSession?.tearDown()
        captureSession = nil
        play(stream)
    }

    func cancelExtraction() {
        extractor.cancel()
        extractTask?.cancel()
        liveWatchTask?.cancel()
        phase = .failed(ExtractionError.cancelled.errorDescription ?? "已取消載入。")
    }

    func play(_ stream: VideoStream) {
        guard let extraction, let request else { return }
        selectedStream = stream
        upgradeOffer = nil
        phase = .playing
        var headers = extraction.headers.applying(stream: stream)
        if let referer = request.referer, !referer.isEmpty {
            headers.referer = referer
        }
        playerModel.load(
            pageURL: request.pageURL,
            stream: stream,
            headers: headers,
            title: extraction.pageTitle,
            startAt: request.startAt
        )
    }

    func acceptUpgrade() {
        guard let upgradeOffer else { return }
        play(upgradeOffer)
        upgradeToast = "已改播主影片"
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            self?.upgradeToast = nil
        }
    }

    func dismissUpgrade() {
        upgradeOffer = nil
    }

    func retry() {
        guard let request else { return }
        start(request)
    }

    func shutdown() {
        extractTask?.cancel()
        liveWatchTask?.cancel()
        extractor.cancel()
        captureSession?.tearDown()
        captureSession = nil
        playerModel.teardown()
        phase = .idle
    }

    private func runExtraction(_ request: PlaybackRequest) async {
        do {
            let result = try await extractor.extract(from: request.pageURL, attachingTo: hostView)
            guard !Task.isCancelled else { return }
            extraction = result
            startWatchingLiveStreams()
            if let preferred = request.preferredStreamURL,
               let match = result.streams.first(where: { $0.url == preferred }) {
                play(match)
                return
            }
            if let preferred = request.preferredStreamURL, MediaURLDetector.isPlayableByAVPlayer(preferred) {
                let kind = MediaURLDetector.kind(for: preferred)
                play(VideoStream(
                    url: preferred,
                    kind: kind,
                    label: MediaURLDetector.label(for: preferred, kind: kind),
                    source: "handoff",
                    score: 999
                ))
                return
            }
            let visible = result.playableStreams
            if visible.count > 1 {
                selectedStream = result.bestStream
                phase = .picking
            } else if let best = result.bestStream {
                play(best)
            } else if result.drmDetected {
                phase = .failed(ExtractionError.drmProtected.localizedDescription)
            } else {
                openInteractiveCapture()
            }
        } catch is CancellationError {
            phase = .failed(ExtractionError.cancelled.localizedDescription)
        } catch {
            if Task.isCancelled { return }
            if let extractionError = error as? ExtractionError, extractionError == .drmProtected || extractionError == .cancelled {
                phase = .failed(extractionError.localizedDescription)
            } else {
                openInteractiveCapture()
            }
        }
    }

    private func startWatchingLiveStreams() {
        liveWatchTask?.cancel()
        liveWatchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                self?.applyLiveStreams()
            }
        }
    }

    private func applyLiveStreams() {
        let live = extractor.liveStreams
        guard !live.isEmpty, var extraction else { return }
        if live.map(\.id) != extraction.streams.map(\.id) || live.map(\.score) != extraction.streams.map(\.score) {
            extraction.streams = live
            self.extraction = extraction
        }

        guard phase == .playing, let current = selectedStream else { return }
        guard let best = extraction.bestStream, best.id != current.id else { return }
        guard best.score >= current.score + 120 else { return }

        if current.isLowConfidence || current.isAdSuspect {
            play(best)
            upgradeToast = "已改播主影片"
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                self?.upgradeToast = nil
            }
        } else if upgradeOffer?.id != best.id {
            upgradeOffer = best
        }
    }
}

struct PlaybackFlowView: View {
    @StateObject private var coordinator = PlaybackCoordinator()

    let request: PlaybackRequest
    var hostKind: PlayerHostKind
    var onClose: () -> Void
    var onReturnToChrome: () -> Void
    var onHandoffToMainApp: ((Double, Bool) -> Void)?
    var onGoHome: (() -> Void)? = nil

    var body: some View {
        PlaybackFlowContent(
            coordinator: coordinator,
            extractor: coordinator.extractor,
            request: request,
            hostKind: hostKind,
            onClose: onClose,
            onReturnToChrome: onReturnToChrome,
            onHandoffToMainApp: onHandoffToMainApp,
            onGoHome: onGoHome
        )
    }
}

private struct PlaybackFlowContent: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var extractor: VideoStreamExtractor
    @ObservedObject private var settings = AppSettings.shared
    @State private var didStart = false

    let request: PlaybackRequest
    var hostKind: PlayerHostKind
    var onClose: () -> Void
    var onReturnToChrome: () -> Void
    var onHandoffToMainApp: ((Double, Bool) -> Void)?
    var onGoHome: (() -> Void)? = nil

    var body: some View {
        ZStack {
            HostViewAnchor { view in
                coordinator.hostView = view
                if !didStart {
                    didStart = true
                    settings.reloadFromStore()
                    coordinator.start(request)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(0.01)
            .allowsHitTesting(false)

            switch coordinator.phase {
            case .idle, .extracting:
                LoadingHUDView(
                    title: "正在準備播放",
                    detail: extractor.statusText,
                    foundCount: extractor.foundCount,
                    onCancel: {
                        coordinator.cancelExtraction()
                        onClose()
                    },
                    secondaryTitle: "網頁手動抓片",
                    onSecondary: {
                        coordinator.openInteractiveCapture()
                    }
                )
            case .interactiveCapture:
                if let session = coordinator.captureSession {
                    InteractiveCaptureView(
                        session: session,
                        onTakeover: { result, stream in
                            coordinator.playCaptured(result: result, stream: stream)
                        },
                        onClose: {
                            coordinator.shutdown()
                            onClose()
                        }
                    )
                }
            case .picking:
                streamChoice
            case .playing:
                if let extraction = coordinator.extraction, let stream = coordinator.selectedStream {
                    CustomPlayerView(
                        viewModel: coordinator.playerModel,
                        hostKind: hostKind,
                        streams: extraction.streams,
                        selectedStreamID: stream.id,
                        showChromeReturn: settings.showChromeReturnButton,
                        upgradeOffer: coordinator.upgradeOffer,
                        upgradeToast: coordinator.upgradeToast,
                        enableAISubtitlesOnAppear: request.enableAISubtitles,
                        onClose: {
                            coordinator.shutdown()
                            onClose()
                        },
                        onReturnToChrome: {
                            coordinator.playerModel.persistProgress()
                            onReturnToChrome()
                        },
                        onHandoffToMainApp: onHandoffToMainApp == nil ? nil : { enableAI in
                            let time = coordinator.playerModel.currentTime
                            coordinator.playerModel.persistProgress()
                            onHandoffToMainApp?(time, enableAI)
                        },
                        onGoHome: {
                            coordinator.shutdown()
                            if let onGoHome {
                                onGoHome()
                            } else {
                                onClose()
                            }
                        },
                        onSelectStream: { stream in
                            coordinator.play(stream)
                        },
                        onManualCapture: {
                            coordinator.openInteractiveCapture()
                        },
                        onAcceptUpgrade: {
                            coordinator.acceptUpgrade()
                        },
                        onDismissUpgrade: {
                            coordinator.dismissUpgrade()
                        }
                    )
                }
            case .failed(let message):
                PlaybackErrorView(
                    message: message,
                    onRetry: { coordinator.retry() },
                    onClose: onClose,
                    secondaryTitle: "網頁手動抓片",
                    onSecondary: { coordinator.openInteractiveCapture() }
                )
            }
        }
        .onDisappear {
            coordinator.shutdown()
        }
    }

    private var streamChoice: some View {
        let grouped = MediaURLDetector.rankedForPicker(from: coordinator.extraction?.streams ?? [])
        return ZStack {
            Color.black.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                Text("找到多個影片來源")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.white)
                Text("已自動選取最可能的主影片。側欄或橫幅廣告會排在後面，你也可以改選其他來源。")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.8))

                if let best = coordinator.extraction?.bestStream {
                    Button {
                        coordinator.play(best)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("播放主影片")
                                    .font(.headline)
                                Text(best.label)
                                    .font(.caption)
                                    .opacity(0.85)
                                Text(best.detailLine)
                                    .font(.caption2)
                                    .opacity(0.75)
                            }
                            Spacer()
                            Image(systemName: "play.fill")
                        }
                        .foregroundColor(.white)
                        .padding()
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }

                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(grouped.primary) { stream in
                            streamChoiceRow(stream)
                        }
                        if !grouped.ads.isEmpty {
                            Text("疑似廣告來源")
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(.orange.opacity(0.95))
                                .padding(.top, 6)
                            ForEach(grouped.ads) { stream in
                                streamChoiceRow(stream)
                            }
                        }
                    }
                }

                Button("取消", action: onClose)
                    .foregroundColor(.white.opacity(0.85))
                    .frame(maxWidth: .infinity)
            }
            .padding(20)
        }
    }

    private func streamChoiceRow(_ stream: VideoStream) -> some View {
        Button {
            coordinator.play(stream)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(stream.label)
                        .foregroundColor(.white)
                    Text(stream.detailLine)
                        .font(.caption)
                        .foregroundColor(stream.isAdSuspect ? .orange.opacity(0.9) : .white.opacity(0.65))
                        .lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundColor(.white.opacity(0.6))
            }
            .padding()
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}
