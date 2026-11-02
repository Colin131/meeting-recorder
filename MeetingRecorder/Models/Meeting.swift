import Foundation

struct Meeting: Identifiable, Codable {
    let id: UUID
    let startDate: Date
    var endDate: Date?
    let appName: String
    let bundleIdentifier: String
    var audioFilePath: String?
    // Three transcript fields, three different persistence semantics:
    //
    //   field                | in .md frontmatter? | in .md body? | survives decode?
    //   ---------------------|---------------------|--------------|------------------
    //   transcriptText       | no                  | no           | no (lazy, transient)
    //   transcriptFileName   | yes (`transcript:`) | no           | yes (the pointer)
    //   transcriptFilePath   | no                  | no           | no (resolved each load)
    //
    // The body never carries the transcript (it syncs to Feishu wiki); only the
    // sidecar filename is persisted, and the full text + absolute path are rebuilt
    // on demand. Per-field detail below.
    /// The full raw transcript text. **Lazily loaded** — it is `nil` after decode
    /// (the list load must not read potentially-large transcript files) and only
    /// filled in on demand when the user opens the transcript view. Persisted to a
    /// sidecar `<base>.transcript.md` file, NOT inside the meeting `.md` body (the
    /// body syncs to Feishu wiki and would be bloated by the full transcript).
    var transcriptText: String?
    /// Filename of the sidecar transcript file (`<base>.transcript.md`), relative to
    /// the meeting `.md` directory. Mirrors the `audioFilePath`/`audio:` pointer design:
    /// the frontmatter stores just the filename and we resolve it against the .md's dir.
    /// This survives decode (unlike `transcriptText`) so metadata-only re-saves keep
    /// the pointer intact.
    var transcriptFileName: String?
    var summary: MeetingSummary?
    var status: MeetingStatus
    var folderID: UUID?
    /// Absolute path of the sidecar transcript file, resolved at decode time from
    /// `transcriptFileName` against the .md's directory. Transient — recomputed on
    /// every load, never encoded. Used by the lazy-load path to read the file.
    var transcriptFilePath: String?
    /// True iff there are leftover `chunks_<base>/chunk_*.m4a` files on disk —
    /// chunks whose transcription failed during the original streaming flow and
    /// were never recovered. The summary is missing the content of those chunks.
    /// Transient runtime state — recomputed on every load, never written to .md.
    var hasIncompleteTranscription: Bool = false

    enum MeetingStatus: String, Codable {
        case recording
        case transcribing
        case summarizing
        case completed
        case failed
    }

    /// Exclude transient runtime state (`transcriptFilePath`,
    /// `hasIncompleteTranscription`) from auto-synthesized Codable so legacy JSON
    /// migration still works (no key required on decode). `transcriptText` is the
    /// lazily-loaded full text; `transcriptFileName` is the persisted sidecar pointer.
    private enum CodingKeys: String, CodingKey {
        case id, startDate, endDate, appName, bundleIdentifier, audioFilePath,
             transcriptText, transcriptFileName, summary, status, folderID
    }

    var duration: TimeInterval? {
        guard let endDate else { return nil }
        return endDate.timeIntervalSince(startDate)
    }

    var formattedDuration: String {
        guard let duration else { return "录制中..." }
        let hours = Int(duration) / 3600
        let minutes = (Int(duration) % 3600) / 60
        let seconds = Int(duration) % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    var formattedDate: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: startDate)
    }

    init(appName: String, bundleIdentifier: String) {
        self.id = UUID()
        self.startDate = Date()
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.status = .recording
    }
}

struct MeetingFolder: Identifiable, Codable {
    let id: UUID
    var name: String

    init(name: String) {
        self.id = UUID()
        self.name = name
    }
}
