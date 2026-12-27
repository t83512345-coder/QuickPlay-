import AVFoundation
import SwiftUI
import UIKit

enum PlayerHostKind {
    case mainApp
    case actionExtension
}

struct CustomPlayerView: View {
    @ObservedObject var viewModel: PlayerViewModel
    var hostKind: PlayerHostKind
    var streams: [VideoStream]
    var selectedStreamID: String
    var showChromeReturn: Bool
    var upgradeOffer: VideoStream? = nil
    var upgradeToast: String? = nil
    var enableAISubtitlesOnAppear: Bool = false
    var onClose: () -> Void
    var onReturnToChrome: () -> Void
    var onHandoffToMainApp: ((Bool) -> Void)?
    var onGoHome: (() -> Void)? = nil
    var onSelectStream: (VideoStream) -> Void
    var onAcceptUpgrade: (() -> Void)? = nil
    var onDismissUpgrade: (() -> Void)? = nil
    var onManualCapture: (() -> Void)? = nil

    @StateObject private var pipController = PictureInPictureController()
    @StateObject private var subtitleSession = SubtitleSession()
    @StateObject private var faceFilters = FaceFilterController()
    @State private var showSpeedMenu = false
    @State private var showStreamPicker = false
    @State private var showSubtitleSheet = false
    @State private var isLandscape = false
    @State private var sceneView: UIView?
    @State private var didAutoEnableSubtitles = false
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                HostViewAnchor { view in
                    sceneView = view
                }
                .frame(width: 0, height: 0)

                PlayerLayerView(player: viewModel.player, fillsScreen: viewModel.fillsScreen) { layer in
                    if hostKind == .mainApp {
                        pipController.attach(to: layer)
                    }
                }
                .opacity(faceFilters.isEnabled ? 0.01 : 1)
                .ignoresSafeArea()

                if faceFilters.isEnabled {
                    FaceFilterMetalView(
                        player: viewModel.player,
                        fillsScreen: viewModel.fillsScreen,
                        controller: faceFilters
                    )
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }

                PlayerGestureView(
                    isLocked: viewModel.isLocked,
                    onSingleTap: { viewModel.toggleControls() },
                    onDoubleTapLeft: { viewModel.handleDoubleTap(isRightSide: false) },
                    onDoubleTapRight: { viewModel.handleDoubleTap(isRightSide: true) },
                    onPanBegan: { axis in
                        switch axis {
                        case .horizontal:
                            viewModel.beginScrub()
                        case .verticalLeft:
                            viewModel.beginBrightnessAdjust()
                        case .verticalRight:
                            viewModel.beginVolumeAdjust()
                        }
                    },
                    onPanChanged: { axis, translation, size in
                        switch axis {
                        case .horizontal:
                            viewModel.updateScrub(translationX: translation.x, viewWidth: size.width)
                        case .verticalLeft:
                            viewModel.updateBrightness(translationY: translation.y, viewHeight: size.height)
                        case .verticalRight:
                            viewModel.updateVolume(translationY: translation.y, viewHeight: size.height)
                        }
                    },
                    onPanEnded: { axis in
                        switch axis {
                        case .horizontal:
                            viewModel.endScrub()
                        case .verticalLeft:
                            viewModel.endBrightnessAdjust()
                        case .verticalRight:
                            viewModel.endVolumeAdjust()
                        }
                    },
                    onLongPressBegan: { viewModel.beginLongPress() },
                    onLongPressEnded: { viewModel.endLongPress() }
                )
                .ignoresSafeArea()

                if viewModel.isBuffering && !viewModel.isScrubbing {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(1.2)
                        .allowsHitTesting(false)
                }

                seekFlashOverlay
                scrubHUD
                levelHUD
                longPressBadge
                resumeToast
                upgradeToastOverlay
                upgradeBanner
                errorOverlay
                SubtitleOverlayView(
                    session: subtitleSession,
                    controlsVisible: viewModel.showControls || viewModel.isLocked
                )
                AppleTranslationHost(session: subtitleSession)

                if viewModel.showControls || viewModel.isLocked {
                    controlsOverlay(size: geo.size)
                }

