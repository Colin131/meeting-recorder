import Foundation

@Observable
final class MeetingListViewModel {
    private(set) var meetings: [Meeting] = []
    private(set) var folders: [MeetingFolder] = []
    var selectedMeeting: Meeting?
    /// ID of the meeting currently being regenerated (if any).
    /// This is a separate source of truth from `meeting.status` so that the
    /// indicator survives navigation away and back.
    private(set) var regeneratingMeetingID: UUID?
    /// Last regeneration error message (auto-cleared on next regen attempt).
    /// Surfaced in the detail view so the user knows when re-summarization fails.
    var regenerateError: String?
    private let notesFileManager = NotesFileManager()
    let llmService = LLMService()
    /// Watches the storage directory for external .md edits (e.g. from a Claude agent
    /// or user editing in their text editor). Auto-reloads the meeting list on change.
    private var fileWatcher: MeetingFileWatcher?
    /// True after the first loadMeetings runs orphan cleanup. Subsequent reloads
    /// (triggered by FileWatcher / regenerate) skip cleanup because they can fire
    /// during an active recording — and the in-flight temp files would look like
    /// "failed orphans" to the cleanup heuristic.
    /// (Kept around historically — cleanup now runs on every reload because the
    /// 24h-age guard makes it safe; left in case we need to gate it again later.)
    private var hasPerformedStartupCleanup = false

    // MARK: - Computed

    /// Meetings not assigned to any folder, grouped by date
    func unfolderedMeetings(from list: [Meeting]) -> [Meeting] {
        list.filter { $0.folderID == nil }
    }

    /// Meetings in a specific folder
    func meetings(in folder: MeetingFolder, from list: [Meeting]) -> [Meeting] {
        list.filter { $0.folderID == folder.id }
    }

    // MARK: - Data Loading

    func loadMeetings() {
        // XCTest launches the real app as its host. Keep that host from scanning or
        // mutating the user's meeting library before the test bundle starts.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }

        // Run cleanup on every reload. Safe because the cleanup logic has its own
        // protection (24h-age guard for orphan temp files; only deletes chunks_X/
        // when a meeting's .md already exists). Running it on every reload means
        // .txt sidecars from a just-completed recording get swept up right away
        // instead of lingering until next app launch.
        notesFileManager.cleanupOrphans()
        _ = hasPerformedStartupCleanup  // silence "unused" warning; field kept for future

        var loaded = notesFileManager.loadAllMeetings()

        // Auto-recover meetings stuck in `.summarizing` on disk. This happens when
        // `MenuBarViewModel.stopRecording` writes the intermediate state then the app
        // crashes / is force-quit / loses network before the final save lands.
        // Without this, the sidebar shows an orange brain icon forever.
        for i in loaded.indices where loaded[i].status == .summarizing {
            loaded[i].status = (loaded[i].summary != nil) ? .completed : .failed
            try? notesFileManager.saveMeetingMetadata(loaded[i])
        }

        meetings = loaded
        folders = notesFileManager.loadFolders()
        loadLLMConfig()

        // If the currently-selected meeting still exists, refresh its in-memory copy
        // so the detail view shows the latest disk content (catches external edits).
        if let selectedID = selectedMeeting?.id,
           let fresh = loaded.first(where: { $0.id == selectedID }) {
            selectedMeeting = fresh
        }

        // Start file watcher on first load so we react to external edits afterward.
        startFileWatcherIfNeeded()
    }

    /// Set up the FSEvents watcher pointed at the meeting storage root.
    /// External edits to any .md file under there → loadMeetings() runs automatically.
    private func startFileWatcherIfNeeded() {
        guard fileWatcher == nil else { return }
        let path = Constants.defaultStorageDirectory.path
        // Make sure the directory exists or FSEvents can't watch it
        try? FileManager.default.createDirectory(at: Constants.defaultStorageDirectory,
                                                  withIntermediateDirectories: true)
        fileWatcher = MeetingFileWatcher(path: path) { [weak self] in
            guard let self else { return }
            // Suppress reload triggered by our own recent writes — from either this VM
            // (backfill/regenerate) or MenuBarViewModel finishing a recording. The gate
            // is process-global so both write paths can arm it. See WatcherSuppression.
            if WatcherSuppression.isActive { return }
            self.loadMeetings()
        }
    }

    /// Call before any write we initiate, so the watcher's debounced fire doesn't
    /// re-load state we already have in memory. Delegates to the shared gate so the
    /// new-recording path (MenuBarViewModel) suppresses through the same switch.
    private func suppressNextWatcherFire() {
        WatcherSuppression.suppress()
    }

    func selectMeeting(_ meeting: Meeting) {
        selectedMeeting = meeting
    }

