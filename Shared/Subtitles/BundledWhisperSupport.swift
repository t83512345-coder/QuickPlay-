import Foundation

enum BundledWhisperSupport {
    static let modelFileName = "ggml-base-q5_1"
    static let modelExtension = "bin"

    static var isRunningInExtension: Bool {
        AppIdentity.isAppExtension
    }

    static var modelURL: URL? {
        Bundle.main.url(forResource: modelFileName, withExtension: modelExtension)
            ?? Bundle.main.url(forResource: modelFileName, withExtension: modelExtension, subdirectory: "Resources")
    }

    static var isModelBundled: Bool {
        guard let url = modelURL else { return false }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        return size > 1_000_000
    }

    static var canUseBundledWhisper: Bool {
        !isRunningInExtension && isModelBundled
    }

    static var modelStatusText: String {
        if isModelBundled {
            return "已內建"
        }
        return "未內建（將改用 iOS 語音辨識）"
    }
}