                if faceFilters.showDrawer, !viewModel.isLocked {
                    VStack {
                        Spacer()
                        FaceFilterDrawer(controller: faceFilters)
                    }
                }
            }
            .statusBarHidden(true)
            .onAppear {
                viewModel.userInteracted()
                bindSubtitles()
                autoEnableSubtitlesIfNeeded()
            }
            .onDisappear {
                subtitleSession.stop()
                faceFilters.renderer.detach()
                restorePortrait()
            }
            .onChange(of: viewModel.playbackGeneration) { _ in
                subtitleSession.playbackDidReset(
                    player: viewModel.player,
                    streamURL: viewModel.streamURL,
                    headers: viewModel.headers
                )
                faceFilters.renderer.bind(item: viewModel.player.currentItem)
            }
            .onChange(of: faceFilters.settings) { settings in
                faceFilters.renderer.update(settings: settings)
            }
            .onChange(of: viewModel.currentTime) { time in
                subtitleSession.tick(currentTime: time, isPlaying: viewModel.isPlaying)
            }
            .confirmationDialog("播放速度", isPresented: $showSpeedMenu, titleVisibility: .visible) {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0], id: \.self) { speed in
                    Button(speedLabel(Float(speed))) {
                        viewModel.setSpeed(Float(speed))
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: $showStreamPicker) {
                StreamPickerView(streams: streams, selectedID: selectedStreamID) { stream in
                    showStreamPicker = false
                    onSelectStream(stream)
                }
            }
            .sheet(isPresented: $showSubtitleSheet) {
                SubtitleControlSheet {
                    showSubtitleSheet = false
                    viewModel.userInteracted()
                }
            }
            .sheet(isPresented: $subtitleSession.showHandoffPrompt) {
                SubtitleHandoffSheet(
                    onHandoff: {
                        subtitleSession.showHandoffPrompt = false
                        onHandoffToMainApp?(true)
                    },
                    onCancel: {
                        subtitleSession.showHandoffPrompt = false
                    }
                )
            }
        }
        .background(Color.black)
    }

    @ViewBuilder
    private var seekFlashOverlay: some View {
        if let text = viewModel.seekFlashText {
            HStack {
                if viewModel.seekFlashSide == .right { Spacer() }
                VStack(spacing: 8) {
                    Image(systemName: viewModel.seekFlashSide == .right ? "goforward" : "gobackward")
                        .font(.system(size: 28, weight: .semibold))
                    Text(text)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
                .background(.black.opacity(0.5), in: Circle())
                .padding(.horizontal, 42)
                if viewModel.seekFlashSide == .left { Spacer() }
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var scrubHUD: some View {
        if viewModel.isScrubbing {
            VStack(spacing: 10) {
                Text(TimeFormatting.clock(viewModel.scrubTarget))
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                Text(TimeFormatting.signedDelta(viewModel.scrubDelta))
                    .font(.system(size: 18, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.92))
                ProgressView(value: progressValue(viewModel.scrubTarget))
                    .tint(.white)
                    .frame(width: 220)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var levelHUD: some View {
        if let brightness = viewModel.brightnessHUD {
            verticalLevelHUD(icon: brightnessIcon(brightness), value: brightness, title: "亮度")
        } else if let volume = viewModel.volumeHUD {
            verticalLevelHUD(icon: volumeIcon(volume), value: volume, title: "音量")
        }
    }

    private func verticalLevelHUD(icon: String, value: Double, title: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .semibold))
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(Color.white.opacity(0.22))
                    .frame(width: 8, height: 132)
                Capsule()
                    .fill(Color.white)
                    .frame(width: 8, height: max(8, 132 * value))
            }
            Text("\(Int((value * 100).rounded()))%")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.8))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var longPressBadge: some View {
        if viewModel.longPressActive {
            VStack {
                Text(String(format: "%.1fx ▶▶", AppSettings.shared.longPressSpeed.rawValue))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(.top, 18)
                Spacer()
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var resumeToast: some View {
        toastCapsule(viewModel.resumeToast)
    }

    @ViewBuilder
    private var upgradeToastOverlay: some View {
        toastCapsule(upgradeToast)
    }

    @ViewBuilder
    private func toastCapsule(_ toast: String?) -> some View {
        if let toast {
            VStack {
                Spacer()
                Text(toast)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(.bottom, 118)
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var upgradeBanner: some View {
        if let offer = upgradeOffer {
            VStack {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("找到更完整的主影片")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                        Text(offer.detailLine)
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.82))
                            .lineLimit(2)
                    }
                    Spacer()
                    Button("改播主影片") {
                        onAcceptUpgrade?()
                    }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.accentColor, in: Capsule())
                    Button {
                        onDismissUpgrade?()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white.opacity(0.85))
                            .frame(width: 28, height: 28)
                    }
                    .accessibilityLabel("關閉提示")
                }
                .padding(12)
                .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 12)
                .padding(.top, 56)
                Spacer()
            }
        }
    }

    @ViewBuilder
    private var errorOverlay: some View {
        if let message = viewModel.errorMessage {
            VStack(spacing: 12) {
                Text("播放失敗")
                    .font(.headline)
                    .foregroundColor(.white)
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                if streams.count > 1 {
                    Button("選擇其他來源") { showStreamPicker = true }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(24)
        }
    }

    private func controlsOverlay(size: CGSize) -> some View {
        ZStack {
            VStack(spacing: 0) {
                topBar
                Spacer()
                    .allowsHitTesting(false)
                if viewModel.isLocked {
                    lockedHint
                } else {
                    bottomBar
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, isLandscape ? 4 : 8)
            .padding(.bottom, isLandscape ? 2 : 8)

            if !viewModel.isLocked {
                centerControls
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button(action: closeOrChrome) {
                if hostKind == .mainApp, showChromeReturn {
                    Label("Chrome", systemImage: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, isLandscape ? 5 : 8)
                        .background(.black.opacity(0.55), in: Capsule())
                } else {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.55), in: Circle())
                }
            }
            .accessibilityLabel(hostKind == .mainApp && showChromeReturn ? "返回 Chrome" : "關閉")

            Button {
                subtitleSession.stop()
                viewModel.teardown()
                onGoHome?()
            } label: {
                Label("首頁", systemImage: "house")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, isLandscape ? 5 : 8)
                    .background(.black.opacity(0.55), in: Capsule())
            }
            .accessibilityLabel("回 QuickPlay 首頁")

            Text(viewModel.videoTitle)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(1)
            Spacer()

            pillButton(viewModel.fillsScreen ? "填充" : "適應", systemImage: viewModel.fillsScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                viewModel.toggleFillMode()
            }
            .accessibilityLabel(viewModel.fillsScreen ? "符合畫面" : "填滿畫面")

            iconButton(isLandscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate") {
                toggleOrientation()
            }
            .accessibilityLabel("切換方向")

            if hostKind == .mainApp, pipController.isSupported {
                iconButton("pip.enter") {
                    pipController.toggle()
                }
                .accessibilityLabel("子母畫面")
            }

            if streams.count > 1 {
                pillButton("來源", systemImage: "rectangle.stack") {
                    showStreamPicker = true
                    viewModel.userInteracted()
                }
                .accessibilityLabel("選擇影片來源")
            }

            if onManualCapture != nil {
                pillButton("抓片", systemImage: "safari") {
                    onManualCapture?()
                    viewModel.userInteracted()
                }
                .accessibilityLabel("網頁手動抓片")
            }
        }
    }

    private var centerControls: some View {
        HStack(spacing: 36) {
            Button {
                viewModel.skipByConfiguredStep(forward: false)
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "gobackward")
                        .font(.system(size: 28, weight: .semibold))
                    Text("-\(settings.seekStep.rawValue)秒")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundColor(.white)
                .frame(width: 64, height: 64)
                .background(.black.opacity(0.38), in: Circle())
            }
            .accessibilityLabel("快退 \(settings.seekStep.rawValue) 秒")

            Button {
                viewModel.togglePlayPause()
            } label: {
                Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 76, height: 76)
                    .background(.black.opacity(0.45), in: Circle())
            }
            .accessibilityLabel(viewModel.isPlaying ? "暫停" : "播放")

            Button {
                viewModel.skipByConfiguredStep(forward: true)
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "goforward")
                        .font(.system(size: 28, weight: .semibold))
                    Text("+\(settings.seekStep.rawValue)秒")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundColor(.white)
                .frame(width: 64, height: 64)
                .background(.black.opacity(0.38), in: Circle())
            }
            .accessibilityLabel("快轉 \(settings.seekStep.rawValue) 秒")
        }
    }

    private var lockedHint: some View {
        HStack {
            Button {
                viewModel.toggleLock()
            } label: {
                Label("解除鎖定", systemImage: "lock.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.55), in: Capsule())
            }
            Spacer()
        }
        .padding(.bottom, 8)
    }

    private var bottomBar: some View {
        VStack(spacing: 5) {
            scrubber
            HStack(spacing: 8) {
                Button {
                    showSpeedMenu = true
                    viewModel.userInteracted()
                } label: {
                    Text(speedLabel(viewModel.rate))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .frame(height: 27)
                        .background(.white.opacity(0.14), in: Capsule())
                }
                .accessibilityLabel("播放速度")

                Button {
                    viewModel.toggleLock()
                } label: {
                    Image(systemName: "lock.open")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 27, height: 27)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .accessibilityLabel("鎖定手勢")

                subtitleHUDButton

                Button {
                    faceFilters.showDrawer.toggle()
                    viewModel.userInteracted()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: faceFilters.isEnabled ? "face.smiling" : "wand.and.stars")
                            .font(.system(size: 11, weight: .semibold))
                        Text("濾鏡")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .frame(height: 27)
                    .background(
                        (faceFilters.isEnabled ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.14)),
                        in: Capsule()
                    )
                }
                .accessibilityLabel("即時人臉濾鏡")

                Spacer()

                if hostKind == .actionExtension {
                    Button {
                        settings.extensionLaunchMode = settings.extensionLaunchMode == .mainApp ? .actionExtension : .mainApp
                    } label: {
                        Text(settings.extensionLaunchMode == .mainApp ? "主App開" : "直開")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .frame(height: 27)
                            .background(.white.opacity(0.14), in: Capsule())
                    }
                    .accessibilityLabel("預設用主App開")

                    if let onHandoffToMainApp {
                        Button {
                            onHandoffToMainApp(false)
                        } label: {
                            Text("完整模式")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 8)
                                .frame(height: 27)
                                .background(Color.accentColor.opacity(0.95), in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, isLandscape ? 4 : 8)
        .background(
            LinearGradient(
                colors: [
                    Color.black.opacity(0),
                    Color.black.opacity(0.42),
                    Color.black.opacity(0.68)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var scrubber: some View {
        HStack(spacing: 8) {
            Text(TimeFormatting.clock(viewModel.isScrubbing ? viewModel.scrubTarget : viewModel.currentTime))
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.92))
                .frame(minWidth: 38, alignment: .leading)

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let progress = progressValue(viewModel.isScrubbing ? viewModel.scrubTarget : viewModel.currentTime)
                let thumb: CGFloat = viewModel.isScrubbing ? 16 : 12
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.25))
                        .frame(height: viewModel.isScrubbing ? 5 : 4)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: width * progress, height: viewModel.isScrubbing ? 5 : 4)
                    Circle()
                        .fill(Color.white)
                        .frame(width: thumb, height: thumb)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .offset(x: max(0, width * progress - thumb / 2))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard !viewModel.isLocked, viewModel.duration > 0, !viewModel.isLive else { return }
                            let ratio = min(max(value.location.x / width, 0), 1)
                            viewModel.updateScrub(toProgress: ratio)
                        }
                        .onEnded { _ in
                            viewModel.endScrub()
                        }
                )
            }
            .frame(height: 22)

            Text(viewModel.isLive ? "直播" : TimeFormatting.clock(viewModel.duration))
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.92))
                .frame(minWidth: 38, alignment: .trailing)
        }
    }

    private var subtitleHUDButton: some View {
        HStack(spacing: 6) {
            Button {
                subtitleSession.toggle()
                viewModel.userInteracted()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "captions.bubble")
                        .font(.system(size: 11, weight: .semibold))
                    Text("AI字幕")
                        .font(.caption.weight(.semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 8)
                .frame(height: 27)
                .background(
                    (subtitleSession.isEnabled ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.14)),
                    in: Capsule()
                )
            }
            .accessibilityLabel(subtitleSession.isEnabled ? "關閉 AI 字幕" : "開啟 AI 字幕")
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                    showSubtitleSheet = true
                    viewModel.userInteracted()
                }
            )

            Button {
                showSubtitleSheet = true
                viewModel.userInteracted()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 27, height: 27)
                    .background(.white.opacity(0.14), in: Capsule())
            }
            .accessibilityLabel("AI 字幕選項")
        }
    }

    private func bindSubtitles() {
        subtitleSession.bind(
            player: viewModel.player,
            streamURL: viewModel.streamURL,
            headers: viewModel.headers
        )
    }

    private func autoEnableSubtitlesIfNeeded() {
        guard enableAISubtitlesOnAppear, !didAutoEnableSubtitles else { return }
        didAutoEnableSubtitles = true
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            await subtitleSession.start()
        }
    }

    private func pillButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(.black.opacity(0.55), in: Capsule())
        }
    }

    private func iconButton(_ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 32, height: 32)
                .background(.black.opacity(0.55), in: Circle())
        }
    }

    private func progressValue(_ time: Double) -> Double {
        guard viewModel.duration > 0 else { return 0 }
        return min(max(time / viewModel.duration, 0), 1)
    }

    private func speedLabel(_ rate: Float) -> String {
        if abs(rate - rate.rounded()) < 0.01 {
            return String(format: "%.1fx", rate)
        }
        return String(format: "%gx", rate)
    }

    private func closeOrChrome() {
        if hostKind == .mainApp, showChromeReturn {
            onReturnToChrome()
        } else {
            onClose()
        }
    }

    private func brightnessIcon(_ value: Double) -> String {
        if value < 0.2 { return "sun.min" }
        if value > 0.75 { return "sun.max.fill" }
        return "sun.max"
    }

    private func volumeIcon(_ value: Double) -> String {
        if value <= 0.001 { return "speaker.slash.fill" }
        if value < 0.35 { return "speaker.wave.1.fill" }
        if value < 0.7 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func toggleOrientation() {
        isLandscape.toggle()
        requestOrientation(isLandscape ? .landscapeRight : .portrait)
        viewModel.userInteracted()
    }

    private func restorePortrait() {
        requestOrientation(.portrait)
    }

    private func requestOrientation(_ orientation: UIInterfaceOrientationMask) {
        OrientationHelper.request(orientation, from: sceneView)
    }
}