    // MARK: - Meeting CRUD

    func updateMeeting(_ meeting: Meeting) {
        if let index = meetings.firstIndex(where: { $0.id == meeting.id }) {
            meetings[index] = meeting
            try? notesFileManager.saveMeetingMetadata(meeting)
            if let summary = meeting.summary {
                _ = try? notesFileManager.saveSummary(summary, for: meeting)
            }
            if selectedMeeting?.id == meeting.id {
                selectedMeeting = meeting
            }
        }
    }

    /// Re-run transcription + summarization on an existing meeting's audio file.
    /// Overwrites the previous summary on success. For audio-backed meetings we first
    /// backfill and persist the raw transcript, then summarize from that text; this
    /// keeps historical meetings from ending up with a new summary but no 原文.
    /// Sets the meeting status to `.summarizing` during processing so the UI shows a spinner.
    func regenerateSummary(for meeting: Meeting) async throws {
        guard let index = meetings.firstIndex(where: { $0.id == meeting.id }) else { return }
        loadLLMConfig()

        // Clear any prior error and track regen target — survives meeting-list navigation
        regenerateError = nil
        regeneratingMeetingID = meeting.id
        // Mark as summarizing so the sidebar status badge shows the orange brain icon
        meetings[index].status = .summarizing
        if selectedMeeting?.id == meeting.id {
            selectedMeeting = meetings[index]
        }

        defer { regeneratingMeetingID = nil }

        do {
            let summary: MeetingSummary
            if let audioPath = meeting.audioFilePath, FileManager.default.fileExists(atPath: audioPath) {
                let transcript = try await llmService.transcribeAudioFile(fileURL: URL(fileURLWithPath: audioPath))

                suppressNextWatcherFire()
                let filename = try notesFileManager.saveRawTranscript(transcript, for: meetings[index])
                meetings[index].transcriptFileName = filename
                meetings[index].transcriptText = transcript
                let dateDir = URL(fileURLWithPath: audioPath).deletingLastPathComponent()
                meetings[index].transcriptFilePath = dateDir.appendingPathComponent(filename).path
                try? notesFileManager.saveMeetingMetadata(meetings[index])

                summary = try await llmService.summarize(transcript: transcript)
            } else if let transcript = meeting.transcriptText ?? notesFileManager.loadRawTranscript(for: meeting),
                      !transcript.isEmpty {
                summary = try await llmService.summarize(transcript: transcript)
            } else {
                // No source material — restore previous status and bail
                meetings[index].status = meeting.status
                if selectedMeeting?.id == meeting.id {
                    selectedMeeting = meetings[index]
                }
                return
            }

            // Overwrite previous summary
            meetings[index].summary = summary
            meetings[index].status = .completed
            // The new summary covers the entire audio file via processLongAudio's
            // fresh chunking pass — any leftover chunks from the original failed
            // streaming flow are now obsolete. Wipe them so the "incomplete"
            // warning clears on next load.
            notesFileManager.discardLeftoverChunks(for: meetings[index])
            meetings[index].hasIncompleteTranscription = false
            try? notesFileManager.saveMeetingMetadata(meetings[index])
            _ = try? notesFileManager.saveSummary(summary, for: meetings[index])

            if selectedMeeting?.id == meeting.id {
                selectedMeeting = meetings[index]
            }
        } catch {
            // Restore previous summary/status so user isn't stuck in "summarizing"
            meetings[index].status = meeting.summary != nil ? .completed : .failed
            try? notesFileManager.saveMeetingMetadata(meetings[index])
            if selectedMeeting?.id == meeting.id {
                selectedMeeting = meetings[index]
            }
            // Surface the error to the UI (the call site uses `try?` and would otherwise swallow it)
            regenerateError = friendlyRegenerateErrorMessage(error)
            throw error
        }
    }

    /// Convert raw errors into a user-readable string with a hint about retries.
    private func friendlyRegenerateErrorMessage(_ error: Error) -> String {
        let nsError = error as NSError
        // Network-style failures get a clearer "请重试" message
        if let llmError = error as? LLMError {
            switch llmError {
            case .networkError:
                return "网络错误：上传转录请求失败。可能是 WiFi 不稳定或代理问题。请检查网络后重试。"
            case .rateLimited:
                return "API 频率限制。请稍等几分钟后重试。"
            case .invalidAPIKey:
                return "API Key 无效。请在设置中检查。"
            case .contextTooLong:
                return "音频太长，超出模型上下文。"
            case .invalidResponse:
                return "模型返回了无法解析的响应，请重试。"
            case .noSpeechDetected:
                return "音频中未检测到可识别的语音内容。"
            }
        }
        if nsError.domain == NSURLErrorDomain {
            return "网络错误（\(nsError.code)）：\(nsError.localizedDescription)。请检查网络后重试。"
        }
        return "重新生成失败：\(error.localizedDescription)"
    }

