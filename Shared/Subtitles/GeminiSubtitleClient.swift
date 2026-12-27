import Foundation

enum GeminiSubtitleClient {
    private static let cacheLock = NSLock()
    private static var cachedWorkingModel: String?

    static func transcribeAndTranslate(
        fileData: Data,
        mimeType: String,
        language: SubtitleSourceLanguage,
        settings: AppSettings
    ) async throws -> WhisperTranscript {
        let apiKey = settings.geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw SubtitleRuntimeError.missingAPIKey
        }
        guard !fileData.isEmpty else {
            throw SubtitleRuntimeError.audioUnavailable("沒有可送給 Gemini 的音訊片段。")
        }

        let preferred = GeminiModelOption.resolved(settings.geminiModel)
        var candidates = modelCandidates(preferred: preferred)
        var lastError: Error?

        for model in candidates {
            do {
                let transcript = try await requestWithThinkingFallback(
                    model: model,
                    apiKey: apiKey,
                    fileData: fileData,
                    mimeType: mimeType,
                    language: language
                )
                rememberWorkingModel(model)
                return transcript
            } catch let error as GeminiHTTPError where error.statusCode == 404 {
                lastError = error
                continue
            }
        }

        if let discovered = try await discoverWorkingModel(apiKey: apiKey, excluding: Set(candidates)) {
            let transcript = try await requestWithThinkingFallback(
                model: discovered,
                apiKey: apiKey,
                fileData: fileData,
                mimeType: mimeType,
                language: language
            )
            rememberWorkingModel(discovered)
            return transcript
        }

