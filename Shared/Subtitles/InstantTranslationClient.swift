import Foundation

enum InstantTranslationClient {
    static func translateToTraditionalChinese(_ text: String, sourceLanguage: String?) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: sourceLanguage?.isEmpty == false ? sourceLanguage! : "auto"),
            URLQueryItem(name: "tl", value: "zh-TW"),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: trimmed)
        ]
        guard let url = components?.url else {
            throw SubtitleRuntimeError.network("無法建立即時翻譯網址。")
        }

        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(AppIdentity.safariUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw SubtitleRuntimeError.network("即時翻譯失敗（HTTP \(http.statusCode)）。")
        }
        guard let parsed = parseTranslateResponse(data), !parsed.isEmpty else {
            throw SubtitleRuntimeError.network("即時翻譯回傳格式無法解析。")
        }
        return parsed
    }

    static func parseTranslateResponse(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let sentences = json.first as? [Any] else {
            return nil
        }
        let joined = sentences.compactMap { part -> String? in
            if let translated = part as? String, !translated.isEmpty {
                return translated
            }
            guard let pair = part as? [Any] else { return nil }
            if let translated = pair.first as? String, !translated.isEmpty {
                return translated
            }
            return nil
        }.joined()
        let cleaned = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}
