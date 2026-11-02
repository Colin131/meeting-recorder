import Foundation
import AppKit
import os.log

@Observable
final class SettingsViewModel {
    var llmProvider: LLMProviderKind {
        didSet { UserDefaults.standard.set(llmProvider.rawValue, forKey: Constants.Defaults.llmProvider) }
    }
    var transcriptionProvider: TranscriptionProviderKind {
        didSet { UserDefaults.standard.set(transcriptionProvider.rawValue, forKey: Constants.Defaults.transcriptionProvider) }
    }
    var localWhisperModel: LocalWhisperModel {
        didSet {
            UserDefaults.standard.set(localWhisperModel.rawValue, forKey: Constants.Defaults.localWhisperModel)
            refreshLocalWhisperModelStatus()
        }
    }
    var geminiAPIKey: String = ""
    var geminiModel: String {
        didSet { UserDefaults.standard.set(geminiModel, forKey: Constants.Defaults.geminiModel) }
    }
    var azureOpenAIAPIKey: String = ""
    var azureOpenAIEndpoint: String {
        didSet { UserDefaults.standard.set(azureOpenAIEndpoint, forKey: Constants.Defaults.azureOpenAIEndpoint) }
    }
    var azureOpenAIChatDeployment: String {
        didSet { UserDefaults.standard.set(azureOpenAIChatDeployment, forKey: Constants.Defaults.azureOpenAIChatDeployment) }
    }
    var azureOpenAITranscriptionDeployment: String {
        didSet { UserDefaults.standard.set(azureOpenAITranscriptionDeployment, forKey: Constants.Defaults.azureOpenAITranscriptionDeployment) }
    }
    var azureOpenAIAPIVersion: String {
        didSet { UserDefaults.standard.set(azureOpenAIAPIVersion, forKey: Constants.Defaults.azureOpenAIAPIVersion) }
    }
    var summaryLanguage: String {
        didSet { UserDefaults.standard.set(summaryLanguage, forKey: Constants.Defaults.summaryLanguage) }
    }
    var summaryPromptMode: SummaryPromptMode {
        didSet { UserDefaults.standard.set(summaryPromptMode.rawValue, forKey: Constants.Defaults.summaryPromptMode) }
    }
    var customSummaryPrompt: String {
        didSet { UserDefaults.standard.set(customSummaryPrompt, forKey: Constants.Defaults.customSummaryPrompt) }
    }
    /// Persistent UID of the user's preferred mic input device. Empty = follow system default.
    var micInputDeviceUID: String {
        didSet { UserDefaults.standard.set(micInputDeviceUID, forKey: Constants.Defaults.micInputDeviceUID) }
    }
    /// Snapshot of currently-attached input devices. Refreshed each time Settings opens.
    private(set) var availableInputDevices: [AudioInputDeviceManager.Device] = []

    private(set) var connectionTestResult: String?
    private(set) var isTesting = false
    private(set) var localWhisperModelStatus: LocalWhisperModelStatus = .notDownloaded

    let audioFileManager = AudioFileManager()

    init() {
        let savedSummaryLanguage = UserDefaults.standard.string(forKey: Constants.Defaults.summaryLanguage) ?? "zh"
        let providerRaw = UserDefaults.standard.string(forKey: Constants.Defaults.llmProvider) ?? AppSettings.defaultLLMProvider
        let transcriptionRaw = UserDefaults.standard.string(forKey: Constants.Defaults.transcriptionProvider)
            ?? AppSettings.defaultTranscriptionProvider
        let localModelRaw = UserDefaults.standard.string(forKey: Constants.Defaults.localWhisperModel)
            ?? AppSettings.defaultLocalWhisperModel
        let promptModeRaw = UserDefaults.standard.string(forKey: Constants.Defaults.summaryPromptMode)
            ?? AppSettings.defaultSummaryPromptMode
        self.llmProvider = LLMProviderKind(rawValue: providerRaw) ?? .gemini
        self.transcriptionProvider = TranscriptionProviderKind(rawValue: transcriptionRaw) ?? .cloud
        self.localWhisperModel = LocalWhisperModel(rawValue: localModelRaw) ?? .largeTurbo
        self.geminiModel = UserDefaults.standard.string(forKey: Constants.Defaults.geminiModel) ?? AppSettings.defaultModel
        self.azureOpenAIEndpoint = UserDefaults.standard.string(forKey: Constants.Defaults.azureOpenAIEndpoint) ?? ""
        self.azureOpenAIChatDeployment = UserDefaults.standard.string(forKey: Constants.Defaults.azureOpenAIChatDeployment) ?? ""
        self.azureOpenAITranscriptionDeployment = UserDefaults.standard.string(forKey: Constants.Defaults.azureOpenAITranscriptionDeployment) ?? ""
        self.azureOpenAIAPIVersion = UserDefaults.standard.string(forKey: Constants.Defaults.azureOpenAIAPIVersion) ?? AppSettings.defaultAzureOpenAIAPIVersion
        self.summaryLanguage = savedSummaryLanguage
        self.summaryPromptMode = SummaryPromptMode(rawValue: promptModeRaw) ?? .concise
        self.customSummaryPrompt = UserDefaults.standard.string(forKey: Constants.Defaults.customSummaryPrompt)
            ?? LLMPrompt.conciseSystemPrompt(language: savedSummaryLanguage)
        self.micInputDeviceUID = UserDefaults.standard.string(forKey: Constants.Defaults.micInputDeviceUID) ?? ""

        // Load custom API key if set
        self.geminiAPIKey = KeychainHelper.loadString(forKey: Constants.Keychain.geminiAPIKey) ?? ""
        self.azureOpenAIAPIKey = KeychainHelper.loadString(forKey: Constants.Keychain.azureOpenAIAPIKey) ?? ""

        refreshAvailableInputDevices()
        refreshLocalWhisperModelStatus()
    }

