import SwiftUI

#if canImport(Translation)
import Translation
#endif

struct AppleTranslationHost: View {
    @ObservedObject var session: SubtitleSession
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Group {
            if #available(iOS 18.0, *) {
                translationBody
            } else {
                Color.clear
            }
        }
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @available(iOS 18.0, *)
    @ViewBuilder
    private var translationBody: some View {
        #if canImport(Translation)
        AppleTranslationHost18(session: session, settings: settings)
        #else
        Color.clear
            .onAppear {
                session.appleTranslationUnavailable("此編譯環境沒有 Translation 框架，先顯示原文。")
            }
        #endif
    }
}

#if canImport(Translation)
@available(iOS 18.0, *)
private struct AppleTranslationHost18: View {
    @ObservedObject var session: SubtitleSession
    @ObservedObject var settings: AppSettings
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        Color.clear
            .translationTask(configuration) { translationSession in
                let source = session.originalText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !source.isEmpty else { return }
                do {
                    let response = try await translationSession.translate(source)
                    await MainActor.run {
                        session.applyAppleTranslation(response.targetText, for: source)
                    }
                } catch {
                    await MainActor.run {
                        session.appleTranslationUnavailable("本機翻譯語言包尚未就緒，改用免 Key 即時翻譯。")
                    }
                }
            }
            .onAppear(perform: refreshConfiguration)
            .onChange(of: session.translationTick) { _ in
                refreshConfiguration()
                configuration?.invalidate()
            }
            .onChange(of: session.originalText) { _ in
                refreshConfiguration()
                configuration?.invalidate()
            }
            .onChange(of: settings.subtitleSourceLanguage) { _ in
                refreshConfiguration()
            }
            .onChange(of: settings.subtitleEngine) { _ in
                refreshConfiguration()
            }
            .onChange(of: session.isEnabled) { _ in
                refreshConfiguration()
            }
    }

    private func refreshConfiguration() {
        guard session.isEnabled,
              !settings.subtitleEngine.usesRemoteAudioAPI,
              settings.subtitleDisplayMode != .originalOnly,
              !settings.subtitleSourceLanguage.isAlreadyTraditionalChinese else {
            configuration = nil
            return
        }

        let target = Locale.Language(identifier: "zh-Hant")
        if let sourceID = settings.subtitleSourceLanguage.translationSourceIdentifier {
            configuration = TranslationSession.Configuration(
                source: Locale.Language(identifier: sourceID),
                target: target
            )
        } else {
            configuration = TranslationSession.Configuration(source: nil, target: target)
        }
    }
}
#endif
