import Foundation
import Combine

enum LaunchMode: String, CaseIterable, Identifiable {
    case actionExtension
    case mainApp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .actionExtension:
            return "Action Extension 直開"
        case .mainApp:
            return "跳轉主 App 完整模式"
        }
    }

    var subtitle: String {
        switch self {
        case .actionExtension:
            return "在 Chrome 分享選單直接覆蓋播放，關閉後立刻回到 Chrome。"
        case .mainApp:
            return "跳轉 QuickPlay 主 App，支援子母畫面與背景播放。"
        }
    }
}

enum SeekStep: Int, CaseIterable, Identifiable {
    case five = 5
    case ten = 10
    case fifteen = 15
    case thirty = 30

    var id: Int { rawValue }
    var title: String { "\(rawValue) 秒" }
}

enum LongPressSpeed: Double, CaseIterable, Identifiable {
    case oneFive = 1.5
    case two = 2.0
    case three = 3.0

    var id: Double { rawValue }
    var title: String { String(format: "%.1fx", rawValue) }
}

enum ScrubSensitivity: String, CaseIterable, Identifiable {
    case low
    case medium
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        }
    }

    /// Seconds of timeline movement when the finger travels the full screen width.
    var secondsPerFullWidth: Double {
        switch self {
        case .low: return 40
        case .medium: return 90
        case .high: return 180
        }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private enum Key {
        static let launchMode = "settings.launchMode"
        static let seekStep = "settings.seekStep"
        static let longPressSpeed = "settings.longPressSpeed"
        static let scrubSensitivity = "settings.scrubSensitivity"
        static let showChromeReturn = "settings.showChromeReturn"
        static let subtitleEngine = "settings.subtitleEngine"
        static let subtitleSourceLanguage = "settings.subtitleSourceLanguage"
        static let subtitleDisplayMode = "settings.subtitleDisplayMode"
        static let subtitleFontSize = "settings.subtitleFontSize"
        static let cloudAPIProvider = "settings.cloudAPIProvider"
        static let cloudAPIKey = "settings.cloudAPIKey"
        static let cloudAPIBaseURL = "settings.cloudAPIBaseURL"
        static let whisperModel = "settings.whisperModel"
        static let translationModel = "settings.translationModel"
        static let geminiAPIKey = "settings.geminiAPIKey"
        static let geminiModel = "settings.geminiModel"
        static let hlsAudioFallbackEnabled = "settings.hlsAudioFallbackEnabled"
        static let extensionLaunchMode = "settings.extensionLaunchMode"
        static let interactiveAutoTakeover = "settings.interactiveAutoTakeover"
    }

    @Published var launchMode: LaunchMode {
        didSet { SharedStore.set(launchMode.rawValue, forKey: Key.launchMode) }
    }

    /// Local Action Extension toggle. Always stored in standard defaults so it still works
    /// when free Apple ID sideloading strips the App Group.
    @Published var extensionLaunchMode: LaunchMode {
        didSet { UserDefaults.standard.set(extensionLaunchMode.rawValue, forKey: Key.extensionLaunchMode) }
    }

    var effectiveLaunchMode: LaunchMode {
        AppIdentity.isAppExtension ? extensionLaunchMode : launchMode
    }

    @Published var seekStep: SeekStep {
        didSet { SharedStore.set(seekStep.rawValue, forKey: Key.seekStep) }
    }

    @Published var longPressSpeed: LongPressSpeed {
        didSet { SharedStore.set(longPressSpeed.rawValue, forKey: Key.longPressSpeed) }
    }

    @Published var scrubSensitivity: ScrubSensitivity {
        didSet { SharedStore.set(scrubSensitivity.rawValue, forKey: Key.scrubSensitivity) }
    }

    @Published var showChromeReturnButton: Bool {
        didSet { SharedStore.set(showChromeReturnButton, forKey: Key.showChromeReturn) }
    }

    @Published var subtitleEngine: SubtitleEngineKind {
        didSet { SharedStore.set(subtitleEngine.rawValue, forKey: Key.subtitleEngine) }
    }

    @Published var subtitleSourceLanguage: SubtitleSourceLanguage {
        didSet { SharedStore.set(subtitleSourceLanguage.rawValue, forKey: Key.subtitleSourceLanguage) }
    }

    @Published var subtitleDisplayMode: SubtitleDisplayMode {
        didSet { SharedStore.set(subtitleDisplayMode.rawValue, forKey: Key.subtitleDisplayMode) }
    }

    @Published var subtitleFontSize: SubtitleFontSize {
        didSet { SharedStore.set(subtitleFontSize.rawValue, forKey: Key.subtitleFontSize) }
    }

    @Published var cloudAPIProvider: CloudAPIProvider {
        didSet {
            SharedStore.set(cloudAPIProvider.rawValue, forKey: Key.cloudAPIProvider)
            applyProviderDefaultsIfNeeded(previous: oldValue)
        }
    }

    @Published var cloudAPIKey: String {
        didSet { SharedStore.set(cloudAPIKey, forKey: Key.cloudAPIKey) }
    }

    @Published var cloudAPIBaseURL: String {
        didSet { SharedStore.set(cloudAPIBaseURL, forKey: Key.cloudAPIBaseURL) }
    }

    @Published var whisperModel: String {
        didSet { SharedStore.set(whisperModel, forKey: Key.whisperModel) }
    }

    @Published var translationModel: String {
        didSet { SharedStore.set(translationModel, forKey: Key.translationModel) }
    }

    @Published var geminiAPIKey: String {
        didSet { SharedStore.set(geminiAPIKey, forKey: Key.geminiAPIKey) }
    }

    @Published var geminiModel: String {
        didSet { SharedStore.set(geminiModel, forKey: Key.geminiModel) }
    }

    @Published var hlsAudioFallbackEnabled: Bool {
        didSet { SharedStore.set(hlsAudioFallbackEnabled, forKey: Key.hlsAudioFallbackEnabled) }
    }

    @Published var interactiveAutoTakeover: Bool {
        didSet { SharedStore.set(interactiveAutoTakeover, forKey: Key.interactiveAutoTakeover) }
    }

    var resolvedAPIBaseURL: String {
        let custom = cloudAPIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if cloudAPIProvider == .custom {
            return custom
        }
        return custom.isEmpty ? cloudAPIProvider.defaultBaseURL : custom
    }

    private init() {
        let modeRaw = SharedStore.string(forKey: Key.launchMode) ?? LaunchMode.actionExtension.rawValue
        launchMode = LaunchMode(rawValue: modeRaw) ?? .actionExtension
        let extensionModeRaw = UserDefaults.standard.string(forKey: Key.extensionLaunchMode) ?? modeRaw
        extensionLaunchMode = LaunchMode(rawValue: extensionModeRaw) ?? .actionExtension

        let seekRaw = SharedStore.integer(forKey: Key.seekStep, default: SeekStep.ten.rawValue)
        seekStep = SeekStep(rawValue: seekRaw) ?? .ten

        let speedRaw = SharedStore.double(forKey: Key.longPressSpeed, default: LongPressSpeed.two.rawValue)
        longPressSpeed = LongPressSpeed(rawValue: speedRaw) ?? .two

        let scrubRaw = SharedStore.string(forKey: Key.scrubSensitivity) ?? ScrubSensitivity.medium.rawValue
        scrubSensitivity = ScrubSensitivity(rawValue: scrubRaw) ?? .medium

        showChromeReturnButton = SharedStore.bool(forKey: Key.showChromeReturn, default: true)

        let defaultEngine = BundledWhisperSupport.canUseBundledWhisper ? SubtitleEngineKind.bundledWhisper : .appleOnDevice
        let engineRaw = SharedStore.string(forKey: Key.subtitleEngine) ?? defaultEngine.rawValue
        subtitleEngine = SubtitleEngineKind(rawValue: engineRaw) ?? defaultEngine

        let languageRaw = SharedStore.string(forKey: Key.subtitleSourceLanguage) ?? SubtitleSourceLanguage.english.rawValue
        subtitleSourceLanguage = SubtitleSourceLanguage(rawValue: languageRaw) ?? .english

        let displayRaw = SharedStore.string(forKey: Key.subtitleDisplayMode) ?? SubtitleDisplayMode.bilingual.rawValue
        subtitleDisplayMode = SubtitleDisplayMode(rawValue: displayRaw) ?? .bilingual

        let fontRaw = SharedStore.string(forKey: Key.subtitleFontSize) ?? SubtitleFontSize.medium.rawValue
        subtitleFontSize = SubtitleFontSize(rawValue: fontRaw) ?? .medium

        let providerRaw = SharedStore.string(forKey: Key.cloudAPIProvider) ?? CloudAPIProvider.groq.rawValue
        cloudAPIProvider = CloudAPIProvider(rawValue: providerRaw) ?? .groq

        cloudAPIKey = SharedStore.string(forKey: Key.cloudAPIKey) ?? ""
        cloudAPIBaseURL = SharedStore.string(forKey: Key.cloudAPIBaseURL) ?? CloudAPIProvider.groq.defaultBaseURL
        whisperModel = SharedStore.string(forKey: Key.whisperModel) ?? CloudAPIProvider.groq.defaultWhisperModel
        translationModel = SharedStore.string(forKey: Key.translationModel) ?? CloudAPIProvider.groq.defaultTranslationModel
        geminiAPIKey = SharedStore.string(forKey: Key.geminiAPIKey) ?? ""
        geminiModel = GeminiModelOption.resolved(SharedStore.string(forKey: Key.geminiModel))
        hlsAudioFallbackEnabled = SharedStore.bool(forKey: Key.hlsAudioFallbackEnabled, default: true)
        interactiveAutoTakeover = SharedStore.bool(forKey: Key.interactiveAutoTakeover, default: false)
        if SharedStore.string(forKey: Key.geminiModel) != geminiModel {
            SharedStore.set(geminiModel, forKey: Key.geminiModel)
        }
    }

    func applyProviderPreset(_ provider: CloudAPIProvider) {
        cloudAPIProvider = provider
        if provider != .custom {
            cloudAPIBaseURL = provider.defaultBaseURL
            whisperModel = provider.defaultWhisperModel
            translationModel = provider.defaultTranslationModel
        }
    }

    private func applyProviderDefaultsIfNeeded(previous: CloudAPIProvider) {
        guard cloudAPIProvider != previous, cloudAPIProvider != .custom else { return }
        cloudAPIBaseURL = cloudAPIProvider.defaultBaseURL
        whisperModel = cloudAPIProvider.defaultWhisperModel
        translationModel = cloudAPIProvider.defaultTranslationModel
    }

    func reloadFromStore() {
        let modeRaw = SharedStore.string(forKey: Key.launchMode) ?? LaunchMode.actionExtension.rawValue
        launchMode = LaunchMode(rawValue: modeRaw) ?? .actionExtension
        let extensionModeRaw = UserDefaults.standard.string(forKey: Key.extensionLaunchMode) ?? modeRaw
        extensionLaunchMode = LaunchMode(rawValue: extensionModeRaw) ?? .actionExtension
        let seekRaw = SharedStore.integer(forKey: Key.seekStep, default: SeekStep.ten.rawValue)
        seekStep = SeekStep(rawValue: seekRaw) ?? .ten
        let speedRaw = SharedStore.double(forKey: Key.longPressSpeed, default: LongPressSpeed.two.rawValue)
        longPressSpeed = LongPressSpeed(rawValue: speedRaw) ?? .two
        let scrubRaw = SharedStore.string(forKey: Key.scrubSensitivity) ?? ScrubSensitivity.medium.rawValue
        scrubSensitivity = ScrubSensitivity(rawValue: scrubRaw) ?? .medium
        showChromeReturnButton = SharedStore.bool(forKey: Key.showChromeReturn, default: true)

        let defaultEngine = BundledWhisperSupport.canUseBundledWhisper ? SubtitleEngineKind.bundledWhisper : .appleOnDevice
        let engineRaw = SharedStore.string(forKey: Key.subtitleEngine) ?? defaultEngine.rawValue
        subtitleEngine = SubtitleEngineKind(rawValue: engineRaw) ?? defaultEngine
        let languageRaw = SharedStore.string(forKey: Key.subtitleSourceLanguage) ?? SubtitleSourceLanguage.english.rawValue
        subtitleSourceLanguage = SubtitleSourceLanguage(rawValue: languageRaw) ?? .english
        let displayRaw = SharedStore.string(forKey: Key.subtitleDisplayMode) ?? SubtitleDisplayMode.bilingual.rawValue
        subtitleDisplayMode = SubtitleDisplayMode(rawValue: displayRaw) ?? .bilingual
        let fontRaw = SharedStore.string(forKey: Key.subtitleFontSize) ?? SubtitleFontSize.medium.rawValue
        subtitleFontSize = SubtitleFontSize(rawValue: fontRaw) ?? .medium
        let providerRaw = SharedStore.string(forKey: Key.cloudAPIProvider) ?? CloudAPIProvider.groq.rawValue
        cloudAPIProvider = CloudAPIProvider(rawValue: providerRaw) ?? .groq
        cloudAPIKey = SharedStore.string(forKey: Key.cloudAPIKey) ?? ""
        cloudAPIBaseURL = SharedStore.string(forKey: Key.cloudAPIBaseURL) ?? cloudAPIProvider.defaultBaseURL
        whisperModel = SharedStore.string(forKey: Key.whisperModel) ?? cloudAPIProvider.defaultWhisperModel
        translationModel = SharedStore.string(forKey: Key.translationModel) ?? cloudAPIProvider.defaultTranslationModel
        geminiAPIKey = SharedStore.string(forKey: Key.geminiAPIKey) ?? ""
        geminiModel = GeminiModelOption.resolved(SharedStore.string(forKey: Key.geminiModel))
        hlsAudioFallbackEnabled = SharedStore.bool(forKey: Key.hlsAudioFallbackEnabled, default: true)
        interactiveAutoTakeover = SharedStore.bool(forKey: Key.interactiveAutoTakeover, default: false)
    }
}
