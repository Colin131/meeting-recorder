import Foundation

struct AppSettings: Codable {
    var primaryLocale: String = "zh-Hans"
    var autoTranscribe: Bool = true
    var autoSummarize: Bool = true
    var storageDirectory: String = Constants.defaultStorageDirectory.path

    /// Default Gemini model. The bare model name (no `google/` prefix) is what
    /// Gemini's OpenAI-compat endpoint expects.
    static let defaultModel = "gemini-3-flash-preview"
    static let defaultLLMProvider = "gemini"
    static let defaultTranscriptionProvider = "cloud"
    static let defaultLocalWhisperModel = "large-v3-v20240930_626MB"
    static let defaultSummaryPromptMode = "concise"
    static let defaultAzureOpenAIAPIVersion = "2025-01-01-preview"
}
