import SwiftUI
import UIKit

struct ActionRootView: View {
    let pageURL: URL?
    weak var hostController: UIViewController?
    var extensionContext: NSExtensionContext?
    var onClose: () -> Void

    @ObservedObject private var settings = AppSettings.shared
    @State private var didRoute = false
    @State private var handoffMessage: String?

    var body: some View {
        Group {
            if let pageURL {
                if let handoffMessage {
                    PlaybackErrorView(message: handoffMessage, onRetry: nil, onClose: onClose)
                } else if settings.effectiveLaunchMode == .mainApp && !didRoute {
                    LoadingHUDView(
                        title: "正在開啟完整模式",
                        detail: "即將跳轉 QuickPlay 主 App…",
                        foundCount: 0,
                        onCancel: onClose
                    )
                    .onAppear(perform: openMainAppIfNeeded)
                } else {
                    PlaybackFlowView(
                        request: PlaybackRequest(pageURL: pageURL, startAt: nil, source: "chrome"),
                        hostKind: .actionExtension,
                        onClose: onClose,
                        onReturnToChrome: onClose,
                        onHandoffToMainApp: { timestamp, enableAI in
                            handoffToMainApp(pageURL: pageURL, timestamp: timestamp, enableAISubtitles: enableAI)
                        },
                        onGoHome: {
                            openHomeInMainApp()
                        }
                    )
                }
            } else {
                PlaybackErrorView(
                    message: "沒有收到可播放的網址。請從 Chrome 分享選單重新開啟 QuickPlay。",
                    onRetry: nil,
                    onClose: onClose
                )
            }
        }
        .ignoresSafeArea()
        .onAppear {
            AppSettings.shared.reloadFromStore()
        }
    }

    private func openMainAppIfNeeded() {
        guard !didRoute, let pageURL else { return }
        didRoute = true
        handoffToMainApp(pageURL: pageURL, timestamp: nil, enableAISubtitles: false)
    }

    private func handoffToMainApp(pageURL: URL, timestamp: Double?, enableAISubtitles: Bool) {
        guard let deepLink = DeepLink.playURL(
            for: pageURL,
            timestamp: timestamp,
            source: "chrome",
            enableAISubtitles: enableAISubtitles
        ) else {
            handoffMessage = "無法建立主 App 連結。"
            return
        }
        openMainApp(deepLink)
    }

    private func openHomeInMainApp() {
        guard let deepLink = DeepLink.homeURL() else {
            onClose()
            return
        }
        openMainApp(deepLink)
    }

    private func openMainApp(_ deepLink: URL) {
        URLOpening.open(deepLink, from: hostController, extensionContext: extensionContext) { opened in
            DispatchQueue.main.async {
                if opened {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        onClose()
                    }
                } else {
                    handoffMessage = "無法開啟 QuickPlay 主 App。請確認已安裝，或改用 Action Extension 直開模式。"
                    didRoute = true
                }
            }
        }
    }
}
