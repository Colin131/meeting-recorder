import Foundation

enum LLMConfigurationStore {
    static func load() -> LLMConfiguration {
        let providerRaw = UserDefaults.standard.string(forKey: Constants.Defaults.llmProvider) ?? AppSettings.defaultLLMProvider
        let providerKind = LLMProviderKind(rawValue: providerRaw) ?? .gemini
        let transcriptionRaw = UserDefaults.standard.string(forKey: Constants.Defaults.transcriptionProvider)
            ?? AppSettings.defaultTranscriptionProvider
        let transcriptionProviderKind = TranscriptionProviderKind(rawValue: transcriptionRaw) ?? .cloud
        let localModelRaw = UserDefaults.standard.string(forKey: Constants.Defaults.localWhisperModel)
            ?? AppSettings.defaultLocalWhisperModel
        let localWhisperModel = LocalWhisperModel(rawValue: localModelRaw) ?? .largeTurbo

        let geminiKey = KeychainHelper.loadString(forKey: Constants.Keychain.geminiAPIKey) ?? ""
        let geminiModel = UserDefaults.standard.string(forKey: Constants.Defaults.geminiModel) ?? AppSettings.defaultModel

        return LLMConfiguration(
            providerKind: providerKind,
            transcriptionProviderKind: transcriptionProviderKind,
            localWhisperModel: localWhisperModel,
            geminiAPIKey: geminiKey,
            geminiModel: geminiModel,
            azureAPIKey: KeychainHelper.loadString(forKey: Constants.Keychain.azureOpenAIAPIKey) ?? "",
            azureEndpoint: UserDefaults.standard.string(forKey: Constants.Defaults.azureOpenAIEndpoint) ?? "",
            azureChatDeployment: UserDefaults.standard.string(forKey: Constants.Defaults.azureOpenAIChatDeployment) ?? "",
            azureTranscriptionDeployment: UserDefaults.standard.string(forKey: Constants.Defaults.azureOpenAITranscriptionDeployment) ?? "",
            azureAPIVersion: UserDefaults.standard.string(forKey: Constants.Defaults.azureOpenAIAPIVersion) ?? AppSettings.defaultAzureOpenAIAPIVersion
        )
    }
}

struct OpenAISettings {
    var endpoint = UserDefaults.standard.string(forKey: "openAIBaseURL") ?? "https://api.openai.com/v1"
    var chat = UserDefaults.standard.string(forKey: "openAIChat") ?? "gpt-4.1-mini"
    var audio = UserDefaults.standard.string(forKey: "openAIAudio") ?? "gpt-4o-mini-transcribe"
}
