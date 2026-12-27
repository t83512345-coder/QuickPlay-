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
                    if !SharedStore.isUsingAppGroup {
                        Text("目前無法使用 App Group（免費 Apple ID 側載時常見）。Action Extension 播放器內也有「預設用主 App 開」開關，可在擴充功能裡直接切換。")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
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
                    Text("主 App 播放時，左上角會顯示「← Chrome」，點一下立刻回到 Chrome。")
                }

                Section {
                    Picker("預設引擎", selection: $settings.subtitleEngine) {
                        ForEach(SubtitleEngineKind.allCases) { engine in
                            Text(engine.title).tag(engine)
                        }
                    }
                    Text(settings.subtitleEngine.subtitle)
                        .font(.footnote)
                        .foregroundColor(.secondary)

                    Picker("預設來源語言", selection: $settings.subtitleSourceLanguage) {
                        ForEach(SubtitleSourceLanguage.settingsChoices) { language in
                            Text(language.title).tag(language)
                        }
                    }

                    Picker("顯示方式", selection: $settings.subtitleDisplayMode) {
                        ForEach(SubtitleDisplayMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }

                    Picker("字幕大小", selection: $settings.subtitleFontSize) {
                        ForEach(SubtitleFontSize.allCases) { size in
                            Text(size.title).tag(size)
                        }
                    }

                    Toggle("HLS 音訊擷取備援", isOn: $settings.hlsAudioFallbackEnabled)
                    LabeledContent("內建 Whisper 多國語音模型") {
                        Text(BundledWhisperSupport.modelStatusText)
                            .foregroundColor(.secondary)
                    }
                    LabeledContent("翻譯") {
                        Text("自動（本機離線＋免 Key 即時備援）")
                            .foregroundColor(.secondary)
                    }
                } header: {
                    Text("AI 字幕與翻譯")
                } footer: {
                    Text("主 App 預設使用內建 Whisper，不必等待系統下載語音包。翻譯會先用本機離線語言包，尚未下載時自動改用免 Key 即時備援，第一次啟動就能看到繁中字幕。播放器底部可點「AI字幕」開關。HLS 若無法即時擷取音訊，會自動改下載片段解碼。")
                }

                Section {
                    Toggle("互動抓片自動接管", isOn: $settings.interactiveAutoTakeover)
                } header: {
                    Text("萬用互動網頁抓片")
                } footer: {
                    Text("背景解析失敗時會自動改開互動網頁。你可在頁面裡登入、關閉彈窗或點擊播放，偵測到影片後點「接管播放」。")
                }

                Section {
                    GeminiAPIKeyFields()
                } header: {
                    Text("Gemini API")
                } footer: {
                    Text("把 Google AI Studio 的 Gemini API Key 貼在這裡。主 App 與 Action Extension 會共用這組 Key。選「Gemini API」引擎後，會直接聽音訊並產生繁中字幕。")
                }

                Section {
                    Picker("API 供應商", selection: $settings.cloudAPIProvider) {
                        ForEach(CloudAPIProvider.allCases) { provider in
                            Text(provider.title).tag(provider)
                        }
                    }
                    SecureField("API Key", text: $settings.cloudAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Base URL", text: $settings.cloudAPIBaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("Whisper 模型", text: $settings.whisperModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("翻譯模型", text: $settings.translationModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("套用 Groq 預設") {
                        settings.applyProviderPreset(.groq)
                    }
                    Button("套用 OpenAI 預設") {
                        settings.applyProviderPreset(.openai)
                    }
                } header: {
                    Text("高精度 API")
                } footer: {
                    Text("Groq 預設為 whisper-large-v3-turbo 與 llama-3.3-70b-versatile。OpenAI 預設為 whisper-1 與 gpt-4o-mini。自訂模式可填任何 OpenAI 相容 Base URL。")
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
