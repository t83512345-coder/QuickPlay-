import SwiftUI

struct MainTabView: View {
    var onPlay: (PlaybackRequest) -> Void

    var body: some View {
        TabView {
            HomeView(onPlay: onPlay)
                .tabItem {
                    Label("首頁", systemImage: "play.rectangle.fill")
                }
            SettingsView()
                .tabItem {
                    Label("設定", systemImage: "gearshape.fill")
                }
        }
        .tint(.accentColor)
    }
}
