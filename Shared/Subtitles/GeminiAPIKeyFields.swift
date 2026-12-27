import SwiftUI
import UIKit

struct GeminiAPIKeyFields: View {
    @ObservedObject private var settings = AppSettings.shared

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

        Picker("Gemini 模型", selection: $settings.geminiModel) {
            ForEach(GeminiModelOption.allCases) { model in
                Text(model.title).tag(model.rawValue)
            }
        }
        Text("預設使用 gemini-2.5-flash；若模型不存在會自動改試 gemini-2.0-flash。")
            .font(.footnote)
            .foregroundColor(.secondary)
    }
}
