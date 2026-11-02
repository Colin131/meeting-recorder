import Foundation
import SwiftUI
import os.log

private let logger = Logger(subsystem: "com.meetingrecorder", category: "ViewModel")

@Observable
final class MenuBarViewModel {
    let permissionManager = PermissionManager()
    let meetingDetector = MeetingDetector()
    let audioCaptureService = AudioCaptureService()
    let llmService = LLMService()
    let audioFileManager = AudioFileManager()
    let notesFileManager = NotesFileManager()

    private(set) var currentMeeting: Meeting?
    private(set) var errorMessage: String?
    /// When set, the error UI shows a "Open Settings" button for the relevant permission.
    /// .none means the error is generic (just a dismiss button).
    private(set) var errorAction: ErrorAction?
    private(set) var statusText: String = LanguageManager.shared.idle

    enum ErrorAction {
        case openScreenRecordingSettings
        case openMicrophoneSettings
    }

    var isRecording: Bool { audioCaptureService.isRecording }
    var autoDetectEnabled: Bool = UserDefaults.standard.bool(forKey: Constants.Defaults.autoDetectEnabled) {
        didSet {
            UserDefaults.standard.set(autoDetectEnabled, forKey: Constants.Defaults.autoDetectEnabled)
            if autoDetectEnabled { meetingDetector.startMonitoring() }
            else { meetingDetector.stopMonitoring() }
        }
    }

    init() {
        loadLLMConfig()
        wireChunkPipeline()
        wireUnexpectedStop()
    }

