import Foundation
import AVFoundation
import os.log

private let serviceLogger = Logger(subsystem: "com.meetingrecorder", category: "LLMService")

@Observable
final class LLMService {
    private var provider: (any LLMProvider)?
    private var transcriber: (any AudioTranscriber)?
    private var usesDedicatedTranscriber = false
    private(set) var isProcessing = false
    private(set) var processingStatus: String = ""

    var configuredTranscriberName: String? {
        transcriber?.name
    }

    /// Max audio chunk duration in seconds (5 minutes — keeps each base64 payload under ~7MB)
    private let maxChunkDuration: TimeInterval = 5 * 60
    private let audioActivityDetector = AudioActivityDetector()

    // Streaming transcription state — used when chunks arrive during recording
    private var streamingTranscripts: [Int: String] = [:]
    private var streamingTasks: [Int: Task<String, Error>] = [:]
    /// Chunk file URLs by index. Kept until the chunk's transcript is successfully stored,
    /// so failed chunks can be retried at the end of the recording when the network may
    /// have recovered.
    private var streamingChunkURLs: [Int: URL] = [:]
    private var streamingTotalChunks: Int?
    private(set) var streamingCompletedCount = 0

    /// The full joined transcript produced by the most recent
    /// `finishStreamingAndSummarize()` / `summarizeAudio()` call. The caller reads
    /// this after summarization to persist the raw transcript to its sidecar file
    /// (the summary path itself only needs the text transiently). Set even on the
    /// no-speech path so the transcript view can show the sentinel honestly.
    private(set) var lastFullTranscript: String?

    func configureProvider(apiKey: String, model: String) {
        let gemini = GeminiProvider(apiKey: apiKey, model: model)
        provider = gemini
        transcriber = gemini
        usesDedicatedTranscriber = false
    }

    func configureProvider(_ configuration: LLMConfiguration) {
        let summaryProvider: any LLMProvider
        switch configuration.providerKind {
        case .gemini:
            summaryProvider = GeminiProvider(apiKey: configuration.geminiAPIKey, model: configuration.geminiModel)
        case .openAI:
            let settings = configuration.openAI
            summaryProvider = AzureOpenAIProvider(
                apiKey: OpenAIKey.read(settings.endpoint),
                endpoint: settings.endpoint,
                chatDeployment: settings.chat.trimmingCharacters(in: .whitespacesAndNewlines),
                transcriptionDeployment: settings.audio.trimmingCharacters(in: .whitespacesAndNewlines),
                apiVersion: "", compatible: true)
        case .azureOpenAI:
            summaryProvider = AzureOpenAIProvider(
                apiKey: configuration.azureAPIKey,
                endpoint: configuration.azureEndpoint,
                chatDeployment: configuration.azureChatDeployment,
                transcriptionDeployment: configuration.azureTranscriptionDeployment,
                apiVersion: configuration.azureAPIVersion
            )
        }
        provider = summaryProvider

        switch configuration.transcriptionProviderKind {
        case .cloud:
            transcriber = summaryProvider
            usesDedicatedTranscriber = false
        case .localWhisper:
            transcriber = LocalWhisperProvider(model: configuration.localWhisperModel)
            usesDedicatedTranscriber = true
        }
    }

    // MARK: - Streaming transcription (chunks arrive during recording)

    /// Reset streaming state at the start of a new recording.
    func startStreamingTranscription() {
        streamingTasks.values.forEach { $0.cancel() }
        streamingTranscripts.removeAll()
        streamingTasks.removeAll()
        streamingChunkURLs.removeAll()
        streamingTotalChunks = nil
        streamingCompletedCount = 0
        lastFullTranscript = nil
        isProcessing = true
        processingStatus = "录制中（流式转录）..."
    }

