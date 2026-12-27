import SwiftUI

struct SubtitleOverlayView: View {
    @ObservedObject var session: SubtitleSession
    @ObservedObject private var settings = AppSettings.shared
    var controlsVisible: Bool

    var body: some View {
        VStack(spacing: 8) {
            Spacer()
            if let prompt = session.promptText, session.isEnabled {
                promptPill(prompt)
            }
            if let status = session.statusText, session.isEnabled || !status.isEmpty {
                statusPill(status)
            }
            if session.isEnabled, !session.visiblePrimaryText.isEmpty {
                subtitlePill
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, controlsVisible ? 78 : 22)
        .animation(.easeInOut(duration: 0.18), value: controlsVisible)
        .animation(.easeInOut(duration: 0.16), value: session.visiblePrimaryText)
        .allowsHitTesting(false)
    }

    private var subtitlePill: some View {
        VStack(spacing: 3) {
            Text(session.visiblePrimaryText)
                .font(.system(size: settings.subtitleFontSize.primaryPointSize, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .shadow(color: .black.opacity(0.55), radius: 1, y: 1)
            if let secondary = session.visibleSecondaryText {
                Text(secondary)
                    .font(.system(size: settings.subtitleFontSize.secondaryPointSize, weight: .medium))
                    .foregroundColor(.white.opacity(0.86))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .frame(maxWidth: 640)
    }

    private func statusPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.black.opacity(0.55), in: Capsule())
    }

    private func promptPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.white.opacity(0.95))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.orange.opacity(0.78), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct SubtitleControlSheet: View {
    @ObservedObject private var settings = AppSettings.shared
    var onClose: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("來源語言") {
                    Picker("來源語言", selection: $settings.subtitleSourceLanguage) {
                        ForEach(SubtitleSourceLanguage.playerQuickChoices) { language in
                            Text(language.title).tag(language)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section("引擎") {
                    Picker("引擎", selection: $settings.subtitleEngine) {
                        ForEach(SubtitleEngineKind.allCases) { engine in
                            Text(engine.title).tag(engine)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    Text(settings.subtitleEngine.subtitle)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                if settings.subtitleEngine == .gemini {
                    Section("Gemini API Key") {
                        GeminiAPIKeyFields()
                    }
                }

                Section("顯示方式") {
                    Picker("顯示方式", selection: $settings.subtitleDisplayMode) {
                        ForEach(SubtitleDisplayMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            .navigationTitle("AI 字幕")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: onClose)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct SubtitleHandoffSheet: View {
    var onHandoff: () -> Void
    var onCancel: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Action Extension 記憶體有限，AI 字幕請改用完整模式。")
                    .font(.body)
                Text("點一下會打開 QuickPlay 主 App，並自動開啟 AI 字幕。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Button(action: onHandoff) {
                    Text("完整模式並開啟 AI 字幕")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                Button("取消", action: onCancel)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
            .padding(20)
            .navigationTitle("AI 字幕")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}
