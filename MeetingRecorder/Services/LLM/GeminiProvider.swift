import Foundation
import os.log

private let llmLogger = Logger(subsystem: "com.meetingrecorder", category: "LLM")

/// LLM provider that talks to Google's **native** Gemini API at
/// `https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent`.
///
/// Why native (not OpenAI-compat):
/// - The OpenAI-compat endpoint only accepts `wav` and `mp3` for audio input.
///   Our recording pipeline produces `m4a` (AAC), which it rejects with HTTP 400.
/// - Native API accepts `audio/mp4`, `audio/mpeg`, `audio/wav`, `audio/flac`,
///   `audio/ogg`, `audio/aac`, `audio/webm`, etc. via `inline_data` parts.
/// - Slightly different request shape but cleaner — no need to fake an OpenAI-style
///   `messages` array around something that's actually multimodal Gemini content.
struct GeminiProvider: LLMProvider {
    let name = "Gemini"
    let apiKey: String
    let model: String

    // MARK: - Text-based summarization

    func generateSummary(transcript: String) async throws -> MeetingSummary {
        let body: [String: Any] = [
            "system_instruction": ["parts": [["text": LLMPrompt.system]]],
            "contents": [[
                "role": "user",
                "parts": [["text": LLMPrompt.userPrompt(transcript: transcript)]]
            ]],
            "generationConfig": ["temperature": 0.3]
        ]
        let text = try await callAPI(body: body)
        return try parseSummaryJSON(text)
    }

    // MARK: - Audio → summary (short audio, one step)

    func generateSummaryFromAudio(audioURL: URL) async throws -> MeetingSummary {
        let text = try await sendAudio(audioURL: audioURL, prompt: LLMPrompt.audioPrompt, temperature: 0.1)
        return try parseSummaryJSON(text)
    }

    // MARK: - Audio → transcript text (for chunked processing)

    func transcribeAudio(audioURL: URL) async throws -> String {
        try await sendAudio(audioURL: audioURL, prompt: LLMPrompt.transcribeOnlyPrompt, temperature: 0.1)
    }

    // MARK: - Private

    private func sendAudio(audioURL: URL, prompt: String, temperature: Double) async throws -> String {
        let audioData = try Data(contentsOf: audioURL)
        let base64Audio = audioData.base64EncodedString()
        let mimeType = mimeType(for: audioURL.pathExtension.lowercased())

        llmLogger.info("Sending audio: \(audioData.count / 1024)KB, mime=\(mimeType)")

        let body: [String: Any] = [
            "contents": [[
                "role": "user",
                "parts": [
                    ["inline_data": ["mime_type": mimeType, "data": base64Audio]],
                    ["text": prompt]
                ]
            ]],
            "generationConfig": ["temperature": temperature]
        ]

        return try await callAPI(body: body)
    }

    /// Map our recording file extensions to Gemini-recognized MIME types.
    private func mimeType(for ext: String) -> String {
        switch ext {
        case "m4a", "mp4": return "audio/mp4"   // AAC in MP4 container — what we record
        case "mp3":        return "audio/mpeg"
        case "wav":        return "audio/wav"
        case "flac":       return "audio/flac"
        case "ogg":        return "audio/ogg"
        case "aac":        return "audio/aac"
        case "webm":       return "audio/webm"
        default:           return "audio/mp4"   // safest default for our pipeline
        }
    }

    /// Call Gemini native generateContent endpoint, return the model's text response.
    private func callAPI(body: [String: Any]) async throws -> String {
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent"
        guard let url = URL(string: urlString) else {
            throw LLMError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 300

        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw LLMError.invalidResponse
        }

        switch httpResponse.statusCode {
        case 200:
            return try parseTextResponse(data)
        case 401, 403:
            throw LLMError.invalidAPIKey
        case 429:
            throw LLMError.rateLimited
        default:
            let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
            llmLogger.error("Gemini API error \(httpResponse.statusCode): \(errorBody.prefix(500))")
            throw LLMError.networkError(NSError(domain: "Gemini", code: httpResponse.statusCode,
                                                 userInfo: [NSLocalizedDescriptionKey: errorBody]))
        }
    }

    /// Parse Gemini's native response shape: candidates[0].content.parts[0].text
    private func parseTextResponse(_ data: Data) throws -> String {
        struct GeminiResponse: Decodable {
            struct Candidate: Decodable {
                struct Content: Decodable {
                    struct Part: Decodable {
                        let text: String?
                    }
                    let parts: [Part]?
                }
                let content: Content?
            }
            let candidates: [Candidate]?
        }

        let response = try JSONDecoder().decode(GeminiResponse.self, from: data)
        // Concatenate all text parts of the first candidate (model can split into multiple)
        let text = response.candidates?.first?.content?.parts?
            .compactMap { $0.text }
            .joined() ?? ""

        guard !text.isEmpty else {
            llmLogger.error("Gemini returned no text in response")
            throw LLMError.invalidResponse
        }

        llmLogger.info("LLM response: \(text.count) chars")
        return text
    }

    private func parseSummaryJSON(_ text: String) throws -> MeetingSummary {
        var jsonText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if jsonText.hasPrefix("```json") {
            jsonText = String(jsonText.dropFirst(7))
        } else if jsonText.hasPrefix("```") {
            jsonText = String(jsonText.dropFirst(3))
        }
        if jsonText.hasSuffix("```") {
            jsonText = String(jsonText.dropLast(3))
        }
        jsonText = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let jsonData = jsonText.data(using: .utf8) else {
            throw LLMError.invalidResponse
        }

        var summary = try JSONDecoder().decode(MeetingSummary.self, from: jsonData)
        summary.generatedAt = Date()
        return summary
    }
}
