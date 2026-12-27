import Foundation

struct WhisperSegment: Equatable {
    var start: Double
    var end: Double
    var text: String
    var translation: String? = nil
}

struct WhisperTranscript: Equatable {
    var text: String
    var language: String?
    var segments: [WhisperSegment]
}

enum CloudSubtitleClient {
    static func transcribe(
        wavData: Data,
        language: String?,
        settings: AppSettings
    ) async throws -> WhisperTranscript {
        try await transcribe(
            fileData: wavData,
            fileName: "chunk.wav",
            mimeType: "audio/wav",
            language: language,
            settings: settings
        )
    }

    static func transcribe(
        fileData: Data,
        fileName: String,
        mimeType: String,
        language: String?,
        settings: AppSettings
    ) async throws -> WhisperTranscript {
        let endpoint = try makeURL(base: settings.resolvedAPIBaseURL, path: "audio/transcriptions")
        let apiKey = settings.cloudAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { throw SubtitleRuntimeError.missingAPIKey }

        let boundary = "QuickPlayBoundary\(UUID().uuidString)"
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = multipartBody(
            boundary: boundary,
            fileData: fileData,
            fileName: fileName,
            mimeType: mimeType,
            model: settings.whisperModel,
            language: language
        )

        let (data, response) = try await URLSession.shared.data(for: request)
        try throwIfNeeded(data: data, response: response)

        if let decoded = try? JSONDecoder().decode(VerboseWhisperResponse.self, from: data) {
            let segments = (decoded.segments ?? []).map {
                WhisperSegment(start: $0.start ?? 0, end: $0.end ?? 0, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines))
            }.filter { !$0.text.isEmpty }
            let text = decoded.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return WhisperTranscript(text: text, language: decoded.language, segments: segments)
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = json["text"] as? String {
            return WhisperTranscript(text: text.trimmingCharacters(in: .whitespacesAndNewlines), language: json["language"] as? String, segments: [])
        }

        throw SubtitleRuntimeError.network("語音辨識 API 回傳格式無法解析。")
    }

    static func translateToTraditionalChinese(_ text: String, settings: AppSettings) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let endpoint = try makeURL(base: settings.resolvedAPIBaseURL, path: "chat/completions")
        let apiKey = settings.cloudAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { throw SubtitleRuntimeError.missingAPIKey }

        let payload: [String: Any] = [
            "model": settings.translationModel,
            "temperature": 0.2,
            "messages": [
                [
                    "role": "system",
                    "content": "你是字幕翻譯助手。請把使用者提供的字幕翻譯成自然、口語的繁體中文（台灣）。只輸出譯文，不要加引號、說明或原文。"
                ],
                [
                    "role": "user",
                    "content": trimmed
                ]
            ]
        ]

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        try throwIfNeeded(data: data, response: response)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw SubtitleRuntimeError.network("翻譯 API 回傳格式無法解析。")
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func makeURL(base: String, path: String) throws -> URL {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty, let url = URL(string: trimmed + "/" + path) else {
            throw SubtitleRuntimeError.missingBaseURL
        }
        return url
    }

    private static func throwIfNeeded(data: Data, response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard !(200...299).contains(http.statusCode) else { return }
        let body = String(data: data, encoding: .utf8) ?? ""
        let snippet = body.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: http.statusCode) : String(body.prefix(180))
        throw SubtitleRuntimeError.network("API 錯誤（\(http.statusCode)）：\(snippet)")
    }

    private static func multipartBody(
        boundary: String,
        fileData: Data,
        fileName: String,
        mimeType: String,
        model: String,
        language: String?
    ) -> Data {
        var body = Data()
        func append(_ string: String) {
            body.append(contentsOf: string.utf8)
        }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
        append("\(model)\r\n")

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"response_format\"\r\n\r\n")
        append("verbose_json\r\n")

        if let language, !language.isEmpty {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"language\"\r\n\r\n")
            append("\(language)\r\n")
        }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\n")
        append("Content-Type: \(mimeType)\r\n\r\n")
        body.append(fileData)
        append("\r\n--\(boundary)--\r\n")
        return body
    }
}

private struct VerboseWhisperResponse: Decodable {
    var text: String
    var language: String?
    var segments: [VerboseWhisperSegment]?
}

private struct VerboseWhisperSegment: Decodable {
    var start: Double?
    var end: Double?
    var text: String
}
