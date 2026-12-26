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
    var onClose: () -> Void
    var onReturnToChrome: () -> Void
    var onHandoffToMainApp: (() -> Void)?
    var onSelectStream: (VideoStream) -> Void
    var onAcceptUpgrade: (() -> Void)? = nil
    var onDismissUpgrade: (() -> Void)? = nil

    @StateObject private var pipController = PictureInPictureController()
    @State private var showSpeedMenu = false
    @State private var showStreamPicker = false
    @State private var isLandscape = false
    @State private var dragOffset: CGFloat = 0
    @State private var sceneView: UIView?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                HostViewAnchor { view in
                    sceneView = view
                }
                .frame(width: 0, height: 0)

                PlayerLayerView(player: viewModel.player) { layer in
                    if hostKind == .mainApp {
                        pipController.attach(to: layer)
                    }
                }
                .ignoresSafeArea()

                PlayerGestureView(
                    isLocked: viewModel.isLocked,
                    onSingleTap: { viewModel.toggleControls() },
                    onDoubleTapLeft: { viewModel.handleDoubleTap(isRightSide: false) },
                    onDoubleTapRight: { viewModel.handleDoubleTap(isRightSide: true) },
                    onPanBegan: { viewModel.beginScrub() },
                    onPanChanged: { translation, width in
                        viewModel.updateScrub(translationX: translation, viewWidth: width)
                    },
                    onPanEnded: { viewModel.endScrub() },
                    onLongPressBegan: { viewModel.beginLongPress() },
                    onLongPressEnded: { viewModel.endLongPress() }
                )
                .ignoresSafeArea()

                if viewModel.isBuffering && !viewModel.isScrubbing {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(1.2)
                }

                seekFlashOverlay
                scrubHUD
                longPressBadge
                resumeToast
                upgradeToastOverlay
                upgradeBanner
                errorOverlay

                if viewModel.showControls || viewModel.isLocked {
                    controlsOverlay(size: geo.size)
                }
            }
            .offset(y: dragOffset)
            .gesture(dismissDrag)
            .statusBarHidden(true)
            .onAppear {
                viewModel.userInteracted()
            }
            .onDisappear {
                restorePortrait()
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
        }
        .background(Color.black)
    }

    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                guard hostKind == .actionExtension, !viewModel.isLocked else { return }
                if value.translation.height > 0, abs(value.translation.height) > abs(value.translation.width) {
                    dragOffset = value.translation.height
                }
            }
            .onEnded { value in
                guard hostKind == .actionExtension, !viewModel.isLocked else {
                    dragOffset = 0
                    return
                }
                if value.translation.height > 120 {
                    onClose()
                } else {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        dragOffset = 0
                    }
                }
            }
    }

    @ViewBuilder
    private var seekFlashOverlay: some View {
        if let text = viewModel.seekFlashText {
            HStack {
                if viewModel.seekFlashSide == .right { Spacer() }
                Text(text)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(.horizontal, 36)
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
                    .foregroundColor(.white.opacity(0.9))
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
    private var longPressBadge: some View {
        if viewModel.longPressActive {
            VStack {
                Text(String(format: "%.1fx 快轉中", AppSettings.shared.longPressSpeed.rawValue))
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
        if let toast = viewModel.resumeToast {
            VStack {
                Spacer()
                Text(toast)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(.bottom, 110)
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var upgradeToastOverlay: some View {
        if let toast = upgradeToast {
            VStack {
                Spacer()
                Text(toast)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(.bottom, 110)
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
        VStack(spacing: 0) {
            topBar
            Spacer()
            if !viewModel.isLocked {
                bottomBar
            } else {
                lockedHint
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            if hostKind == .mainApp, showChromeReturn {
                Button(action: onReturnToChrome) {
                    Label("Chrome", systemImage: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.55), in: Capsule())
                }
                .accessibilityLabel("返回 Chrome")
            } else {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .accessibilityLabel("關閉")
            }

            Text(viewModel.videoTitle)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(1)
            Spacer()

            if hostKind == .actionExtension, let onHandoffToMainApp {
                Button(action: onHandoffToMainApp) {
                    Text("完整模式")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(.black.opacity(0.55), in: Capsule())
                }
            }

            Button {
                viewModel.toggleLock()
            } label: {
                Image(systemName: viewModel.isLocked ? "lock.fill" : "lock.open")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .accessibilityLabel(viewModel.isLocked ? "解除鎖定" : "鎖定手勢")
        }
    }

    private var lockedHint: some View {
        Text("已鎖定手勢，點一下畫面可顯示解鎖")
            .font(.footnote)
            .foregroundColor(.white.opacity(0.85))
            .padding(.bottom, 18)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            scrubber
            HStack(spacing: 14) {
                Button {
                    viewModel.togglePlayPause()
                } label: {
                    Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                }

                Button {
                    showSpeedMenu = true
                    viewModel.userInteracted()
                } label: {
                    Text(speedLabel(viewModel.rate))
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .frame(minWidth: 48, minHeight: 44)
                }

                if streams.count > 1 {
                    Button {
                        showStreamPicker = true
                        viewModel.userInteracted()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "rectangle.stack")
                                .font(.system(size: 14, weight: .semibold))
                            Text("來源")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .background(.white.opacity(0.14), in: Capsule())
                    }
                    .accessibilityLabel("選擇影片來源")
                }

                Spacer()

                Button {
                    toggleOrientation()
                } label: {
                    Image(systemName: isLandscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("切換方向")

                if hostKind == .mainApp, pipController.isSupported {
                    Button {
                        pipController.toggle()
                    } label: {
                        Image(systemName: "pip.enter")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("子母畫面")
                }

                Button(action: closeOrChrome) {
                    Text(hostKind == .mainApp && showChromeReturn ? "← Chrome" : "關閉")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(Color.accentColor.opacity(0.95), in: Capsule())
                }
            }
        }
        .padding(12)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var scrubber: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let progress = progressValue(viewModel.isScrubbing ? viewModel.scrubTarget : viewModel.currentTime)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.25))
                        .frame(height: 4)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: width * progress, height: 4)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 16, height: 16)
                        .offset(x: max(0, width * progress - 8))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard !viewModel.isLocked, viewModel.duration > 0, !viewModel.isLive else { return }
                            if !viewModel.isScrubbing {
                                viewModel.beginScrub()
                            }
                            let ratio = min(max(value.location.x / width, 0), 1)
                            let target = ratio * viewModel.duration
                            viewModel.scrubTarget = target
                            viewModel.scrubDelta = target - viewModel.currentTime
                            viewModel.seek(to: target, precise: false)
                        }
                        .onEnded { _ in
                            viewModel.endScrub()
                        }
                )
            }
            .frame(height: 44)

            HStack {
                Text(TimeFormatting.clock(viewModel.currentTime))
                Spacer()
                if viewModel.isLive {
                    Text("直播")
                } else {
                    Text("-" + TimeFormatting.clock(max(viewModel.duration - viewModel.currentTime, 0)))
                }
            }
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundColor(.white.opacity(0.9))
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

    private func toggleOrientation() {
        isLandscape.toggle()
        requestOrientation(isLandscape ? .landscapeRight : .portrait)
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
