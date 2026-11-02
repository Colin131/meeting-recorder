import Foundation
import Speech
import AVFoundation
import os.log

private let logger = Logger(subsystem: "com.meetingrecorder", category: "Transcription")

/// Minimal transcription service — kept for potential future use.
/// Primary transcription is now handled by the multimodal LLM via audio file.
@Observable
final class TranscriptionService {
    private(set) var isTranscribing = false
    private(set) var segments: [TranscriptSegment] = []
    private(set) var currentPartialText: String = ""

    var fullTranscript: String {
        segments.filter(\.isFinal).map(\.text).joined(separator: " ")
    }

    /// File-based transcription using SFSpeechRecognizer (fallback)
    func transcribeFile(at url: URL, locale: Locale = Locale(identifier: "zh-Hans")) async throws -> String {
        let recognizer = SFSpeechRecognizer(locale: locale)
        guard let recognizer, recognizer.isAvailable else {
            throw TranscriptionError.recognizerUnavailable
        }

        let request = SFSpeechURLRecognitionRequest(url: url)
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        request.shouldReportPartialResults = false

        return try await withCheckedThrowingContinuation { continuation in
            recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                if let result, result.isFinal {
                    continuation.resume(returning: result.bestTranscription.formattedString)
                }
            }
        }
    }
}

enum TranscriptionError: LocalizedError {
    case recognizerUnavailable
    case requestCreationFailed
    case notAuthorized

    var errorDescription: String? {
        switch self {
        case .recognizerUnavailable: return "Speech recognizer is not available"
        case .requestCreationFailed: return "Failed to create speech recognition request"
        case .notAuthorized: return "Speech recognition not authorized"
        }
    }
}
