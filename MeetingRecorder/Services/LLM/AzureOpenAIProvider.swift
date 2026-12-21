import Foundation
import os.log

private let azureLogger = Logger(subsystem: "com.meetingrecorder", category: "AzureOpenAI")

/// Azure OpenAI provider using Azure's OpenAI-compatible REST surface:
/// - Chat summaries: /openai/deployments/{deployment}/chat/completions
/// - Audio transcription: /openai/deployments/{deployment}/audio/transcriptions
struct AzureOpenAIProvider: LLMProvider {
    var name: String { compatible ? "OpenAI Compatible" : "Azure OpenAI" }

    func request(path: String, deployment: String) throws -> URLRequest {
        let url: URL
        if compatible {
            guard let base = OpenAIKey.base(endpoint) else { throw LLMError.invalidResponse }
            url = base.appendingPathComponent(path)
        } else {
            guard let azure = URL(string: "\(normalizedEndpoint)/openai/deployments/\(deployment)/\(path)?api-version=\(effectiveAPIVersion)") else {
                throw LLMError.invalidResponse
            }
            url = azure
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(compatible ? "Bearer \(apiKey)" : apiKey,
                         forHTTPHeaderField: compatible ? "Authorization" : "api-key")
        return request
    }
    let apiKey: String
    let endpoint: String
    let chatDeployment: String
    let transcriptionDeployment: String
    let apiVersion: String
    var compatible = false

    func generateSummary(transcript: String) async throws -> MeetingSummary {
        let text = try await callChatCompletions(body: chatRequestBody(transcript: transcript))
        return try parseSummaryJSON(text)
    }

    func chatRequestBody(transcript: String) -> [String: Any] {
        // Newer Azure GPT deployments reject custom temperature values; omission is compatible across models.
        var body: [String: Any] = [
            "messages": [
                ["role": "system", "content": LLMPrompt.system],
                ["role": "user", "content": LLMPrompt.userPrompt(transcript: transcript)]
            ]
        ]
        if compatible { body["model"] = chatDeployment }
        return body
    }

    func generateSummaryFromAudio(audioURL: URL) async throws -> MeetingSummary {
        let transcript = try await transcribeAudio(audioURL: audioURL)
        return try await generateSummary(transcript: transcript)
    }

    func transcribeAudio(audioURL: URL) async throws -> String {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !normalizedEndpoint.isEmpty,
              !transcriptionDeployment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LLMError.invalidAPIKey
        }

        let boundary = "Boundary-\(UUID().uuidString)"
        var request = try request(path: "audio/transcriptions", deployment: transcriptionDeployment)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 300

        let audioData = try Data(contentsOf: audioURL)
        request.httpBody = multipartBody(
            boundary: boundary,
            fields: compatible ? ["model": transcriptionDeployment, "response_format": "json"] : ["response_format": "text"],
            fileField: "file",
            fileName: audioURL.lastPathComponent,
            mimeType: mimeType(for: audioURL.pathExtension.lowercased()),
            fileData: audioData
        )

        azureLogger.info("Sending Azure transcription audio: \(audioData.count / 1024)KB")
        let (data, response) = try await URLSession.shared.data(for: request)
        return try parsePlainTextResponse(data: data, response: response, domain: "AzureTranscription")
    }

    private func callChatCompletions(body: [String: Any]) async throws -> String {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !normalizedEndpoint.isEmpty,
              !chatDeployment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LLMError.invalidAPIKey
        }

        var request = try request(path: "chat/completions", deployment: chatDeployment)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 300
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let text = try parseChatTextResponse(data: data, response: response)
        azureLogger.info("Azure OpenAI response: \(text.count) chars")
        return text
    }

    private var normalizedEndpoint: String {
        endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private var effectiveAPIVersion: String {
        let trimmed = apiVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? AppSettings.defaultAzureOpenAIAPIVersion : trimmed
    }

    private func parseChatTextResponse(data: Data, response: URLResponse) throws -> String {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw LLMError.invalidResponse
        }
        switch httpResponse.statusCode {
        case 200:
            struct ChatResponse: Decodable {
                struct Choice: Decodable {
                    struct Message: Decodable {
                        let content: String?
                    }
                    let message: Message?
                }
                let choices: [Choice]?
            }
            let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
            let text = decoded.choices?.first?.message?.content ?? ""
            guard !text.isEmpty else { throw LLMError.invalidResponse }
            return text
        case 401, 403:
            throw LLMError.invalidAPIKey
        case 429:
            throw LLMError.rateLimited
        default:
            let body = String(data: data, encoding: .utf8) ?? "Unknown error"
            azureLogger.error("Azure chat error \(httpResponse.statusCode): \(body.prefix(500))")
            throw LLMError.networkError(NSError(domain: "AzureOpenAI", code: httpResponse.statusCode,
                                                userInfo: [NSLocalizedDescriptionKey: body]))
        }
    }

    private func parsePlainTextResponse(data: Data, response: URLResponse, domain: String) throws -> String {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw LLMError.invalidResponse
        }
        switch httpResponse.statusCode {
        case 200:
            if compatible {
                struct Transcript: Decodable { let text: String }
                return try JSONDecoder().decode(Transcript.self, from: data).text
            }
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { throw LLMError.invalidResponse }
            return text
        case 401, 403:
            throw LLMError.invalidAPIKey
        case 429:
            throw LLMError.rateLimited
        default:
            let body = String(data: data, encoding: .utf8) ?? "Unknown error"
            azureLogger.error("Azure transcription error \(httpResponse.statusCode): \(body.prefix(500))")
            throw LLMError.networkError(NSError(domain: domain, code: httpResponse.statusCode,
                                                userInfo: [NSLocalizedDescriptionKey: body]))
        }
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

    private func mimeType(for ext: String) -> String {
        switch ext {
        case "m4a", "mp4": return "audio/mp4"
        case "mp3":        return "audio/mpeg"
        case "wav":        return "audio/wav"
        case "flac":       return "audio/flac"
        case "ogg":        return "audio/ogg"
        case "aac":        return "audio/aac"
        case "webm":       return "audio/webm"
        default:           return "audio/mp4"
        }
    }

    private func multipartBody(
        boundary: String,
        fields: [String: String],
        fileField: String,
        fileName: String,
        mimeType: String,
        fileData: Data
    ) -> Data {
        var body = Data()
        let lineBreak = "\r\n"

        for (name, value) in fields {
            body.appendString("--\(boundary)\(lineBreak)")
            body.appendString("Content-Disposition: form-data; name=\"\(name)\"\(lineBreak)\(lineBreak)")
            body.appendString("\(value)\(lineBreak)")
        }

        body.appendString("--\(boundary)\(lineBreak)")
        body.appendString("Content-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(fileName)\"\(lineBreak)")
        body.appendString("Content-Type: \(mimeType)\(lineBreak)\(lineBreak)")
        body.append(fileData)
        body.appendString(lineBreak)
        body.appendString("--\(boundary)--\(lineBreak)")
        return body
    }
}

private extension Data {
    mutating func appendString(_ string: String) {
        append(Data(string.utf8))
    }
}
