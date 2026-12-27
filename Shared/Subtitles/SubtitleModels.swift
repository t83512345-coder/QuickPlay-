import Foundation

enum SubtitleEngineKind: String, CaseIterable, Identifiable {
    case bundledWhisper
    case appleOnDevice
    case cloudAPI
    case gemini

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bundledWhisper: return "內建 Whisper（離線免下載）"
        case .appleOnDevice: return "iOS 內建免費"
        case .cloudAPI: return "API 高精度"
        case .gemini: return "Gemini API"
        }
    }

    var subtitle: String {
        switch self {
        case .bundledWhisper:
            return "使用 App 內建的多國 Whisper 模型，不必等待系統下載語音包。Action Extension 記憶體有限時會自動改用 iOS 語音辨識。"
        case .appleOnDevice:
            return "使用 Apple 語音辨識與翻譯，不必填 API Key。"
        case .cloudAPI:
            return "使用 Groq、OpenAI 或自訂 OpenAI 相容 API，準確度較高。"
        case .gemini:
            return "使用 Google Gemini 直接聽音訊並翻成繁體中文，需填入 Gemini API Key。"
        }
    }

    var usesRemoteAudioAPI: Bool {
        self == .cloudAPI || self == .gemini
    }
}

enum SubtitleSourceLanguage: String, CaseIterable, Identifiable {
    case english
    case japanese
    case korean
    case chineseTW
    case chineseCN
    case auto

    var id: String { rawValue }

    var title: String {
        switch self {
        case .english: return "英文 (EN)"
        case .japanese: return "日文 (JA)"
        case .korean: return "韓文 (KO)"
        case .chineseTW: return "中文（繁體）"
        case .chineseCN: return "中文（簡體）"
        case .auto: return "自動 (API)"
        }
    }

    var shortTitle: String {
        switch self {
        case .english: return "EN"
        case .japanese: return "JA"
        case .korean: return "KO"
        case .chineseTW: return "繁中"
        case .chineseCN: return "簡中"
        case .auto: return "自動"
        }
    }

    /// Locale used by Apple's Speech framework.
    var speechLocaleIdentifier: String {
        switch self {
        case .english: return "en-US"
        case .japanese: return "ja-JP"
        case .korean: return "ko-KR"
        case .chineseTW: return "zh-TW"
        case .chineseCN: return "zh-CN"
        case .auto: return "en-US"
        }
    }

    /// Whisper language code. `nil` lets the API detect automatically.
    var whisperLanguageCode: String? {
        switch self {
        case .english: return "en"
        case .japanese: return "ja"
        case .korean: return "ko"
        case .chineseTW, .chineseCN: return "zh"
        case .auto: return nil
        }
    }

    var translationSourceIdentifier: String? {
        switch self {
        case .english: return "en"
        case .japanese: return "ja"
        case .korean: return "ko"
        case .chineseTW: return "zh-Hant"
        case .chineseCN: return "zh-Hans"
        case .auto: return nil
        }
    }

    var isAlreadyTraditionalChinese: Bool {
        self == .chineseTW
    }

    static var playerQuickChoices: [SubtitleSourceLanguage] {
        [.english, .japanese, .korean, .auto]
    }

    static var settingsChoices: [SubtitleSourceLanguage] {
        [.english, .japanese, .korean, .chineseTW, .chineseCN, .auto]
    }
}

enum SubtitleDisplayMode: String, CaseIterable, Identifiable {
    case bilingual
    case chineseOnly
    case originalOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bilingual: return "雙語（繁中＋原文）"
        case .chineseOnly: return "僅繁中"
        case .originalOnly: return "僅原文"
        }
    }
}

enum SubtitleFontSize: String, CaseIterable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        }
    }

    var primaryPointSize: CGFloat {
        switch self {
        case .small: return 15
        case .medium: return 18
        case .large: return 22
        }
    }

    var secondaryPointSize: CGFloat {
        switch self {
        case .small: return 12
        case .medium: return 14
        case .large: return 16
        }
    }
}

enum GeminiModelOption: String, CaseIterable, Identifiable {
    case helium = "gemini-helium"
    case hydrogen = "gemini-4-hydrogen"
    case flash38 = "gemini-3.8-flash"
    case flash36 = "gemini-3.6-flash"

    var id: String { rawValue }

    var title: String { rawValue }

    static let defaultModel = GeminiModelOption.helium.rawValue
    static let fallbackChain = [
        GeminiModelOption.helium.rawValue,
        GeminiModelOption.hydrogen.rawValue,
        GeminiModelOption.flash38.rawValue,
        GeminiModelOption.flash36.rawValue
    ]
    static let retiredModels: Set<String> = [
        "gemini-2.5-flash",
        "gemini-2.0-flash"
    ]

    static func resolved(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || retiredModels.contains(trimmed) {
            return defaultModel
        }
        return trimmed
    }
}

enum CloudAPIProvider: String, CaseIterable, Identifiable {
    case groq
    case openai
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .groq: return "Groq"
        case .openai: return "OpenAI"
        case .custom: return "自訂 OpenAI 相容"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .groq: return "https://api.groq.com/openai/v1"
        case .openai: return "https://api.openai.com/v1"
        case .custom: return ""
        }
    }

    var defaultWhisperModel: String {
        switch self {
        case .groq: return "whisper-large-v3-turbo"
        case .openai: return "whisper-1"
        case .custom: return "whisper-1"
        }
    }

    var defaultTranslationModel: String {
        switch self {
        case .groq: return "llama-3.3-70b-versatile"
        case .openai: return "gpt-4o-mini"
        case .custom: return "gpt-4o-mini"
        }
    }
}

struct SubtitleCue: Equatable {
    var original: String
    var translated: String?
    var start: Double
    var end: Double
}

enum SubtitleCaptureMode: String {
    case idle
    case liveTap
    case hlsFallback
    case assetFallback
}

enum SubtitleRuntimeError: LocalizedError {
    case extensionUnsupported
    case speechDenied
    case speechUnavailable
    case missingAPIKey
    case missingBaseURL
    case drmProtected
    case audioUnavailable(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .extensionUnsupported:
            return "Action Extension 記憶體有限，請改用完整模式開啟 AI 字幕。"
        case .speechDenied:
            return "尚未允許語音辨識。請到系統設定開啟 QuickPlay 的語音辨識權限。"
        case .speechUnavailable:
            return "目前無法使用語音辨識，請稍後再試或改用 API 高精度模式。"
        case .missingAPIKey:
            return "請先在設定填入 API Key，才能使用高精度字幕或 Gemini。"
        case .missingBaseURL:
            return "請先在設定填入自訂 API 的 Base URL。"
        case .drmProtected:
            return "加密串流（DRM/FairPlay），無法擷取音訊。"
        case .audioUnavailable(let message):
            return message
        case .network(let message):
            return message
        }
    }
}
