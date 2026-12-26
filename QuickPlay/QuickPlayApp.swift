import SwiftUI

@main
struct QuickPlayApp: App {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var history = PlaybackHistory.shared
    @State private var incomingRequest: PlaybackRequest?
    @State private var incomingHome = false

    var body: some Scene {
        WindowGroup {
            RootView(incomingRequest: $incomingRequest, incomingHome: $incomingHome)
                .environmentObject(settings)
                .environmentObject(history)
                .onOpenURL { url in
                    if DeepLink.isHome(url) {
                        incomingHome = true
                        incomingRequest = nil
                        return
                    }
                    if let parsed = DeepLink.parse(url) {
                        incomingHome = false
                        incomingRequest = PlaybackRequest(
                            pageURL: parsed.pageURL,
                            startAt: parsed.timestamp,
                            source: parsed.source ?? "chrome",
                            enableAISubtitles: parsed.enableAISubtitles,
                            preferredStreamURL: parsed.streamURL,
                            referer: parsed.referer
                        )
                    }
                }
        }
    }
}

struct RootView: View {
    @Binding var incomingRequest: PlaybackRequest?
    @Binding var incomingHome: Bool
    @State private var activeRequest: PlaybackRequest?

    var body: some View {
        ZStack {
            MainTabView { request in
                activeRequest = request
            }

            if let activeRequest {
                MainPlayerScreen(request: activeRequest) {
                    self.activeRequest = nil
                }
                .transition(.opacity)
                .zIndex(1)
            }
        }
        .onChange(of: incomingRequest) { newValue in
            if let newValue {
                activeRequest = newValue
                incomingRequest = nil
            }
        }
        .onChange(of: incomingHome) { goHome in
            if goHome {
                activeRequest = nil
                incomingHome = false
            }
        }
        .onAppear {
            if incomingHome {
                activeRequest = nil
                incomingHome = false
            } else if let incomingRequest {
                activeRequest = incomingRequest
                self.incomingRequest = nil
            }
        }
    }
}
