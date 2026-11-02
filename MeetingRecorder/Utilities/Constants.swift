import Foundation

enum Constants {
    /// Known meeting app bundle identifiers
    static let meetingApps: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams": "Teams",
        "com.microsoft.teams2": "Teams"
    ]

    /// Window title keywords indicating an active meeting (macOS 14.0+)
    static let meetingWindowKeywords = [
        "Zoom Meeting", "Zoom Webinar",
        "Meeting with", "Call with",
        "Microsoft Teams call",
        "的会议",
        "的通话"
    ]

    /// Default storage directory
    static var defaultStorageDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Meeting Copilot", isDirectory: true)
    }

    /// Keychain keys
    enum Keychain {
        static let geminiAPIKey = "com.meetingrecorder.gemini-api-key"
        static let azureOpenAIAPIKey = "com.meetingrecorder.azure-openai-api-key"
    }

    /// UserDefaults keys
    enum Defaults {
        static let autoDetectEnabled = "autoDetectEnabled"
        static let llmProvider = "llmProvider"
        static let transcriptionProvider = "transcriptionProvider"
        static let localWhisperModel = "localWhisperModel"
        static let localWhisperModelFolderPrefix = "localWhisperModelFolder."
        static let geminiModel = "geminiModel"
        static let azureOpenAIEndpoint = "azureOpenAIEndpoint"
        static let azureOpenAIChatDeployment = "azureOpenAIChatDeployment"
        static let azureOpenAITranscriptionDeployment = "azureOpenAITranscriptionDeployment"
        static let azureOpenAIAPIVersion = "azureOpenAIAPIVersion"
        static let primaryLocale = "primaryLocale"
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let uiLanguage = "uiLanguage"
        static let summaryLanguage = "summaryLanguage"
        static let summaryPromptMode = "summaryPromptMode"
        static let customSummaryPrompt = "customSummaryPrompt"
        /// Persistent UID of the user's preferred mic input device. Empty string =
        /// follow system default (legacy behavior).
        static let micInputDeviceUID = "micInputDeviceUID"
    }

    /// Audio configuration
    enum Audio {
        static let sampleRate: Double = 48000
        static let channelCount: Int = 1
        static let bufferSize: UInt32 = 4096
    }

    /// Meeting detection polling interval
    static let detectionInterval: TimeInterval = 3.0

    /// SFSpeechRecognizer segment duration (restart before 1-min limit)
    static let transcriptionSegmentDuration: TimeInterval = 50.0

    /// UI language key
    enum UILanguage: String, CaseIterable {
        case chinese = "zh"
        case english = "en"

        var displayName: String {
            switch self {
            case .chinese: return "中文"
            case .english: return "English"
            }
        }
    }
}
