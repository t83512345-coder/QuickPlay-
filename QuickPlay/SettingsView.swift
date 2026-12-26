import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("預設開啟模式", selection: $settings.launchMode) {
                        ForEach(LaunchMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Text(settings.launchMode.subtitle)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } header: {
                    Text("開啟方式")
                }

                Section("播放手勢") {
                    Picker("雙擊快轉秒數", selection: $settings.seekStep) {
                        ForEach(SeekStep.allCases) { step in
                            Text(step.title).tag(step)
                        }
                    }
                    Picker("長按加速倍率", selection: $settings.longPressSpeed) {
                        ForEach(LongPressSpeed.allCases) { speed in
                            Text(speed.title).tag(speed)
                        }
                    }
                    Picker("水平滑動靈敏度", selection: $settings.scrubSensitivity) {
                        ForEach(ScrubSensitivity.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                }

                Section {
                    Toggle("顯示返回 Chrome 按鈕", isOn: $settings.showChromeReturnButton)
                } footer: {
                    Text("主 App 播放時，左上角與底部會顯示「← Chrome」，點一下立刻回到 Chrome。")
                }

                Section("儲存狀態") {
                    LabeledContent("共用設定") {
                        Text(SharedStore.isUsingAppGroup ? "App Group" : "本機備援")
                            .foregroundColor(.secondary)
                    }
                    Text(SharedStore.isUsingAppGroup
                         ? "主 App 與 Action Extension 會共用設定與播放紀錄。"
                         : "目前無法使用 App Group（免費帳號側載時常見）。設定仍可在各自程序內保存，但兩邊可能不同步。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section("加入 Chrome 分享選單") {
                    ShareGuideView()
                }

                Section("使用提示") {
                    Text("QuickPlay 可播放一般 MP4 與未加密的 HLS（m3u8）。若網站使用 FairPlay 等 DRM，會顯示無法播放，請回到 Chrome 觀看。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Text("部分需要登入的網站，因為無法讀取 Chrome 的 Cookie，可能找不到影片。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("設定")
        }
    }
}