    /// Submit a chunk for background transcription. Safe to call from any thread.
    /// `isLast == true` marks the final chunk produced when the user stops recording.
    func submitChunk(url: URL, index: Int, isLast: Bool) {
        guard let transcriber else {
            serviceLogger.error("submitChunk(\(index)): transcriber not configured")
            return
        }
        if isLast {
            streamingTotalChunks = index + 1
        }
        // Track URL so we can retry on failure (file is deleted only on success below)
        streamingChunkURLs[index] = url

        let task = Task<String, Error> { [weak self] in
            guard let self else { return "" }
            do {
                let text = try await self.withRetry(maxAttempts: 3) {
                    try await transcriber.transcribeAudio(audioURL: url)
                }
                self.streamingTranscripts[index] = text
                self.streamingCompletedCount += 1
                // Persist to a sidecar .txt next to the chunk BEFORE deleting the chunk —
                // if app crashes or SCStream-death prevents finishStreamingAndSummarize from
                // ever running, we can recover all successful chunks on next launch.
                self.persistChunkTranscript(text: text, chunkURL: url, index: index)
                serviceLogger.info("Chunk \(index) transcribed: \(text.count) chars (\(self.streamingCompletedCount) done)")
                try? FileManager.default.removeItem(at: url)
                self.streamingChunkURLs.removeValue(forKey: index)
                return text
            } catch {
                serviceLogger.error("Chunk \(index) failed (will retry at end): \(error.localizedDescription)")
                throw error
            }
        }
        streamingTasks[index] = task
    }

    /// Write a successfully-transcribed chunk's text to a sidecar `.txt` in the
    /// same chunks_<base>/ directory. Pattern: `chunk_N.txt`. Lets us reconstruct
    /// a meeting's transcript even if the app crashes / SCStream dies before
    /// finishStreamingAndSummarize runs.
    private func persistChunkTranscript(text: String, chunkURL: URL, index: Int) {
        let dir = chunkURL.deletingLastPathComponent()
        let txtURL = dir.appendingPathComponent("chunk_\(index).txt")
        try? text.write(to: txtURL, atomically: true, encoding: .utf8)
    }

