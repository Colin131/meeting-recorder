import Foundation
import os.log

private let notesLogger = Logger(subsystem: "com.meetingrecorder", category: "Notes")

/// Persists meetings as a single .md file each (frontmatter + body).
/// No more separate .json metadata files — the .md is the single source of truth so
/// external agents can edit it freely and the changes flow back into the app.
final class NotesFileManager {
    private let baseDirectory: URL

    init(baseDirectory: URL = Constants.defaultStorageDirectory) {
        self.baseDirectory = baseDirectory
    }

    // MARK: - Save

    /// Write the entire meeting (metadata + summary) to its .md file.
    /// Overwrites any existing .md for this meeting. Returns the file URL.
    @discardableResult
    func saveMeeting(_ meeting: Meeting) throws -> URL {
        let url = try meetingFileURL(for: meeting, createDir: true)
        let text = MeetingDocumentFormat.encode(meeting)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Backwards-compatible shim — old call sites that wrote metadata + summary
    /// separately now both end up calling this single saveMeeting under the hood.
    func saveMeetingMetadata(_ meeting: Meeting) throws {
        try saveMeeting(meeting)
    }

    /// Backwards-compatible shim — saving a summary just rewrites the meeting's .md.
    @discardableResult
    func saveSummary(_ summary: MeetingSummary, for meeting: Meeting) throws -> URL {
        var withSummary = meeting
        withSummary.summary = summary
        return try saveMeeting(withSummary)
    }

    /// Save raw transcript to a sidecar .txt file (kept as plain debug artifact,
    /// not part of the meeting document).
    @discardableResult
    func saveTranscript(_ transcript: String, for meeting: Meeting) throws -> URL {
        let dateDir = AudioFileManager(baseDirectory: baseDirectory).dateDirectory(for: meeting.startDate)
        try FileManager.default.createDirectory(at: dateDir, withIntermediateDirectories: true)

        let prefix = filenamePrefix(for: meeting)
        let fileURL = dateDir.appendingPathComponent("\(prefix)-transcript.txt")
        try transcript.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }

    // MARK: - Raw transcript sidecar (the user-facing 原文)

    /// Filename of a meeting's raw-transcript sidecar (`<base>.transcript.md`).
    /// Lives next to the meeting `.md`; mirrors the `audio:` pointer convention.
    func transcriptFileName(for meeting: Meeting) -> String {
        "\(filenamePrefix(for: meeting)).transcript.md"
    }

    /// Persist the full raw transcript to its sidecar `<base>.transcript.md` file
    /// (next to the meeting `.md`) and return the filename to store as the
    /// `transcript:` frontmatter pointer.
    ///
    /// The transcript is deliberately written to a **separate file** rather than the
    /// `.md` body: the body syncs to the Feishu wiki and a full transcript would bloat
    /// that synced document. The caller is responsible for setting
    /// `meeting.transcriptFileName` to the returned value and re-saving the `.md` so
    /// the pointer is recorded.
    @discardableResult
    func saveRawTranscript(_ transcript: String, for meeting: Meeting) throws -> String {
        let dateDir = AudioFileManager(baseDirectory: baseDirectory).dateDirectory(for: meeting.startDate)
        try FileManager.default.createDirectory(at: dateDir, withIntermediateDirectories: true)

        let filename = transcriptFileName(for: meeting)
        let fileURL = dateDir.appendingPathComponent(filename)
        try transcript.write(to: fileURL, atomically: true, encoding: .utf8)
        return filename
    }

    /// Lazily read a meeting's persisted raw transcript from its sidecar file.
    /// Returns `nil` if the meeting has no transcript pointer or the file is missing.
    /// Called on demand (e.g. when the user opens the transcript view) so the list
    /// load never pages large transcript files into memory.
    func loadRawTranscript(for meeting: Meeting) -> String? {
        // Prefer the path resolved at decode time; fall back to recomputing from the
        // filename pointer if only that is set.
        let path: String?
        if let p = meeting.transcriptFilePath {
            path = p
        } else if let name = meeting.transcriptFileName, !name.isEmpty {
            let dateDir = AudioFileManager(baseDirectory: baseDirectory).dateDirectory(for: meeting.startDate)
            path = dateDir.appendingPathComponent(name).path
        } else {
            path = nil
        }
        guard let path else { return nil }
        return try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
    }

    // MARK: - Load

    /// Load all meetings from disk. Migrates any legacy .json + .md pairs into the
    /// new .md-only format on the way (the legacy .json is then deleted).
    ///
    /// Note: this function MUST NOT delete any audio temp files — it gets called
    /// repeatedly by the FileWatcher (whenever a .md changes), including DURING
    /// active recordings. Cleanup of orphan recordings is in `cleanupOrphans()`,
    /// which the view model calls only once at startup.
    func loadAllMeetings() -> [Meeting] {
        // Migrate any legacy JSONs in place (idempotent, no-op if nothing to migrate)
        migrateLegacyJSONIfNeeded()

        // Enumerate .md files (skipping system ones like folders.json's nonexistent .md)
        guard let enumerator = FileManager.default.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var meetings: [Meeting] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "md" else { continue }
            // Skip transcript / non-meeting markdown sidecars. `<base>.transcript.md`
            // (the raw-transcript sidecar) and the legacy `<base>-transcript.txt`/`.md`
            // debug artifact are NOT meetings — they have no frontmatter and would
            // otherwise be logged as "unparseable" on every load.
            let name = fileURL.deletingPathExtension().lastPathComponent
            if name.hasSuffix("-transcript") || name.hasSuffix(".transcript") { continue }

            guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            let audioDir = fileURL.deletingLastPathComponent()
            if var meeting = MeetingDocumentFormat.decode(text, fallbackAudioDirectory: audioDir) {
                // Detect leftover chunks from the original streaming flow that never
                // got transcribed — means the summary in this .md is incomplete.
                meeting.hasIncompleteTranscription = hasLeftoverChunks(forBase: name, in: audioDir)
                meetings.append(meeting)
            } else {
                notesLogger.warning("Skipping unparseable meeting file: \(fileURL.lastPathComponent)")
            }
        }

        return meetings.sorted { $0.startDate > $1.startDate }
    }

