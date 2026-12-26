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
    }

    @Published var launchMode: LaunchMode {
        didSet { SharedStore.set(launchMode.rawValue, forKey: Key.launchMode) }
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

    private init() {
        let modeRaw = SharedStore.string(forKey: Key.launchMode) ?? LaunchMode.actionExtension.rawValue
        launchMode = LaunchMode(rawValue: modeRaw) ?? .actionExtension

        let seekRaw = SharedStore.integer(forKey: Key.seekStep, default: SeekStep.ten.rawValue)
        seekStep = SeekStep(rawValue: seekRaw) ?? .ten

        let speedRaw = SharedStore.double(forKey: Key.longPressSpeed, default: LongPressSpeed.two.rawValue)
        longPressSpeed = LongPressSpeed(rawValue: speedRaw) ?? .two

        let scrubRaw = SharedStore.string(forKey: Key.scrubSensitivity) ?? ScrubSensitivity.medium.rawValue
        scrubSensitivity = ScrubSensitivity(rawValue: scrubRaw) ?? .medium

        showChromeReturnButton = SharedStore.bool(forKey: Key.showChromeReturn, default: true)
    }

    func reloadFromStore() {
        let modeRaw = SharedStore.string(forKey: Key.launchMode) ?? LaunchMode.actionExtension.rawValue
        launchMode = LaunchMode(rawValue: modeRaw) ?? .actionExtension
        let seekRaw = SharedStore.integer(forKey: Key.seekStep, default: SeekStep.ten.rawValue)
        seekStep = SeekStep(rawValue: seekRaw) ?? .ten
        let speedRaw = SharedStore.double(forKey: Key.longPressSpeed, default: LongPressSpeed.two.rawValue)
        longPressSpeed = LongPressSpeed(rawValue: speedRaw) ?? .two
        let scrubRaw = SharedStore.string(forKey: Key.scrubSensitivity) ?? ScrubSensitivity.medium.rawValue
        scrubSensitivity = ScrubSensitivity(rawValue: scrubRaw) ?? .medium
        showChromeReturnButton = SharedStore.bool(forKey: Key.showChromeReturn, default: true)
    }
}
