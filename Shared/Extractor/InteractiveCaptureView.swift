import SwiftUI
import WebKit

struct InteractiveCaptureView: View {
    @ObservedObject var session: InteractiveCaptureSession
    var onTakeover: (ExtractionResult, VideoStream) -> Void
    var onClose: () -> Void

    @State private var showStreamList = false
    @State private var didAutoTakeover = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                InteractiveWebView(session: session)
                    .ignoresSafeArea(edges: .bottom)
            }

            VStack(spacing: 10) {
                if session.liveStreams.filter({ !$0.isAdSuspect }).count > 1 {
                    streamListCard
                }
                if session.bestNonAdStream != nil {
                    takeoverPill
                } else {
                    hintPill
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 22)
        }
        .onChange(of: session.liveStreams.map(\.id)) { _ in
            maybeAutoTakeover()
        }
        .onChange(of: session.autoTakeover) { enabled in
            if enabled {
                maybeAutoTakeover()
            }
        }
        .onDisappear {
            session.tearDown()
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .accessibilityLabel("關閉互動網頁抓片")

            VStack(alignment: .leading, spacing: 2) {
                Text("互動網頁抓片")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                Text(session.pageTitle)
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.7))
                    .lineLimit(1)
            }

            Spacer()

            Button {
                session.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.12), in: Circle())
            }
            .accessibilityLabel("上一頁")

            Button {
                session.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.12), in: Circle())
            }
            .accessibilityLabel("重新載入")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.92))
    }

    private var takeoverPill: some View {
        VStack(spacing: 8) {
            Button {
                Task { await takeover(session.bestNonAdStream) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "play.circle.fill")
                    Text("偵測到影片 · 接管播放")
                        .font(.system(size: 16, weight: .bold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .background(Color.accentColor, in: Capsule())
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            }
            .accessibilityLabel("偵測到影片，接管播放")

            HStack {
                Toggle(isOn: $session.autoTakeover) {
                    Text("自動接管")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                }
                .toggleStyle(.switch)
                .tint(.accentColor)
                .onChange(of: session.autoTakeover) { enabled in
                    AppSettings.shared.interactiveAutoTakeover = enabled
                }

                Spacer()

                if session.preferredStreams.count > 1 {
                    Button(showStreamList ? "隱藏來源" : "選擇來源") {
                        showStreamList.toggle()
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private var hintPill: some View {
        Text(session.statusText)
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.black.opacity(0.72), in: Capsule())
    }

    private var streamListCard: some View {
        Group {
            if showStreamList {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(session.preferredStreams.prefix(6)) { stream in
                        Button {
                            Task { await takeover(stream) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(stream.label)
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(stream.detailLine)
                                        .font(.system(size: 11))
                                        .opacity(0.75)
                                }
                                Spacer()
                                Image(systemName: "play.fill")
                            }
                            .foregroundColor(.white)
                            .padding(10)
                            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
                .padding(10)
                .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    private func maybeAutoTakeover() {
        guard session.autoTakeover, !didAutoTakeover else { return }
        guard let best = session.bestNonAdStream, !best.isAdSuspect, best.isHighConfidence || best.kind == .hls else { return }
        didAutoTakeover = true
        Task { await takeover(best) }
    }

    private func takeover(_ stream: VideoStream?) async {
        guard let stream else { return }
        let result = await session.snapshotForPlayback()
        onTakeover(result, stream)
    }
}

private struct InteractiveWebView: UIViewRepresentable {
    @ObservedObject var session: InteractiveCaptureSession

    func makeUIView(context: Context) -> WKWebView {
        session.makeWebView()
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