    /// Load any persisted chunk transcripts from a chunks_<base>/ directory.
    /// Returns [chunkIndex: transcript text], sorted. Used by recovery flows
    /// (e.g. opening a meeting whose recording was interrupted).
    static func loadPersistedTranscripts(from chunksDir: URL) -> [Int: String] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: chunksDir.path) else {
            return [:]
        }
        var result: [Int: String] = [:]
        for name in entries where name.hasPrefix("chunk_") && name.hasSuffix(".txt") {
            let idxPart = name.dropFirst("chunk_".count).dropLast(".txt".count)
            guard let idx = Int(idxPart) else { continue }
            let url = chunksDir.appendingPathComponent(name)
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                result[idx] = text
            }
        }
        return result
    }

    /// Wait for all submitted chunks, then summarize the joined transcript.
    /// At the end, do a final retry pass on any chunks that failed during recording —
    /// the network is often more stable after the meeting ends.
    func finishStreamingAndSummarize() async throws -> MeetingSummary {
        guard let provider, let transcriber else { throw LLMError.invalidAPIKey }
        defer {
            isProcessing = false
            // Best-effort cleanup of any chunk files left over from failed retries
            for (_, url) in streamingChunkURLs {
                try? FileManager.default.removeItem(at: url)
            }
            streamingTranscripts.removeAll()
            streamingTasks.removeAll()
            streamingChunkURLs.removeAll()
            streamingTotalChunks = nil
            streamingCompletedCount = 0
        }

        let total = streamingTasks.count
        processingStatus = "等待转录完成 (\(streamingCompletedCount)/\(total))..."
        serviceLogger.info("Awaiting \(total) chunk transcriptions")

        // Await every submitted task (most should already be done)
        for (idx, task) in streamingTasks.sorted(by: { $0.key < $1.key }) {
            do {
                _ = try await task.value
            } catch {
                serviceLogger.error("Chunk \(idx) failed during recording — will retry at end")
            }
            processingStatus = "等待转录完成 (\(streamingCompletedCount)/\(total))..."
        }

        // Final retry pass for chunks that failed during the meeting.
        // Network is often more stable now (meeting over, user back at desk, etc).
        // Use 5 attempts with the existing exponential backoff (~1+2+4+8+16s = up to 31s per chunk).
        let allIndices = Set(streamingTasks.keys)
        let succeededIndices = Set(streamingTranscripts.keys)
        let failedIndices = allIndices.subtracting(succeededIndices).sorted()

        if !failedIndices.isEmpty {
            serviceLogger.info("Final retry pass: \(failedIndices.count) failed chunks: \(failedIndices)")
            for (i, idx) in failedIndices.enumerated() {
                guard let url = streamingChunkURLs[idx],
                      FileManager.default.fileExists(atPath: url.path) else {
                    serviceLogger.warning("Chunk \(idx) URL missing, cannot retry")
                    continue
                }
                processingStatus = "重试失败片段 \(i + 1)/\(failedIndices.count)..."
                do {
                    let text = try await withRetry(maxAttempts: 5) {
                        try await transcriber.transcribeAudio(audioURL: url)
                    }
                    streamingTranscripts[idx] = text
                    serviceLogger.info("Chunk \(idx) recovered on final retry: \(text.count) chars")
                    try? FileManager.default.removeItem(at: url)
                    streamingChunkURLs.removeValue(forKey: idx)
                } catch {
                    serviceLogger.error("Chunk \(idx) failed final retry too — giving up: \(error.localizedDescription)")
                }
            }
        }

        let sorted = streamingTranscripts.sorted { $0.key < $1.key }
        let fullTranscript = sorted.map { $0.value }.joined(separator: "\n\n")
        // Expose for the caller to persist as the raw-transcript sidecar. Set before
        // the no-speech guard below so even an all-[NO_SPEECH] recording surfaces its
        // (sentinel) transcript rather than nothing.
        lastFullTranscript = fullTranscript
        serviceLogger.info("Full transcript: \(fullTranscript.count) chars from \(sorted.count)/\(total) chunks")

        // Strip the [NO_SPEECH] sentinel + common silence markers, then check meaningful length.
        // This guards against the LLM hallucinating a meeting from empty/noisy audio.
        let meaningful = sanitizedTranscriptLength(fullTranscript)
        serviceLogger.info("Meaningful transcript: \(meaningful) chars (raw \(fullTranscript.count))")
        guard hasMeaningfulTranscript(fullTranscript) else {
            throw LLMError.noSpeechDetected
        }

        processingStatus = "正在生成纪要..."
        if fullTranscript.count > 100_000 {
            return try await summarizeChunkedText(transcript: fullTranscript, provider: provider)
        }
        return try await withRetry(maxAttempts: 2) {
            try await provider.generateSummary(transcript: fullTranscript)
        }
    }

    /// Reject silence/noise without discarding short but valid test recordings.
    /// Ten meaningful characters filters common one-word silence hallucinations while
    /// allowing a clear short Chinese sentence to reach the summary provider.
    static let minMeaningfulTranscriptLength = 10

    func hasMeaningfulTranscript(_ raw: String) -> Bool {
        sanitizedTranscriptLength(raw) >= Self.minMeaningfulTranscriptLength
    }

    /// Strip silence sentinels and noise markers, return the remaining meaningful char count.
    ///
    /// `internal` (not `private`) so the unit tests can call the *real* guard directly
    /// — see `testGuardUsesCanonicalMarkerSource`. If this forks its own marker list
    /// instead of delegating to `TranscriptSanitizer`, that test must catch it, which
    /// it can only do by hitting this exact method rather than re-implementing the
    /// filter inline.
    func sanitizedTranscriptLength(_ raw: String) -> Int {
        // Markers come from the shared TranscriptSanitizer so this guard and the
        // transcript-view display can never drift apart.
        let text = TranscriptSanitizer.stripMarkers(from: raw)
        // Drop punctuation/whitespace-only content so a model that just returns "..." doesn't pass
        let stripped = text.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar) &&
            !CharacterSet.punctuationCharacters.contains(scalar) &&
            !CharacterSet.symbols.contains(scalar)
        }
        return stripped.count
    }

    // MARK: - Audio-based summarization (primary flow)

    /// Process an audio file: short → direct summary, long → chunk transcribe then summarize
    func summarizeAudio(fileURL: URL) async throws -> MeetingSummary {
        guard let provider, let transcriber else { throw LLMError.invalidAPIKey }

        isProcessing = true
        defer { isProcessing = false }
        // Reset so a short-audio summarize (which has no separate transcript step)
        // doesn't leave a stale transcript from a previous long-audio run visible.
        lastFullTranscript = nil

        let duration = try audioDuration(of: fileURL)
        serviceLogger.info("Audio duration: \(Int(duration))s, chunk threshold: \(Int(self.maxChunkDuration))s")

        if duration <= maxChunkDuration {
            if usesDedicatedTranscriber {
                processingStatus = "正在本地转录音频..."
                let transcript = try await transcriber.transcribeAudio(audioURL: fileURL)
                lastFullTranscript = transcript
                guard hasMeaningfulTranscript(transcript) else {
                    throw LLMError.noSpeechDetected
                }
                processingStatus = "正在生成纪要..."
                return try await withRetry(maxAttempts: 2) {
                    try await provider.generateSummary(transcript: transcript)
                }
            }

            // Cloud mode keeps the existing one-step audio → summary path.
            processingStatus = "正在分析音频..."
            return try await withRetry(maxAttempts: 2) {
                try await provider.generateSummaryFromAudio(audioURL: fileURL)
            }
        } else {
            // Long audio: split → transcribe chunks → combine → summarize
            return try await processLongAudio(
                fileURL: fileURL,
                duration: duration,
                provider: provider,
                transcriber: transcriber
            )
        }
    }

    // MARK: - Transcription-only (history backfill)

    /// Transcribe an existing audio file to raw text WITHOUT summarizing. Used by the
    /// history-backfill flow: a meeting that has a `.m4a` but no persisted transcript
    /// (e.g. recorded before the transcript sidecar existed) can regenerate its 原文 on
    /// demand. Reuses the same chunk-split + Gemini `transcribeAudio` + retry path as
    /// the long-audio summarize flow, so the result mirrors what a fresh recording
    /// would have stored.
    ///
    /// Throws `LLMError.noSpeechDetected` if the audio yields no meaningful speech
    /// (same guard as the recording flow) so the caller can show an honest placeholder.
    func transcribeAudioFile(fileURL: URL) async throws -> String {
        guard let transcriber else { throw LLMError.invalidAPIKey }

        isProcessing = true
        defer { isProcessing = false }
        lastFullTranscript = nil

        let duration = try audioDuration(of: fileURL)
        serviceLogger.info("Backfill transcribe: \(Int(duration))s audio")

        // Split into the same 5-min chunks the recording/long-audio path uses, then
        // transcribe each. For short audio this is a single chunk == the whole file.
        let chunkURLs: [URL]
        let isWholeFile: Bool
        if duration <= maxChunkDuration {
            chunkURLs = [fileURL]
            isWholeFile = true
        } else {
            processingStatus = "正在切分音频..."
            chunkURLs = try await splitAudio(fileURL: fileURL, duration: duration)
            isWholeFile = false
        }

        // splitAudio writes `chunk_<i>.m4a` as *siblings* of the source audio (into
        // fileURL's parent dir — it makes no chunks_<base>/ subdirectory of its own).
        // We delete each chunk after a successful transcribe below, but if any chunk
        // throws mid-loop the already-split (and not-yet-reached) chunk files leak —
        // and cleanupOrphans only sweeps chunks_*/ dirs + .system/.mic temps, never
        // stray chunk_<i>.m4a. This defer mops up whatever's left on every exit path,
        // success or throw. Never touches the user's source recording (isWholeFile).
        defer {
            if !isWholeFile {
                for url in chunkURLs {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }

        var parts: [String] = []
        var skippedSilentChunks = 0
        for (i, chunkURL) in chunkURLs.enumerated() {
            processingStatus = "正在检查第 \(i + 1)/\(chunkURLs.count) 段..."
            if shouldSkipSilentAudio(chunkURL, index: i, total: chunkURLs.count) {
                skippedSilentChunks += 1
                serviceLogger.info("Skipping silent backfill chunk \(i + 1)/\(chunkURLs.count)")
                if !isWholeFile {
                    try? FileManager.default.removeItem(at: chunkURL)
                }
                continue
            }

            processingStatus = "正在转录第 \(i + 1)/\(chunkURLs.count) 段..."
            let text = try await withRetry(maxAttempts: 5) {
                try await transcriber.transcribeAudio(audioURL: chunkURL)
            }
            parts.append(text)
            // Only delete chunk files we created — never the user's source recording.
            // (The defer above is the catch-all; this keeps disk pressure low for long
            // audio by freeing each chunk as soon as it's transcribed.)
            if !isWholeFile {
                try? FileManager.default.removeItem(at: chunkURL)
            }
        }

        let fullTranscript = parts.joined(separator: "\n\n")
        lastFullTranscript = fullTranscript
        serviceLogger.info("Backfill transcript: \(fullTranscript.count) chars from \(chunkURLs.count - skippedSilentChunks)/\(chunkURLs.count) chunks; skipped \(skippedSilentChunks) silent chunks")

        // Same meaningful-content guard as the recording flow so an all-silence audio
        // surfaces a clear error instead of an empty transcript file.
        guard hasMeaningfulTranscript(fullTranscript) else {
            throw LLMError.noSpeechDetected
        }

        return fullTranscript
    }

    // MARK: - Text-based summarization (fallback)

    func summarize(transcript: String) async throws -> MeetingSummary {
        guard let provider else { throw LLMError.invalidAPIKey }

        isProcessing = true
        defer { isProcessing = false }

        if transcript.count > 100_000 {
            return try await summarizeChunkedText(transcript: transcript, provider: provider)
        }

        return try await withRetry(maxAttempts: 3) {
            try await provider.generateSummary(transcript: transcript)
        }
    }

    // MARK: - Long audio processing

    private func processLongAudio(
        fileURL: URL,
        duration: TimeInterval,
        provider: any LLMProvider,
        transcriber: any AudioTranscriber
    ) async throws -> MeetingSummary {
        // 1. Split audio into chunks
        processingStatus = "正在切分音频..."
        let chunkURLs = try await splitAudio(fileURL: fileURL, duration: duration)
        serviceLogger.info("Split into \(chunkURLs.count) chunks")

        // 2. Transcribe each chunk — 5 retries with exponential backoff (~31s max wait)
        // gives more grace for transient network drops in long meetings.
        var fullTranscript = ""
        for (i, chunkURL) in chunkURLs.enumerated() {
            processingStatus = "正在转录第 \(i + 1)/\(chunkURLs.count) 段..."
            serviceLogger.info("Transcribing chunk \(i + 1)/\(chunkURLs.count)")

            let chunkText = try await withRetry(maxAttempts: 5) {
                try await transcriber.transcribeAudio(audioURL: chunkURL)
            }

            fullTranscript += chunkText + "\n\n"

            // Clean up chunk file
            try? FileManager.default.removeItem(at: chunkURL)
        }

        serviceLogger.info("Full transcript: \(fullTranscript.count) chars")
        // Expose so a regenerate-from-audio can also refresh the raw-transcript sidecar.
        lastFullTranscript = fullTranscript

        // 3. Summarize the complete transcript
        processingStatus = "正在生成纪要..."
        return try await withRetry(maxAttempts: 2) {
            try await provider.generateSummary(transcript: fullTranscript)
        }
    }

    /// Split an audio file into chunks of maxChunkDuration
    private func splitAudio(fileURL: URL, duration: TimeInterval) async throws -> [URL] {
        let asset = AVURLAsset(url: fileURL)
        let chunkCount = Int(ceil(duration / maxChunkDuration))
        var chunkURLs: [URL] = []

        let directory = fileURL.deletingLastPathComponent()

        // If we throw partway through, the chunks already exported (in `chunkURLs`)
        // are never returned, so the caller's cleanup never sees them and they leak.
        // (cleanupOrphans only sweeps chunks_*/ dirs + .system/.mic temps, never stray
        // sibling chunk_<i>.m4a.) Mop up whatever we've written so far before
        // re-throwing. Only ever the `chunk_<i>.m4a` files this function created —
        // never `fileURL`, the user's source recording.
        func cleanupPartialChunks() {
            for url in chunkURLs {
                try? FileManager.default.removeItem(at: url)
            }
        }

        for i in 0..<chunkCount {
            let startTime = CMTime(seconds: Double(i) * maxChunkDuration, preferredTimescale: 600)
            let endSeconds = min(Double(i + 1) * maxChunkDuration, duration)
            let endTime = CMTime(seconds: endSeconds, preferredTimescale: 600)
            let timeRange = CMTimeRange(start: startTime, end: endTime)

            let chunkURL = directory.appendingPathComponent("chunk_\(i).m4a")
            try? FileManager.default.removeItem(at: chunkURL)

            guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                cleanupPartialChunks()
                throw LLMError.invalidResponse
            }

            exportSession.outputURL = chunkURL
            exportSession.outputFileType = .m4a
            exportSession.timeRange = timeRange

            await exportSession.export()

            if exportSession.status == .completed {
                chunkURLs.append(chunkURL)
                serviceLogger.info("Chunk \(i): \(Int(endSeconds - Double(i) * self.maxChunkDuration))s")
            } else if let error = exportSession.error {
                serviceLogger.error("Chunk export failed: \(error.localizedDescription)")
                cleanupPartialChunks()
                throw LLMError.networkError(error)
            }
        }

        return chunkURLs
    }

    /// Get duration of an audio file
    private func audioDuration(of url: URL) throws -> TimeInterval {
        let asset = AVURLAsset(url: url)
        return CMTimeGetSeconds(asset.duration)
    }

    private func shouldSkipSilentAudio(_ url: URL, index: Int, total: Int) -> Bool {
        do {
            let report = try audioActivityDetector.analyze(url: url)
            serviceLogger.info(
                "Audio activity chunk \(index + 1)/\(total): active=\(String(format: "%.2f", report.activeDuration))s duration=\(String(format: "%.2f", report.duration))s peak=\(String(format: "%.1f", report.peakDBFS))dBFS"
            )
            return !report.containsAudibleContent
        } catch {
            serviceLogger.warning("Audio activity check failed for chunk \(index + 1)/\(total), will transcribe: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Chunked text summarization

    private func summarizeChunkedText(transcript: String, provider: any LLMProvider) async throws -> MeetingSummary {
        let chunkSize = 80_000
        let overlap = 2_000
        var chunks: [String] = []

        var start = transcript.startIndex
        while start < transcript.endIndex {
            let end = transcript.index(start, offsetBy: chunkSize, limitedBy: transcript.endIndex) ?? transcript.endIndex
            chunks.append(String(transcript[start..<end]))
            if end == transcript.endIndex { break }
            start = transcript.index(end, offsetBy: -overlap, limitedBy: transcript.startIndex) ?? transcript.startIndex
        }

        var chunkSummaries: [String] = []
        for (i, chunk) in chunks.enumerated() {
            let summary = try await provider.generateSummary(transcript: "Part \(i + 1) of \(chunks.count):\n\n\(chunk)")
            chunkSummaries.append(summary.toMarkdown())
        }

        let consolidated = chunkSummaries.joined(separator: "\n\n---\n\n")
        return try await provider.generateSummary(
            transcript: "Please consolidate these partial meeting summaries into one:\n\n\(consolidated)"
        )
    }

    // MARK: - Retry

    private func withRetry<T>(maxAttempts: Int, operation: () async throws -> T) async throws -> T {
        var lastError: Error?
        for attempt in 0..<maxAttempts {
            do {
                return try await operation()
            } catch let error as LLMError where error == .rateLimited {
                lastError = error
                let delay = pow(2.0, Double(attempt)) + Double.random(in: 0...1)
                serviceLogger.warning("Rate limited, retrying in \(delay)s (attempt \(attempt + 1)/\(maxAttempts))")
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch let error as LLMError where isNetworkRetryable(error) {
                lastError = error
                let delay = pow(2.0, Double(attempt)) + Double.random(in: 0...2)
                serviceLogger.warning("Network error, retrying in \(delay)s (attempt \(attempt + 1)/\(maxAttempts)): \(error.localizedDescription)")
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                throw error
            }
        }
        throw lastError ?? LLMError.invalidResponse
    }

    /// Check if a network error is worth retrying (connection reset, timeout, etc.)
    private func isNetworkRetryable(_ error: LLMError) -> Bool {
        guard case .networkError(let underlying) = error else { return false }
        let nsError = underlying as NSError
        let retryableCodes = [
            NSURLErrorNetworkConnectionLost,     // -1005
            NSURLErrorTimedOut,                   // -1001
            NSURLErrorCannotConnectToHost,        // -1004
            NSURLErrorNotConnectedToInternet,     // -1009
        ]
        return retryableCodes.contains(nsError.code)
    }
}

extension LLMError: Equatable {
    static func == (lhs: LLMError, rhs: LLMError) -> Bool {
        switch (lhs, rhs) {
        case (.invalidAPIKey, .invalidAPIKey),
             (.rateLimited, .rateLimited),
             (.invalidResponse, .invalidResponse),
             (.contextTooLong, .contextTooLong),
             (.noSpeechDetected, .noSpeechDetected):
            return true
        case (.networkError, .networkError):
            return true
        default:
            return false
        }
    }
}