    /// Dismiss the regenerate error banner.
    func dismissRegenerateError() {
        regenerateError = nil
    }

    // MARK: - Transcript

    /// Lazily read a meeting's persisted raw transcript from its sidecar file.
    /// Returns `nil` when the meeting has no transcript pointer or the file is gone.
    /// Called when the user opens the 原文 view so the list load itself never reads
    /// potentially-large transcript files.
    func loadTranscript(for meeting: Meeting) -> String? {
        notesFileManager.loadRawTranscript(for: meeting)
    }

    /// Backfill a historical meeting's raw transcript: transcribe its existing audio,
    /// persist the result to the sidecar + record the `transcript:` pointer, update
    /// the in-memory meeting, and return the transcript text for immediate display.
    ///
    /// Used for meetings that have a `.m4a` but no persisted transcript (e.g. recorded
    /// before the sidecar existed). Throws if there's no audio file or transcription
    /// fails (e.g. `LLMError.noSpeechDetected`); the caller surfaces the error.
    @discardableResult
    func backfillTranscript(for meeting: Meeting) async throws -> String {
        loadLLMConfig()
        guard let audioPath = meeting.audioFilePath,
              FileManager.default.fileExists(atPath: audioPath) else {
            throw LLMError.invalidResponse
        }

        let transcript = try await llmService.transcribeAudioFile(fileURL: URL(fileURLWithPath: audioPath))

        // Suppress the file watcher's reload for our own upcoming .md writes. Arm it
        // here — immediately before the writes — NOT before `transcribeAudioFile`
        // above: transcription takes seconds to minutes, so the ~1.5s suppression
        // window would have long expired by the time the saves below actually touch
        // disk and trip an FSEvent, making suppression a no-op for backfill.
        suppressNextWatcherFire()

        // Persist sidecar + pointer. We resolve the in-memory copy by id (the passed
        // `meeting` may be a navigation-stale snapshot).
        let filename = try notesFileManager.saveRawTranscript(transcript, for: meeting)

        if let index = meetings.firstIndex(where: { $0.id == meeting.id }) {
            meetings[index].transcriptFileName = filename
            meetings[index].transcriptText = transcript
            // Recompute the resolved path so a later lazy-load (after navigation) works.
            let dateDir = URL(fileURLWithPath: audioPath).deletingLastPathComponent()
            meetings[index].transcriptFilePath = dateDir.appendingPathComponent(filename).path
            try? notesFileManager.saveMeetingMetadata(meetings[index])
            if selectedMeeting?.id == meeting.id {
                selectedMeeting = meetings[index]
            }
        } else {
            // Meeting not in the list (edge case) — still persist against the snapshot.
            var updated = meeting
            updated.transcriptFileName = filename
            try? notesFileManager.saveMeetingMetadata(updated)
        }

        return transcript
    }

    func deleteMeeting(_ meeting: Meeting) {
        notesFileManager.deleteMeetingFiles(meeting)
        if let audioPath = meeting.audioFilePath {
            try? FileManager.default.removeItem(atPath: audioPath)
        }

        meetings.removeAll { $0.id == meeting.id }
        if selectedMeeting?.id == meeting.id {
            selectedMeeting = nil
        }
    }

    // MARK: - Folder CRUD

    func createFolder(name: String) {
        let folder = MeetingFolder(name: name)
        folders.append(folder)
        notesFileManager.saveFolders(folders)
    }

    func renameFolder(_ folder: MeetingFolder, to name: String) {
        if let index = folders.firstIndex(where: { $0.id == folder.id }) {
            folders[index].name = name
            notesFileManager.saveFolders(folders)
        }
    }

    func deleteFolder(_ folder: MeetingFolder) {
        // Move all meetings in this folder back to unfoldered
        for i in meetings.indices where meetings[i].folderID == folder.id {
            meetings[i].folderID = nil
            try? notesFileManager.saveMeetingMetadata(meetings[i])
        }
        folders.removeAll { $0.id == folder.id }
        notesFileManager.saveFolders(folders)
    }

    // MARK: - Drag & Drop

    func moveMeeting(_ meetingID: UUID, toFolder folderID: UUID?) {
        if let index = meetings.firstIndex(where: { $0.id == meetingID }) {
            meetings[index].folderID = folderID
            try? notesFileManager.saveMeetingMetadata(meetings[index])
        }
    }

    // MARK: - Private

    private func loadLLMConfig() {
        llmService.configureProvider(LLMConfigurationStore.load())
    }
}
