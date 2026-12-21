import XCTest
@testable import Meeting_Copilot

final class LLMPromptTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "LLMPromptTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testConciseIsTheDefaultPrompt() {
        defaults.set("zh", forKey: Constants.Defaults.summaryLanguage)

        XCTAssertEqual(AppSettings.defaultSummaryPromptMode, SummaryPromptMode.concise.rawValue)
        XCTAssertEqual(
            LLMPrompt.selectedSystemPrompt(defaults: defaults),
            LLMPrompt.conciseSystemPrompt(language: "zh")
        )
    }

    func testDetailedPromptAddsSubstantialDepthGuidance() {
        defaults.set("zh", forKey: Constants.Defaults.summaryLanguage)
        defaults.set(SummaryPromptMode.detailed.rawValue, forKey: Constants.Defaults.summaryPromptMode)

        let concise = LLMPrompt.conciseSystemPrompt(language: "zh")
        let detailed = LLMPrompt.selectedSystemPrompt(defaults: defaults)

        XCTAssertTrue(detailed.hasPrefix(concise))
        XCTAssertGreaterThan(detailed.count, concise.count + 1_200)
        XCTAssertTrue(detailed.contains("讨论过程"))
        XCTAssertTrue(detailed.contains("方案与权衡"))
        XCTAssertTrue(detailed.contains("未决问题"))
    }

    func testPresetPromptsDoNotCapTopicCoverage() {
        let conciseZH = LLMPrompt.conciseSystemPrompt(language: "zh")
        let detailedZH = LLMPrompt.detailedSystemPrompt(language: "zh")
        let conciseEN = LLMPrompt.conciseSystemPrompt(language: "en")
        let detailedEN = LLMPrompt.detailedSystemPrompt(language: "en")

        for prompt in [conciseZH, detailedZH, conciseEN, detailedEN] {
            XCTAssertFalse(prompt.contains("4-6"))
            XCTAssertFalse(prompt.contains("6-10"))
            XCTAssertFalse(prompt.contains("200-400"))
            XCTAssertFalse(prompt.contains("400-800"))
            XCTAssertFalse(prompt.contains("150-300"))
            XCTAssertFalse(prompt.contains("300-600"))
        }

        XCTAssertTrue(conciseZH.contains("所有独立议题"))
        XCTAssertTrue(detailedZH.contains("所有独立议题"))
        XCTAssertTrue(conciseEN.contains("every independent topic"))
        XCTAssertTrue(detailedEN.contains("every independent topic"))
    }

    func testCustomPromptIsUsedVerbatim() {
        let custom = "Return the exact custom meeting format requested here."
        defaults.set(SummaryPromptMode.custom.rawValue, forKey: Constants.Defaults.summaryPromptMode)
        defaults.set(custom, forKey: Constants.Defaults.customSummaryPrompt)

        XCTAssertEqual(LLMPrompt.selectedSystemPrompt(defaults: defaults), custom)
    }

    func testBlankCustomPromptFallsBackToConcise() {
        defaults.set("en", forKey: Constants.Defaults.summaryLanguage)
        defaults.set(SummaryPromptMode.custom.rawValue, forKey: Constants.Defaults.summaryPromptMode)
        defaults.set(" \n ", forKey: Constants.Defaults.customSummaryPrompt)

        XCTAssertEqual(
            LLMPrompt.selectedSystemPrompt(defaults: defaults),
            LLMPrompt.conciseSystemPrompt(language: "en")
        )
    }
}

final class AzureOpenAIProviderTests: XCTestCase {
    func testChatRequestOmitsTemperature() {
        let provider = AzureOpenAIProvider(
            apiKey: "test-key",
            endpoint: "https://example.openai.azure.com",
            chatDeployment: "gpt-5.6-terra",
            transcriptionDeployment: "transcription",
            apiVersion: "2025-01-01-preview"
        )

        let body = provider.chatRequestBody(transcript: "Test transcript")

        XCTAssertNil(body["temperature"])
        XCTAssertNotNil(body["messages"])
    }
}

final class TranscriptionProviderRoutingTests: XCTestCase {
    func testCloudTranscriptionUsesTheSummaryProvider() {
        let service = LLMService()
        service.configureProvider(configuration(transcriptionProvider: .cloud))

        XCTAssertEqual(service.configuredTranscriberName, "Azure OpenAI")
    }

    func testLocalWhisperReplacesOnlyTheTranscriber() {
        let service = LLMService()
        service.configureProvider(configuration(transcriptionProvider: .localWhisper))

        XCTAssertEqual(service.configuredTranscriberName, "Local Whisper")
    }

    private func configuration(
        transcriptionProvider: TranscriptionProviderKind
    ) -> LLMConfiguration {
        LLMConfiguration(
            providerKind: .azureOpenAI,
            transcriptionProviderKind: transcriptionProvider,
            localWhisperModel: .largeTurbo,
            geminiAPIKey: "",
            geminiModel: "gemini-test",
            azureAPIKey: "test-key",
            azureEndpoint: "https://example.openai.azure.com",
            azureChatDeployment: "gpt-test",
            azureTranscriptionDeployment: "whisper-test",
            azureAPIVersion: "2025-01-01-preview"
        )
    }
}

final class LocalWhisperIntegrationTests: XCTestCase {
    func testLocalWhisperTranscribesFixtureWhenExplicitlyEnabled() async throws {
        let path = ProcessInfo.processInfo.environment["LOCAL_WHISPER_FIXTURE_PATH"]
            ?? "/tmp/local-whisper-integration.aiff"
        guard FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("Provide a local Whisper fixture to run the model integration test.")
        }

        let provider = LocalWhisperProvider(model: .largeTurbo)
        try await provider.prepare()
        let transcript = try await provider.transcribeAudio(audioURL: URL(fileURLWithPath: path))

        XCTAssertFalse(transcript.isEmpty)
        XCTAssertNotEqual(transcript, "[NO_SPEECH]")
        XCTAssertTrue(
            transcript.localizedCaseInsensitiveContains("whisper"),
            "Unexpected transcript: \(transcript)"
        )
    }
}

final class OpenAICompatibleTests: XCTestCase {
    func testCompatibleRequests() throws {
        let provider = AzureOpenAIProvider(apiKey: "dummy", endpoint: "https://api.openai.com/v1/",
            chatDeployment: "chat-test", transcriptionDeployment: "audio-test", apiVersion: "", compatible: true)
        for path in ["chat/completions", "audio/transcriptions"] {
            let request = try provider.request(path: path, deployment: "unused")
            XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/" + path)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer dummy")
            XCTAssertNil(request.value(forHTTPHeaderField: "api-key"))
        }
        XCTAssertEqual(provider.chatRequestBody(transcript: "test")["model"] as? String, "chat-test")
        XCTAssertNil(OpenAIKey.base("http://example.com"))
        XCTAssertNil(OpenAIKey.base("https://user@example.com/v1"))
    }
}
