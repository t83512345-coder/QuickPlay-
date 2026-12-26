import SwiftUI
import UIKit

enum PlaybackPhase: Equatable {
    case idle
    case extracting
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

    let extractor = VideoStreamExtractor()
    let playerModel = PlayerViewModel()

    private var extractTask: Task<Void, Never>?
    weak var hostView: UIView?

    func start(_ request: PlaybackRequest) {
        self.request = request
        extraction = nil
        selectedStream = nil
        phase = .extracting
        extractTask?.cancel()
        extractTask = Task { [weak self] in
            await self?.runExtraction(request)
        }
    }

    func cancelExtraction() {
        extractor.cancel()
        extractTask?.cancel()
        phase = .failed(ExtractionError.cancelled.errorDescription ?? "已取消載入。")
    }

    func play(_ stream: VideoStream) {
        guard let extraction, let request else { return }
        selectedStream = stream
        phase = .playing
        playerModel.load(
            pageURL: request.pageURL,
            stream: stream,
            headers: extraction.headers,
            title: extraction.pageTitle,
            startAt: request.startAt
        )
    }

    func retry() {
        guard let request else { return }
        start(request)
    }

    func shutdown() {
        extractTask?.cancel()
        extractor.cancel()
        playerModel.teardown()
        phase = .idle
    }

    private func runExtraction(_ request: PlaybackRequest) async {
        do {
            let result = try await extractor.extract(from: request.pageURL, attachingTo: hostView)
            guard !Task.isCancelled else { return }
            extraction = result
            if result.streams.count > 1 {
                selectedStream = result.bestStream
                phase = .picking
            } else if let best = result.bestStream {
                play(best)
            } else if result.drmDetected {
                phase = .failed(ExtractionError.drmProtected.localizedDescription)
            } else {
                phase = .failed(ExtractionError.noPlayableStream.localizedDescription)
            }
        } catch is CancellationError {
            phase = .failed(ExtractionError.cancelled.localizedDescription)
        } catch {
            if Task.isCancelled { return }
            phase = .failed(error.localizedDescription)
        }
    }
}

struct PlaybackFlowView: View {
    @StateObject private var coordinator = PlaybackCoordinator()

    let request: PlaybackRequest
    var hostKind: PlayerHostKind
    var onClose: () -> Void
    var onReturnToChrome: () -> Void
    var onHandoffToMainApp: ((Double) -> Void)?

    var body: some View {
        PlaybackFlowContent(
            coordinator: coordinator,
            extractor: coordinator.extractor,
            request: request,
            hostKind: hostKind,
            onClose: onClose,
            onReturnToChrome: onReturnToChrome,
            onHandoffToMainApp: onHandoffToMainApp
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
    var onHandoffToMainApp: ((Double) -> Void)?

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
                    }
                )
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
                        onClose: {
                            coordinator.shutdown()
                            onClose()
                        },
                        onReturnToChrome: {
                            coordinator.playerModel.persistProgress()
                            onReturnToChrome()
                        },
                        onHandoffToMainApp: onHandoffToMainApp == nil ? nil : {
                            let time = coordinator.playerModel.currentTime
                            coordinator.playerModel.persistProgress()
                            onHandoffToMainApp?(time)
                        },
                        onSelectStream: { stream in
                            coordinator.play(stream)
                        }
                    )
                }
            case .failed(let message):
                PlaybackErrorView(
                    message: message,
                    onRetry: { coordinator.retry() },
                    onClose: onClose
                )
            }
        }
        .onDisappear {
            coordinator.shutdown()
        }
    }

    private var streamChoice: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                Text("找到多個影片來源")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.white)
                Text("已自動選取最佳來源，你也可以改選其他畫質或串流。")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.8))

                if let best = coordinator.extraction?.bestStream {
                    Button {
                        coordinator.play(best)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("播放最佳來源")
                                    .font(.headline)
                                Text(best.label)
                                    .font(.caption)
                                    .opacity(0.85)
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
                        ForEach(coordinator.extraction?.streams ?? []) { stream in
                            Button {
                                coordinator.play(stream)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(stream.label)
                                            .foregroundColor(.white)
                                        Text(stream.url.host ?? stream.url.absoluteString)
                                            .font(.caption)
                                            .foregroundColor(.white.opacity(0.65))
                                            .lineLimit(1)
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
                }

                Button("取消", action: onClose)
                    .foregroundColor(.white.opacity(0.85))
                    .frame(maxWidth: .infinity)
            }
            .padding(20)
        }
    }
}
