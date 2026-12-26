import SwiftUI

@main
struct QuickPlayApp: App {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var history = PlaybackHistory.shared
    @State private var incomingRequest: PlaybackRequest?

    var body: some Scene {
        WindowGroup {
            RootView(incomingRequest: $incomingRequest)
                .environmentObject(settings)
                .environmentObject(history)
                .onOpenURL { url in
                    if let parsed = DeepLink.parse(url) {
                        incomingRequest = PlaybackRequest(
                            pageURL: parsed.pageURL,
                            startAt: parsed.timestamp,
                            source: parsed.source ?? "chrome",
                            enableAISubtitles: parsed.enableAISubtitles
                        )
                    }
                }
        }
    }
}

struct RootView: View {
    @Binding var incomingRequest: PlaybackRequest?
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
        .onAppear {
            if let incomingRequest {
                activeRequest = incomingRequest
                self.incomingRequest = nil
            }
        }
    }
}