    /// Re-enumerate currently-attached input devices. Call when Settings opens or
    /// when user clicks a refresh button.
    func refreshAvailableInputDevices() {
        availableInputDevices = AudioInputDeviceManager.listInputDevices()
    }

    var providerDisplayName: String {
        llmProvider.displayName
    }

    func resetCustomSummaryPrompt() {
        customSummaryPrompt = LLMPrompt.conciseSystemPrompt(language: summaryLanguage)
    }

    func saveAPIKey() {
        if !geminiAPIKey.isEmpty {
            try? KeychainHelper.saveString(geminiAPIKey, forKey: Constants.Keychain.geminiAPIKey)
        } else {
            try? KeychainHelper.delete(key: Constants.Keychain.geminiAPIKey)
        }
    }

    func saveAzureOpenAIAPIKey() {
        if !azureOpenAIAPIKey.isEmpty {
            try? KeychainHelper.saveString(azureOpenAIAPIKey, forKey: Constants.Keychain.azureOpenAIAPIKey)
        } else {
            try? KeychainHelper.delete(key: Constants.Keychain.azureOpenAIAPIKey)
        }
    }

    func refreshLocalWhisperModelStatus() {
        localWhisperModelStatus = LocalWhisperProvider.isModelDownloaded(localWhisperModel)
            ? .downloaded
            : .notDownloaded
    }

    @MainActor
    func prepareLocalWhisperModel() async {
        localWhisperModelStatus = .downloading(0)
        let provider = LocalWhisperProvider(model: localWhisperModel)

        do {
            try await provider.prepare { [weak self] progress in
                Task { @MainActor in
                    self?.localWhisperModelStatus = .downloading(progress)
                }
            }
            localWhisperModelStatus = .ready
        } catch {
            localWhisperModelStatus = .failed(error.localizedDescription)
        }
    }

    func testConnection() async {
        isTesting = true
        connectionTestResult = nil

        let llmService = LLMService()
        llmService.configureProvider(currentConfiguration)

        do {
            let _ = try await llmService.summarize(transcript: "Test: This is a brief test meeting. John said hello. Meeting ended.")
            connectionTestResult = L10n.connectionSuccess
        } catch {
            connectionTestResult = "\(L10n.isEnglish ? "Failed" : "失败"): \(error.localizedDescription)"
        }

        isTesting = false
    }

    private var currentConfiguration: LLMConfiguration {
        LLMConfiguration(
            providerKind: llmProvider,
            transcriptionProviderKind: transcriptionProvider,
            localWhisperModel: localWhisperModel,
            geminiAPIKey: geminiAPIKey,
            geminiModel: geminiModel,
            azureAPIKey: azureOpenAIAPIKey,
            azureEndpoint: azureOpenAIEndpoint,
            azureChatDeployment: azureOpenAIChatDeployment,
            azureTranscriptionDeployment: azureOpenAITranscriptionDeployment,
            azureAPIVersion: azureOpenAIAPIVersion
        )
    }

    var supportedLocales: [(String, String)] {
        [
            ("zh-Hans", "中文（简体）"),
            ("en-US", "English (US)"),
            ("ja-JP", "日本語"),
            ("ko-KR", "한국어")
        ]
    }
}

enum LocalWhisperModelStatus: Equatable {
    case notDownloaded
    case downloading(Double)
    case downloaded
    case ready
    case failed(String)

    var isPreparing: Bool {
        if case .downloading = self { return true }
        return false
    }
}