    /// True iff `chunks_<base>/` contains any `chunk_*.m4a` (mixed chunks waiting
    /// for transcription that never completed).
    private func hasLeftoverChunks(forBase base: String, in dir: URL) -> Bool {
        let chunksDir = dir.appendingPathComponent("chunks_\(base)")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: chunksDir.path) else {
            return false
        }
        return names.contains { $0.hasPrefix("chunk_") && $0.hasSuffix(".m4a") }
    }

    /// Delete the entire `chunks_<base>/` working directory for a meeting.
    /// Used after a successful regenerate to wipe obsolete failed-chunk leftovers
    /// so the "incomplete" warning clears on the next load.
    func discardLeftoverChunks(for meeting: Meeting) {
        guard let audioPath = meeting.audioFilePath else { return }
        let dateDir = URL(fileURLWithPath: audioPath).deletingLastPathComponent()
        let base = (audioPath as NSString).lastPathComponent.replacingOccurrences(of: ".m4a", with: "")
        let chunksDir = dateDir.appendingPathComponent("chunks_\(base)")
        try? FileManager.default.removeItem(at: chunksDir)
    }

    /// One-shot cleanup of leftover working files from previous-session recordings:
    /// - Empty `chunks_<base>/` dirs (chunks transcribed + deleted, dir orphaned)
    /// - `chunks_<base>/` dirs whose meeting has no .md AND no main .m4a (recording
    ///   failed before mixing — usually a permission denial mid-startup)
    /// - `<base>.system.m4a` / `<base>.mic.m4a` temp files for meetings with no .md
    ///   AND no main .m4a (same failure scenario)
    ///
    /// **Call this only at app startup**, never during a session. The FileWatcher
    /// fires loadAllMeetings whenever any .md changes, including the brief moment
    /// when a previous recording's summary lands while a new recording is in flight —
    /// running cleanup at that moment would delete the live recording's temp files
    /// (because they don't have a .md or final .m4a yet).
    ///
    /// As an extra safety net, files modified within the last 60s are skipped even
    /// here, in case the user starts a recording within seconds of app launch.
    func cleanupOrphans() {
        cleanupEmptyChunkDirs()
    }

    private func cleanupEmptyChunkDirs() {
        guard let dateDirs = try? FileManager.default.contentsOfDirectory(
            at: baseDirectory, includingPropertiesForKeys: nil
        ) else { return }

        var removedDirs = 0
        var removedTemps = 0

        for dateDir in dateDirs {
            guard (try? dateDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let contents = try? FileManager.default.contentsOfDirectory(
                    at: dateDir, includingPropertiesForKeys: nil
                  ) else { continue }

            // Build a set of "successful" base names — meetings that have a .md file.
            // Anything tied to one of these names is real and we don't touch it.
            let successfulBases = Set(contents.compactMap { url -> String? in
                guard url.pathExtension == "md" else { return nil }
                let stem = url.deletingPathExtension().lastPathComponent
                if stem.hasSuffix("-transcript") || stem.hasSuffix(".transcript") { return nil }
                return stem
            })

            for entry in contents {
                let name = entry.lastPathComponent

                // chunks_<base>/ dirs — extra logic because we now persist
                // chunk_N.txt sidecars there for crash recovery. After a successful
                // recording those .txt files are redundant (transcripts already in
                // the .md) and they'd otherwise prevent the "empty dir" check.
                if name.hasPrefix("chunks_") {
                    let baseName = String(name.dropFirst("chunks_".count))
                    guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                          let inside = try? FileManager.default.contentsOfDirectory(atPath: entry.path)
                    else { continue }

                    if inside.isEmpty {
                        try? FileManager.default.removeItem(at: entry)
                        removedDirs += 1
                        continue
                    }

                    // Only .txt sidecars left AND the meeting has a .md → sidecars
                    // are redundant, drop the whole dir.
                    let allTxt = inside.allSatisfy { $0.hasSuffix(".txt") }
                    if allTxt && successfulBases.contains(baseName) {
                        try? FileManager.default.removeItem(at: entry)
                        removedDirs += 1
                        continue
                    }

                    // Non-empty, no .md, no main .m4a, AND older than 24h →
                    // long-abandoned orphan from a previous session. Safe to delete.
                    if !successfulBases.contains(baseName)
                        && !mainAudioExists(in: dateDir, base: baseName)
                        && isOlderThan24Hours(entry) {
                        try? FileManager.default.removeItem(at: entry)
                        removedDirs += 1
                    }
                    continue
                }

                // Orphan temp files from failed recordings: <base>.system.m4a / <base>.mic.m4a
                // with no corresponding .md and no final mixed .m4a, AND older than 24h
                if name.hasSuffix(".system.m4a") || name.hasSuffix(".mic.m4a") {
                    let suffix = name.hasSuffix(".system.m4a") ? ".system.m4a" : ".mic.m4a"
                    let baseName = String(name.dropLast(suffix.count))
                    if !successfulBases.contains(baseName)
                        && !mainAudioExists(in: dateDir, base: baseName)
                        && isOlderThan24Hours(entry) {
                        try? FileManager.default.removeItem(at: entry)
                        removedTemps += 1
                    }
                }
            }
        }

        if removedDirs > 0 || removedTemps > 0 {
            notesLogger.info("Cleanup: removed \(removedDirs) chunks_ dirs, \(removedTemps) orphan temp files")
        }
    }

    /// Conservative age check — only delete orphan temp files / dirs that haven't
    /// been touched in 24+ hours. Avoids any chance of nuking a live recording, a
    /// just-failed recording the user might want to retry, or a regenerate-in-flight.
    /// For chunks_<base>/ dirs we look at the most recent file inside; AVAssetWriter
    /// creates files at chunk start and keeps writing to them, but the dir's mtime
    /// only updates on file create.
    private func isOlderThan24Hours(_ url: URL) -> Bool {
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let mtimeURL: URL
        if isDir,
           let contents = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey]),
           let mostRecent = contents.max(by: { lhs, rhs in
               let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
               let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
               return l < r
           }) {
            mtimeURL = mostRecent
        } else {
            mtimeURL = url
        }
        guard let mtime = (try? mtimeURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) else {
            // Can't read mtime → don't delete (err on the side of keeping data)
            return false
        }
        return Date().timeIntervalSince(mtime) > 86_400  // 24 hours
    }

    /// Whether `<base>.m4a` (the final mixed recording) exists in the given dir.
    /// Used to distinguish "recording succeeded but somehow lost its .md" (keep files)
    /// from "recording failed entirely" (safe to clean).
    private func mainAudioExists(in dir: URL, base: String) -> Bool {
        let url = dir.appendingPathComponent("\(base).m4a")
        return FileManager.default.fileExists(atPath: url.path)
    }

    // MARK: - Delete

    /// Delete all files for a meeting (.md + audio + chunks dir + sidecar transcript).
    func deleteMeetingFiles(_ meeting: Meeting) {
        let dateDir = AudioFileManager(baseDirectory: baseDirectory).dateDirectory(for: meeting.startDate)
        let prefix = filenamePrefix(for: meeting)

        // Remove anything that starts with this meeting's prefix
        if let contents = try? FileManager.default.contentsOfDirectory(at: dateDir, includingPropertiesForKeys: nil) {
            for file in contents where file.lastPathComponent.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: file)
            }
            // Also clean the chunks_<prefix> directory if present
            let chunksDir = dateDir.appendingPathComponent("chunks_\(prefix)")
            try? FileManager.default.removeItem(at: chunksDir)
        }
    }

    // MARK: - Folders (kept as JSON — system config, not user content)

    func loadFolders() -> [MeetingFolder] {
        let url = baseDirectory.appendingPathComponent("folders.json")
        guard let data = try? Data(contentsOf: url),
              let folders = try? JSONDecoder().decode([MeetingFolder].self, from: data) else {
            return []
        }
        return folders
    }

    func saveFolders(_ folders: [MeetingFolder]) {
        let url = baseDirectory.appendingPathComponent("folders.json")
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(folders) {
            try? data.write(to: url)
        }
    }

    // MARK: - Migration

    /// Walk the storage tree and convert any legacy `meeting-*.json` files (the old
    /// metadata format) into the new combined .md. Once converted, the .json is deleted.
    /// Run once per `loadAllMeetings()` — cheap if no legacy files exist.
    private func migrateLegacyJSONIfNeeded() {
        guard let enumerator = FileManager.default.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }

        var migratedCount = 0
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "json" else { continue }
            // Skip the folders config — it stays JSON
            if fileURL.lastPathComponent == "folders.json" { continue }

            guard let data = try? Data(contentsOf: fileURL),
                  let legacyMeeting = try? JSONDecoder().decode(LegacyMeeting.self, from: data) else {
                continue
            }

            // Reconstruct a Meeting from the legacy struct
            let meeting = legacyMeeting.toMeeting()

            // Write new .md (overwriting the old .md if it exists — the encode includes
            // the body so we don't lose any pretty-printed content)
            do {
                try saveMeeting(meeting)
                try? FileManager.default.removeItem(at: fileURL)
                migratedCount += 1
            } catch {
                notesLogger.error("Migration failed for \(fileURL.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if migratedCount > 0 {
            notesLogger.info("Migrated \(migratedCount) legacy .json meeting files to .md")
        }
    }

    // MARK: - Filenames

    /// Filename prefix shared by all files belonging to a meeting (audio, md, transcript).
    /// e.g. "meeting-meeting-110228".
    private func filenamePrefix(for meeting: Meeting) -> String {
        let timestamp = Self.timeFormatter.string(from: meeting.startDate)
        return "\(meeting.appName.lowercased())-meeting-\(timestamp)"
    }

    /// Compute the .md file URL for a meeting (creates date directory if requested).
    private func meetingFileURL(for meeting: Meeting, createDir: Bool) throws -> URL {
        let dateDir = AudioFileManager(baseDirectory: baseDirectory).dateDirectory(for: meeting.startDate)
        if createDir {
            try FileManager.default.createDirectory(at: dateDir, withIntermediateDirectories: true)
        }
        return dateDir.appendingPathComponent("\(filenamePrefix(for: meeting)).md")
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HHmmss"
        return f
    }()
}

// MARK: - Legacy JSON shape (for one-shot migration)

/// Mirrors the OLD on-disk shape so we can decode legacy JSONs without polluting
/// the modern Meeting struct's Codable. After migration the .json is deleted.
private struct LegacyMeeting: Codable {
    let id: UUID
    let startDate: Date
    var endDate: Date?
    let appName: String
    let bundleIdentifier: String?
    var audioFilePath: String?
    var transcriptText: String?
    var summary: MeetingSummary?
    var status: Meeting.MeetingStatus
    var folderID: UUID?

    func toMeeting() -> Meeting {
        Meeting(
            id: id,
            startDate: startDate,
            endDate: endDate,
            appName: appName,
            audioFilePath: audioFilePath,
            summary: summary,
            status: status,
            folderID: folderID
        )
    }
}