        throw lastError ?? SubtitleRuntimeError.network("找不到指定的 Gemini 模型。")
    }

    private static func modelCandidates(preferred: String) -> [String] {
        var ordered: [String] = []
        if let cached = cachedModel(), !cached.isEmpty {
            ordered.append(cached)
        }
        ordered.append(preferred)
        ordered.append(contentsOf: GeminiModelOption.fallbackChain)
        var seen = Set<String>()
        return ordered.filter { seen.insert($0).inserted }
    }

    private static func requestWithThinkingFallback(
        model: String,
        apiKey: String,
        fileData: Data,
        mimeType: String,
        language: SubtitleSourceLanguage
    ) async throws -> WhisperTranscript {
        do {
            return try await request(
                model: model,
                apiKey: apiKey,
                fileData: fileData,
                mimeType: mimeType,
                language: language,
                includeThinkingConfig: true
            )
        } catch let error as GeminiHTTPError where error.statusCode == 400 {
            return try await request(
                model: model,
                apiKey: apiKey,
                fileData: fileData,
                mimeType: mimeType,
                language: language,
                includeThinkingConfig: false
            )
        }
    }

    private static func request(
        model: String,
        apiKey: String,
        fileData: Data,
        mimeType: String,
        language: SubtitleSourceLanguage,
        includeThinkingConfig: Bool
    ) async throws -> WhisperTranscript {
        let modelID = normalizedModelID(model)
        let encodedModel = modelID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? modelID
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
            throw SubtitleRuntimeError.network("無法建立 Gemini 請求網址。")
        }

        var generationConfig: [String: Any] = [
            "responseMimeType": "application/json",
            "temperature": 0.1
        ]
        if includeThinkingConfig {
            generationConfig["thinkingConfig"] = [
                "thinkingLevel": "minimal"
            ]
        }

        let payload: [String: Any] = [
            "contents": [
                [
                    "role": "user",
                    "parts": [
                        ["text": prompt(for: language)],
                        [
                            "inlineData": [
                                "mimeType": normalizedMIMEType(mimeType),
                                "data": fileData.base64EncodedString()
                            ]
                        ]
                    ]
                ]
            ],
            "generationConfig": generationConfig,
            "safetySettings": [
                ["category": "HARM_CATEGORY_HARASSMENT", "threshold": "BLOCK_NONE"],
                ["category": "HARM_CATEGORY_HATE_SPEECH", "threshold": "BLOCK_NONE"],
                ["category": "HARM_CATEGORY_SEXUALLY_EXPLICIT", "threshold": "BLOCK_NONE"],
                ["category": "HARM_CATEGORY_DANGEROUS_CONTENT", "threshold": "BLOCK_NONE"]
            ]
        ]

        var request = URLRequest(url: url, timeoutInterval: 45)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        try throwIfNeeded(response: response)
        return try parseTranscript(data)
    }

    private static func discoverWorkingModel(apiKey: String, excluding: Set<String>) async throws -> String? {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models") else {
            return nil
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        let (data, response) = try await URLSession.shared.data(for: request)
        try throwIfNeeded(response: response)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else {
            return nil
        }

        let usable = models.compactMap { item -> String? in
            let methods = item["supportedGenerationMethods"] as? [String] ?? []
            guard methods.contains("generateContent") else { return nil }
            let name = normalizedModelID(item["name"] as? String ?? "")
            guard !name.isEmpty, !excluding.contains(name) else { return nil }
            return name
        }

        let preferredTokens = ["helium", "hydrogen", "flash"]
        for token in preferredTokens {
            if let match = usable.first(where: { $0.lowercased().contains(token) }) {
                return match
            }
        }
        return usable.first
    }

    private static func prompt(for language: SubtitleSourceLanguage) -> String {
        let languageHint: String
        switch language {
        case .auto:
            languageHint = "自動偵測來源語言"
        default:
            languageHint = "來源語言是\(language.title)"
        }
        return """
        你是影片字幕助手。請聽這段音訊，\(languageHint)。
        只轉錄實際說出的對白，並把每一句自然語句翻成流暢的繁體中文（台灣用語）。
        若是靜音、沒有人聲、只有音樂或噪音，請回傳 {"segments":[]}，不要臆造內容。
        只輸出 JSON，格式必須是：
        {"segments":[{"start":0.0,"end":2.4,"original":"...","translation":"..."}]}
        start 與 end 是這段音訊內的秒數。
        """
    }

    private static func parseTranscript(_ data: Data) throws -> WhisperTranscript {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SubtitleRuntimeError.network("Gemini 回傳格式無法解析。")
        }

        if let feedback = json["promptFeedback"] as? [String: Any],
           let reason = feedback["blockReason"] as? String,
           !reason.isEmpty {
            throw SubtitleRuntimeError.network("Gemini 拒絕處理這段內容，請稍後再試或改用其他引擎。")
        }

        guard let candidates = json["candidates"] as? [[String: Any]],
              let first = candidates.first else {
            throw SubtitleRuntimeError.network("Gemini 沒有回傳字幕結果。")
        }

        if let finish = first["finishReason"] as? String,
           ["SAFETY", "BLOCKLIST", "PROHIBITED_CONTENT"].contains(finish) {
            throw SubtitleRuntimeError.network("Gemini 封鎖了這段字幕結果，請改用其他引擎。")
        }

        let content = first["content"] as? [String: Any]
        let parts = content?["parts"] as? [[String: Any]] ?? []
        let text = parts.compactMap { $0["text"] as? String }.joined()
        let cleaned = stripCodeFence(text)
        guard let payloadData = cleaned.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            throw SubtitleRuntimeError.network("Gemini 字幕 JSON 無法解析。")
        }

        let rawSegments = payload["segments"] as? [[String: Any]] ?? []
        let segments: [WhisperSegment] = rawSegments.compactMap { item in
            let original = (item["original"] as? String ?? item["text"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !original.isEmpty else { return nil }
            let translation = (item["translation"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return WhisperSegment(
                start: doubleValue(item["start"]) ?? 0,
                end: doubleValue(item["end"]) ?? 0,
                text: original,
                translation: (translation?.isEmpty == false) ? translation : nil
            )
        }
        let joined = segments.map(\.text).joined(separator: " ")
        return WhisperTranscript(text: joined, language: nil, segments: segments)
    }

    private static func throwIfNeeded(response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard !(200...299).contains(http.statusCode) else { return }

        let message: String
        switch http.statusCode {
        case 400:
            message = "Gemini API Key 無效或請求格式錯誤，請檢查設定。"
        case 401, 403:
            message = "Gemini API Key 無效或沒有權限，請到設定重新貼上。"
        case 404:
            message = "找不到指定的 Gemini 模型。"
        case 429:
            message = "Gemini 請求過於頻繁，請稍後再試。"
        default:
            message = "Gemini 暫時無法使用（HTTP \(http.statusCode)）。"
        }
        throw GeminiHTTPError(statusCode: http.statusCode, message: message)
    }

    private static func normalizedMIMEType(_ mimeType: String) -> String {
        let lowered = mimeType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lowered {
        case "audio/wav", "audio/x-wav", "audio/wave":
            return "audio/wav"
        case "audio/aac", "audio/aacp", "audio/x-aac":
            return "audio/aac"
        case "audio/mp4", "audio/m4a", "audio/x-m4a":
            return "audio/mp4"
        case "audio/mpeg", "audio/mp3":
            return "audio/mp3"
        default:
            return lowered.isEmpty ? "audio/wav" : lowered
        }
    }

    private static func normalizedModelID(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("models/") {
            value.removeFirst("models/".count)
        }
        return value
    }

    private static func stripCodeFence(_ text: String) -> String {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            cleaned = cleaned.replacingOccurrences(of: "```json", with: "")
            cleaned = cleaned.replacingOccurrences(of: "```", with: "")
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? Double { return number }
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }

    private static func cachedModel() -> String? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedWorkingModel
    }

    private static func rememberWorkingModel(_ model: String) {
        cacheLock.lock()
        cachedWorkingModel = normalizedModelID(model)
        cacheLock.unlock()
    }
}

private struct GeminiHTTPError: LocalizedError {
    let statusCode: Int
    let message: String
    var errorDescription: String? { message }
}
