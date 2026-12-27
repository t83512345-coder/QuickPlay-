import SwiftUI
import UIKit

struct GeminiAPIKeyFields: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var customSelected = false

    private let listedPresets: Set<String> = [
        GeminiModelOption.helium.rawValue,
        GeminiModelOption.hydrogen.rawValue,
        GeminiModelOption.flash38.rawValue
    ]

    private var presetSelection: Binding<String> {
        Binding(
            get: {
                if customSelected || !listedPresets.contains(settings.geminiModel) {
                    return "custom"
                }
                return settings.geminiModel
            },
            set: { newValue in
                if newValue == "custom" {
                    customSelected = true
                } else {
                    customSelected = false
                    settings.geminiModel = newValue
                }
            }
        )
    }

    var body: some View {
        SecureField("AIza...", text: $settings.geminiAPIKey)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .textContentType(.password)

        HStack {
            Button("貼上") {
                if let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !pasted.isEmpty {
                    settings.geminiAPIKey = pasted
                }
            }
            Spacer()
            Button("清除", role: .destructive) {
                settings.geminiAPIKey = ""
            }
            .disabled(settings.geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        Picker("Gemini 模型", selection: presetSelection) {
            Text("gemini-helium").tag(GeminiModelOption.helium.rawValue)
            Text("gemini-4-hydrogen").tag(GeminiModelOption.hydrogen.rawValue)
            Text("gemini-3.8-flash").tag(GeminiModelOption.flash38.rawValue)
            Text("自訂").tag("custom")
        }

        TextField("gemini-helium", text: $settings.geminiModel)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.asciiCapable)

        Text("預設使用 gemini-helium。若模型名稱更新，可在這裡改成新的 ID；找不到時會自動改試其他可用模型。")
            .font(.footnote)
            .foregroundColor(.secondary)
    }
}