struct StreamPickerView: View {
    let streams: [VideoStream]
    let selectedID: String
    var onPick: (VideoStream) -> Void

    @State private var showAds = false

    private var grouped: (primary: [VideoStream], ads: [VideoStream]) {
        MediaURLDetector.rankedForPicker(from: streams)
    }

    var body: some View {
        NavigationStack {
            List {
                if grouped.primary.isEmpty && grouped.ads.isEmpty {
                    Text("目前沒有可切換的來源")
                        .foregroundColor(.secondary)
                }

                ForEach(grouped.primary) { stream in
                    streamRow(stream)
                }

                if !grouped.ads.isEmpty {
                    Section {
                        if showAds {
                            ForEach(grouped.ads) { stream in
                                streamRow(stream)
                            }
                        } else {
                            Button("顯示 \(grouped.ads.count) 個疑似廣告來源") {
                                showAds = true
                            }
                        }
                    } header: {
                        Text("疑似廣告")
                    } footer: {
                        Text("這些來源比較像側欄、橫幅或片頭廣告，預設不會自動播放。")
                    }
                }
            }
            .navigationTitle("選擇影片來源")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    private func streamRow(_ stream: VideoStream) -> some View {
        Button {
            onPick(stream)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(stream.label)
                            .foregroundColor(.primary)
                        if stream.isAdSuspect {
                            Text("廣告")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange, in: Capsule())
                        }
                    }
                    Text(stream.detailLine)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(stream.url.absoluteString)
                        .font(.caption2)
                        .foregroundColor(.secondary.opacity(0.85))
                        .lineLimit(2)
                }
                Spacer()
                if stream.id == selectedID {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.accentColor)
                }
            }
        }
    }
}
