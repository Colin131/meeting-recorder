import Foundation
import os.log
import WhisperKit

private let whisperLogger = Logger(subsystem: "com.meetingrecorder", category: "LocalWhisper")

struct LocalWhisperProvider: AudioTranscriber {
    let name = "Local Whisper"
    let model: LocalWhisperModel

    func transcribeAudio(audioURL: URL) async throws -> String {
        try await LocalWhisperEngine.shared.transcribe(audioURL: audioURL, model: model)
    }

    func prepare(progress: (@Sendable (Double) -> Void)? = nil) async throws {
        try await LocalWhisperEngine.shared.prepare(model: model, progress: progress)
    }

    static func isModelDownloaded(_ model: LocalWhisperModel) -> Bool {
        LocalWhisperEngine.cachedModelFolder(for: model) != nil
    }
}

actor LocalWhisperEngine {
    static let shared = LocalWhisperEngine()

    private var pipeline: WhisperKit?
    private var loadedModel: LocalWhisperModel?

    func prepare(
        model: LocalWhisperModel,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        if pipeline != nil, loadedModel == model {
            progress?(1)
            return
        }

        do {
            let downloadBase = try Self.downloadBaseURL()
            let modelFolder: URL

            if let cached = Self.cachedModelFolder(for: model) {
                modelFolder = cached
                progress?(1)
            } else {
                whisperLogger.info("Downloading local Whisper model: \(model.rawValue, privacy: .public)")
                modelFolder = try await WhisperKit.download(
                    variant: model.rawValue,
                    downloadBase: downloadBase,
                    progressCallback: { downloadProgress in
                        progress?(downloadProgress.fractionCompleted)
                    }
                )
                UserDefaults.standard.set(
                    modelFolder.path,
                    forKey: Self.modelFolderDefaultsKey(for: model)
                )
            }

            let config = WhisperKitConfig(
                downloadBase: downloadBase,
                modelFolder: modelFolder.path,
                verbose: false,
                prewarm: false,
                load: true,
                download: false
            )
            pipeline = try await WhisperKit(config)
            loadedModel = model
            whisperLogger.info("Local Whisper model ready: \(model.rawValue, privacy: .public)")
        } catch {
            pipeline = nil
            loadedModel = nil
            whisperLogger.error("Local Whisper preparation failed: \(error.localizedDescription, privacy: .public)")
            throw LocalWhisperError.modelPreparationFailed(error.localizedDescription)
        }
    }

    func transcribe(audioURL: URL, model: LocalWhisperModel) async throws -> String {
        try await prepare(model: model)
        guard let pipeline else {
            throw LocalWhisperError.modelNotReady
        }

        do {
            let options = DecodingOptions(
                language: nil,
                usePrefillPrompt: true,
                detectLanguage: true,
                skipSpecialTokens: true,
                withoutTimestamps: true
            )
            let results = try await pipeline.transcribe(
                audioPath: audioURL.path,
                decodeOptions: options
            )
            let text = results.map(\.text)
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "[NO_SPEECH]" : text
        } catch {
            whisperLogger.error("Local Whisper transcription failed: \(error.localizedDescription, privacy: .public)")
            throw LocalWhisperError.transcriptionFailed(error.localizedDescription)
        }
    }

    nonisolated static func cachedModelFolder(for model: LocalWhisperModel) -> URL? {
        guard let path = UserDefaults.standard.string(forKey: modelFolderDefaultsKey(for: model)) else {
            return nil
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        return isCompleteModelFolder(folder) ? folder : nil
    }

    private nonisolated static func modelFolderDefaultsKey(for model: LocalWhisperModel) -> String {
        Constants.Defaults.localWhisperModelFolderPrefix + model.rawValue
    }

    private nonisolated static func downloadBaseURL() throws -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Meeting Copilot", isDirectory: true)
            .appendingPathComponent("WhisperModels", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private nonisolated static func isCompleteModelFolder(_ folder: URL) -> Bool {
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }

        let requiredPrefixes = ["MelSpectrogram", "AudioEncoder", "TextDecoder"]
        var found = Set<String>()
        for case let fileURL as URL in enumerator {
            for prefix in requiredPrefixes where fileURL.lastPathComponent.hasPrefix(prefix) {
                found.insert(prefix)
            }
            if found.count == requiredPrefixes.count {
                return true
            }
        }
        return false
    }
}

enum LocalWhisperError: LocalizedError {
    case modelNotReady
    case modelPreparationFailed(String)
    case transcriptionFailed(String)

    var errorDescription: String? {
        switch self {
        case .modelNotReady:
            return "本地 Whisper 模型尚未准备完成"
        case .modelPreparationFailed(let detail):
            return "本地 Whisper 模型下载或加载失败：\(detail)"
        case .transcriptionFailed(let detail):
            return "本地 Whisper 转录失败：\(detail)"
        }
    }
}