    /// If SCStream dies mid-recording (display sleep, display change, etc.) we want
    /// to treat it as if the user pressed stop — flush whatever's in flight and
    /// generate a partial summary — rather than leaving the recording in a zombie
    /// state where mic keeps writing but transcripts get silently lost.
    private func wireUnexpectedStop() {
        audioCaptureService.onUnexpectedStop = { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                guard self.isRecording else { return }  // already stopping/stopped
                logger.warning("Unexpected stop: \(error.localizedDescription) — auto-finalizing recording")
                self.errorMessage = "系统音频意外中断（\(error.localizedDescription)）。已自动保存录制内容并生成纪要。"
                self.errorAction = nil
                await self.stopRecording()
            }
        }
    }

    func initialize() async {
        await permissionManager.checkAllPermissions()
    }

    // MARK: - Recording

    func startRecording() async {
        logger.info("startRecording: entered")
        guard !isRecording else {
            logger.info("startRecording: already recording, bailing")
            return
        }

        // Pre-flight: ensure both permissions are granted. Show actionable error if not.
        logger.info("startRecording: checking mic permission (current=\(self.permissionManager.microphoneGranted))")
        if !permissionManager.microphoneGranted {
            logger.info("startRecording: requesting mic permission via AVCaptureDevice.requestAccess (will block on user response if first time)")
            await permissionManager.requestMicrophone()
            logger.info("startRecording: mic permission result=\(self.permissionManager.microphoneGranted)")
            if !permissionManager.microphoneGranted {
                errorMessage = "需要麦克风权限才能录音。请在系统设置中授予权限。"
                errorAction = .openMicrophoneSettings
                statusText = L10n.error
                return
            }
        }

        logger.info("startRecording: checking screen recording permission (will call SCShareableContent.current; may prompt)")
        await permissionManager.checkScreenRecording()
        logger.info("startRecording: screen recording permission result=\(self.permissionManager.screenRecordingGranted)")
        if !permissionManager.screenRecordingGranted {
            errorMessage = "需要屏幕录制权限才能捕获系统音频。请在系统设置中授予权限，然后重启应用。"
            errorAction = .openScreenRecordingSettings
            statusText = L10n.error
            return
        }

        do {
            // Settings can change while this long-lived view model is alive.
            loadLLMConfig()
            logger.info("startRecording: creating audio file URL")
            let outputURL = try audioFileManager.createAudioFileURL(appName: "Meeting")
            var meeting = Meeting(appName: "Meeting", bundleIdentifier: "system")
            meeting.audioFilePath = outputURL.path

            currentMeeting = meeting
            statusText = L10n.recording

            // Reset streaming pipeline so chunks fired during recording are tracked
            llmService.startStreamingTranscription()

            // Capture system-wide audio as AAC; chunks are pipelined to LLMService via onChunkReady
            logger.info("startRecording: calling audioCaptureService.startCapture")
            try await audioCaptureService.startCapture(outputURL: outputURL)
            logger.info("startRecording: startCapture returned successfully")
        } catch {
            // Detect TCC denial that slipped past the pre-flight (e.g. revoked mid-flow)
            let nsError = error as NSError
            let msg = error.localizedDescription
            if msg.contains("用户拒绝") || msg.contains("declined") || msg.contains("denied")
                || nsError.domain.contains("ScreenCapture") {
                errorMessage = "屏幕录制权限被拒绝。请在系统设置 → 隐私与安全性 → 屏幕录制 中允许 Meeting Copilot，然后重启应用。"
                errorAction = .openScreenRecordingSettings
            } else {
                errorMessage = msg
                errorAction = nil
            }
            statusText = L10n.error
        }
    }

    func stopRecording() async {
        guard isRecording else { return }

        statusText = L10n.stopping

        // Stop audio capture → main file URL; the final chunk is auto-fired via onChunkReady
        let audioURL = await audioCaptureService.stopCapture()

        // Update meeting metadata
        currentMeeting?.endDate = Date()
        currentMeeting?.audioFilePath = audioURL?.path

        if var meeting = currentMeeting {
            statusText = L10n.generatingSummary
            meeting.status = .summarizing
            try? notesFileManager.saveMeetingMetadata(meeting)

            logger.info("Awaiting streamed transcripts + summarization...")
            do {
                let summary = try await llmService.finishStreamingAndSummarize()
                logger.info("Summary: \(summary.title)")
                meeting.summary = summary
                meeting.status = .completed
                _ = try? notesFileManager.saveSummary(summary, for: meeting)
            } catch let error as LLMError where error == .noSpeechDetected {
                // No usable speech in the recording — show a clear placeholder instead of a hallucinated meeting.
                logger.warning("No speech detected — saving placeholder summary")
                let placeholder = MeetingSummary(
                    title: "(未检测到语音内容)",
                    attendees: [],
                    relatedParties: [],
                    keyPoints: [],
                    actionItems: [],
                    decisions: [],
                    detailedNotes: """
                    本次录音未检测到可识别的语音内容。

                    可能原因：
                    - 麦克风被静音或未授权
                    - 系统音频未播放任何内容
                    - 录音时长过短，没有完整的对话
                    - 实际未发言

                    请检查麦克风/屏幕录制权限后重新录制。
                    """,
                    rawResponse: nil,
                    generatedAt: Date()
                )
                meeting.summary = placeholder
                meeting.status = .completed
                _ = try? notesFileManager.saveSummary(placeholder, for: meeting)
            } catch {
                logger.error("LLM error: \(error.localizedDescription)")
                meeting.status = .failed
                errorMessage = error.localizedDescription
            }

            // Persist the raw transcript to its sidecar file and record the pointer,
            // so the 原文 view can show the full transcript later (lazy-loaded). Runs
            // for both the success and no-speech paths (both have a transcript — the
            // latter just the sentinel). The transcript deliberately does NOT go into
            // the .md body (that syncs to Feishu wiki). The final saveMeetingMetadata
            // below rewrites the .md with the `transcript:` pointer set.
            //
            // Both writes below land under the watched storage tree as `.md` files
            // (`<base>.transcript.md` + `<base>.md`), so MeetingListViewModel's file
            // watcher would otherwise fire one redundant full reload — and race the
            // cleanupOrphans pass that runs on every reload. Suppress it the same way
            // the backfill path does, via the shared WatcherSuppression gate. (The
            // earlier `.summarizing` save is deliberately NOT suppressed: that one
            // SHOULD reload so the sidebar shows this meeting's in-flight spinner.)
            WatcherSuppression.suppress()
            if let transcript = llmService.lastFullTranscript, !transcript.isEmpty {
                do {
                    let filename = try notesFileManager.saveRawTranscript(transcript, for: meeting)
                    meeting.transcriptFileName = filename
                    logger.info("Saved raw transcript sidecar: \(filename) (\(transcript.count) chars)")
                } catch {
                    logger.error("Failed to save raw transcript sidecar: \(error.localizedDescription)")
                }
            }

            try? notesFileManager.saveMeetingMetadata(meeting)
            currentMeeting = meeting
        }

        statusText = L10n.idle
        currentMeeting = nil
    }

    func dismissError() {
        errorMessage = nil
        errorAction = nil
    }

    /// Handle the error-action button. Opens the relevant Privacy & Security pane.
    func performErrorAction() {
        switch errorAction {
        case .openScreenRecordingSettings:
            permissionManager.openScreenRecordingSettings()
        case .openMicrophoneSettings:
            permissionManager.openMicrophoneSettings()
        case .none:
            break
        }
    }

    // MARK: - Private

    private func wireChunkPipeline() {
        // Each finalized chunk is forwarded to LLMService for background transcription.
        // The closure is invoked on a background queue from the audio handler.
        audioCaptureService.onChunkReady = { [weak self] url, index, isLast in
            guard let self else { return }
            logger.info("Chunk \(index) ready (isLast=\(isLast)) → submitting for transcription")
            self.llmService.submitChunk(url: url, index: index, isLast: isLast)
        }
    }

    private func loadLLMConfig() {
        llmService.configureProvider(LLMConfigurationStore.load())
    }
}
