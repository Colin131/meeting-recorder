import Foundation

/// Single-source-of-truth markdown document format for meetings.
///
/// Layout:
///
///     ---
///     id: <UUID>
///     start: <ISO8601>
///     end: <ISO8601 or empty>
///     audio: <filename>
///     transcript: <filename or empty>
///     folder: <UUID or empty>
///     status: completed|failed|recording|transcribing|summarizing
///     generated: <ISO8601 or empty>
///     appName: <string>
///     ---
///
///     # <title>
///
///     ## 参会者
///     - attendee 1
///     - attendee 2
///
///     ## 相关方
///     - [company] name 1
///     - [organization] name 2
///
///     ## 会议详细记录
///     ### 一、xxx
///     content...
///
///     ## 要点摘要
///     - point 1
///     - point 2
///
///     ## 行动事项
///     - [ ] description @assignee (截止: dueDate)
///     - [x] completed item
///
///     ## 决策
///     - decision 1
///
/// The frontmatter holds *system* metadata an external agent shouldn't touch
/// (UUIDs, paths, timestamps). The body holds all user-facing content in plain
/// markdown — a Claude agent can freely edit titles, bullets, action items, etc.
/// The app re-parses on next load and reflects whatever the agent changed.
enum MeetingDocumentFormat {

    // MARK: - Encode

    /// Serialize a Meeting (with optional summary) into markdown text.
    static func encode(_ meeting: Meeting) -> String {
        var out = ""
        out += encodeFrontmatter(meeting)
        out += "\n"
        out += encodeBody(meeting)
        return out
    }

    private static func encodeFrontmatter(_ meeting: Meeting) -> String {
        var lines: [String] = ["---"]
        lines.append("id: \(meeting.id.uuidString)")
        lines.append("start: \(iso8601.string(from: meeting.startDate))")
        if let end = meeting.endDate {
            lines.append("end: \(iso8601.string(from: end))")
        } else {
            lines.append("end: ")
        }
        if let path = meeting.audioFilePath {
            // Store just the filename — directory is implicit from the .md location.
            lines.append("audio: \((path as NSString).lastPathComponent)")
        } else {
            lines.append("audio: ")
        }
        // Sidecar transcript pointer — mirrors the `audio:` design. The raw transcript
        // text lives in `<base>.transcript.md` next to this .md, NOT in this body
        // (body syncs to Feishu wiki; full transcript would bloat it). Empty when the
        // meeting has no persisted transcript yet (e.g. legacy meetings before backfill).
        if let transcriptName = meeting.transcriptFileName, !transcriptName.isEmpty {
            lines.append("transcript: \(transcriptName)")
        } else {
            lines.append("transcript: ")
        }
        lines.append("folder: \(meeting.folderID?.uuidString ?? "")")
        lines.append("status: \(meeting.status.rawValue)")
        if let gen = meeting.summary?.generatedAt {
            lines.append("generated: \(iso8601.string(from: gen))")
        } else {
            lines.append("generated: ")
        }
        lines.append("appName: \(meeting.appName)")
        lines.append("---")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func encodeBody(_ meeting: Meeting) -> String {
        guard let s = meeting.summary else {
            return "# \(meeting.appName) 会议\n\n_(无纪要内容)_\n"
        }

        // Preserve the user's exact markdown if it exists — this is what the user
        // (or an external agent) typed. Round-tripping verbatim is important so
        // edits don't get reflowed/normalized.
        if let raw = s.rawBody, !raw.isEmpty {
            // Make sure body ends with a single newline
            return raw.hasSuffix("\n") ? raw : raw + "\n"
        }

        // Fallback: build canonical markdown from the structured fields (used for
        // freshly-generated summaries from the LLM).
        var out = "# \(s.title)\n\n"

        if let attendees = s.attendees, !attendees.isEmpty {
            out += "## 参会者\n"
            for a in attendees { out += "- \(a)\n" }
            out += "\n"
        }

        if let parties = s.relatedParties, !parties.isEmpty {
            out += "## 相关方\n"
            for p in parties { out += "- [\(p.type)] \(p.name)\n" }
            out += "\n"
        }

        if let notes = s.detailedNotes, !notes.isEmpty {
            out += "## 会议详细记录\n"
            out += notes.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n"
        }

        if !s.keyPoints.isEmpty {
            out += "## 要点摘要\n"
            for p in s.keyPoints { out += "- \(p)\n" }
            out += "\n"
        }

        if !s.actionItems.isEmpty {
            out += "## 行动事项\n"
            for item in s.actionItems {
                var line = "- [ ] \(item.description)"
                if let assignee = item.assignee, !assignee.isEmpty {
                    line += " @\(assignee)"
                }
                if let due = item.dueDate, !due.isEmpty {
                    line += " (截止: \(due))"
                }
                out += line + "\n"
            }
            out += "\n"
        }

        if !s.decisions.isEmpty {
            out += "## 决策\n"
            for d in s.decisions { out += "- \(d)\n" }
            out += "\n"
        }

        return out
    }

    // MARK: - Decode

    /// Parse a markdown document back into a Meeting + MeetingSummary.
    /// Returns nil if frontmatter is missing or essential fields can't be parsed.
    static func decode(_ text: String, fallbackAudioDirectory: URL) -> Meeting? {
        let (frontmatter, body) = splitFrontmatter(text)
        guard !frontmatter.isEmpty else { return nil }
        guard let id = UUID(uuidString: frontmatter["id"] ?? "") else { return nil }
        guard let start = iso8601.date(from: frontmatter["start"] ?? "") else { return nil }

        let end = frontmatter["end"].flatMap { iso8601.date(from: $0) }
        let folder = frontmatter["folder"].flatMap { UUID(uuidString: $0) }
        let statusRaw = frontmatter["status"] ?? "completed"
        let status = Meeting.MeetingStatus(rawValue: statusRaw) ?? .completed
        let generated = frontmatter["generated"].flatMap { iso8601.date(from: $0) }
        let appName = frontmatter["appName"] ?? "Meeting"

        // Resolve audio file path relative to the .md location
        let audioPath: String?
        if let audioName = frontmatter["audio"], !audioName.isEmpty {
            audioPath = fallbackAudioDirectory.appendingPathComponent(audioName).path
        } else {
            audioPath = nil
        }

        // Resolve sidecar transcript pointer (filename → absolute path). We keep the
        // filename (transcriptFileName) so a metadata-only re-encode preserves the
        // pointer, and the path (transcriptFilePath) for the lazy-load reader. The
        // actual text is NOT read here — that happens on demand in the UI.
        let transcriptName: String?
        let transcriptPath: String?
        if let name = frontmatter["transcript"], !name.isEmpty {
            transcriptName = name
            transcriptPath = fallbackAudioDirectory.appendingPathComponent(name).path
        } else {
            transcriptName = nil
            transcriptPath = nil
        }

        let summary = decodeBody(body, generatedAt: generated)

        return Meeting(
            id: id,
            startDate: start,
            endDate: end,
            appName: appName,
            audioFilePath: audioPath,
            transcriptFileName: transcriptName,
            transcriptFilePath: transcriptPath,
            summary: summary,
            status: status,
            folderID: folder
        )
    }

    /// Decode just the body markdown into a MeetingSummary.
    private static func decodeBody(_ body: String, generatedAt: Date?) -> MeetingSummary? {
        let sections = splitSections(body)

        // Title: first H1 (`# title`) anywhere in body, before any H2.
        var title = ""
        for line in body.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") && !trimmed.hasPrefix("## ") {
                title = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                break
            }
            // Stop scanning once we hit the first H2 — no title found above it
            if trimmed.hasPrefix("## ") { break }
        }

        let attendees = sections["参会者"].map(parseBulletList)
        let parties = sections["相关方"].map(parseRelatedPartiesList)
        let notes = sections["会议详细记录"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyPoints = sections["要点摘要"].map(parseBulletList) ?? []
        let actionItems = sections["行动事项"].map(parseActionItems) ?? []
        let decisions = sections["决策"].map(parseBulletList) ?? []

        // If literally everything is empty, treat as no summary
        let hasContent = !title.isEmpty || (notes?.isEmpty == false)
            || !keyPoints.isEmpty || !actionItems.isEmpty
            || !decisions.isEmpty
            || !(attendees ?? []).isEmpty
            || !(parties ?? []).isEmpty
        guard hasContent else { return nil }

        return MeetingSummary(
            title: title.isEmpty ? "(无标题)" : title,
            attendees: attendees,
            relatedParties: parties,
            keyPoints: keyPoints,
            actionItems: actionItems,
            decisions: decisions,
            detailedNotes: notes,
            rawResponse: nil,
            generatedAt: generatedAt,
            rawBody: body.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    // MARK: - Frontmatter parsing

    /// Split `---\nKEY: VALUE\n---\nbody` into ([key:value], body).
    /// If no frontmatter found, returns empty dict + full text as body.
    private static func splitFrontmatter(_ text: String) -> ([String: String], String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else {
            return ([:], text)
        }

        var frontmatter: [String: String] = [:]
        var bodyStart = lines.count

        for i in 1..<lines.count {
            let line = lines[i]
            if line.trimmingCharacters(in: .whitespaces) == "---" {
                bodyStart = i + 1
                break
            }
            // Parse "key: value" — value may be empty
            if let colonIdx = line.firstIndex(of: ":") {
                let key = String(line[..<colonIdx]).trimmingCharacters(in: .whitespaces)
                let value = String(line[line.index(after: colonIdx)...])
                    .trimmingCharacters(in: .whitespaces)
                if !key.isEmpty {
                    frontmatter[key] = value
                }
            }
        }

        let body = lines[bodyStart...].joined(separator: "\n")
        return (frontmatter, body)
    }

    // MARK: - Body section parsing

    /// Split body markdown by H2 (`## SectionName`) headings.
    /// Returns map of section name → section body (excluding the heading line).
    /// Subsections (### ...) inside are kept as part of the section content.
    private static func splitSections(_ body: String) -> [String: String] {
        var sections: [String: String] = [:]
        var currentName: String?
        var currentBuf: [String] = []

        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("## ") && !trimmed.hasPrefix("### ") {
                // Flush previous section
                if let name = currentName {
                    sections[name] = currentBuf.joined(separator: "\n")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                currentName = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                currentBuf = []
            } else if currentName != nil {
                currentBuf.append(line)
            }
        }
        if let name = currentName {
            sections[name] = currentBuf.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return sections
    }

    private static func parseBulletList(_ section: String) -> [String] {
        var items: [String] = []
        for line in section.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("- ") {
                items.append(String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            } else if t.hasPrefix("* ") {
                items.append(String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            }
        }
        return items
    }

    private static func parseRelatedPartiesList(_ section: String) -> [MeetingSummary.RelatedParty] {
        var items: [MeetingSummary.RelatedParty] = []
        for raw in parseBulletList(section) {
            // Format: [type] name  — e.g. "[company] 德莎 (Tesa)"
            if raw.hasPrefix("["), let close = raw.firstIndex(of: "]") {
                let type = String(raw[raw.index(after: raw.startIndex)..<close])
                let name = String(raw[raw.index(after: close)...])
                    .trimmingCharacters(in: .whitespaces)
                items.append(.init(name: name, type: type))
            } else {
                // Plain name → default type
                items.append(.init(name: raw, type: "person"))
            }
        }
        return items
    }

    /// Parse `- [ ] desc @assignee (截止: date)` — assignee + due date are optional.
    private static func parseActionItems(_ section: String) -> [MeetingSummary.ActionItem] {
        var items: [MeetingSummary.ActionItem] = []
        for line in section.split(separator: "\n") {
            var t = line.trimmingCharacters(in: .whitespaces)
            // Strip leading "- [ ] " or "- [x] "
            if t.hasPrefix("- [ ] ") || t.hasPrefix("- [x] ") || t.hasPrefix("- [X] ") {
                t = String(t.dropFirst(6))
            } else if t.hasPrefix("- ") {
                t = String(t.dropFirst(2))
            } else {
                continue
            }

            // Extract due date "(截止: ...)" if present
            var dueDate: String?
            if let r = t.range(of: #"\(截止:\s*([^)]+)\)"#, options: .regularExpression) {
                let match = String(t[r])
                if let inner = match.range(of: #":\s*([^)]+)"#, options: .regularExpression) {
                    let v = String(match[inner]).dropFirst(1).trimmingCharacters(in: .whitespaces)
                    let trimmed = String(v).trimmingCharacters(in: CharacterSet(charactersIn: ":) "))
                    dueDate = trimmed.isEmpty ? nil : trimmed
                }
                t.removeSubrange(r)
            }

            // Extract assignee "@name" if present (everything from @ until whitespace or end)
            var assignee: String?
            if let r = t.range(of: #"@\S+"#, options: .regularExpression) {
                assignee = String(t[t.index(after: r.lowerBound)..<r.upperBound])
                t.removeSubrange(r)
            }

            let desc = t.trimmingCharacters(in: .whitespaces)
            guard !desc.isEmpty else { continue }
            items.append(.init(description: desc, assignee: assignee, dueDate: dueDate))
        }
        return items
    }

    // MARK: - Date formatting

    static let iso8601: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

// MARK: - Meeting init helper for decode

extension Meeting {
    /// Internal initializer used by the document decoder. Lets us reconstruct a meeting
    /// without going through the public `init(appName:bundleIdentifier:)` which sets
    /// id and dates to "now".
    init(id: UUID,
         startDate: Date,
         endDate: Date?,
         appName: String,
         audioFilePath: String?,
         transcriptFileName: String? = nil,
         transcriptFilePath: String? = nil,
         summary: MeetingSummary?,
         status: MeetingStatus,
         folderID: UUID?) {
        self.id = id
        self.startDate = startDate
        self.endDate = endDate
        self.appName = appName
        self.bundleIdentifier = "system"  // not persisted anymore
        self.audioFilePath = audioFilePath
        // transcriptText stays nil here — it is lazily loaded from the sidecar file
        // (transcriptFilePath) only when the user opens the transcript view, so the
        // list load never reads a potentially-large transcript into memory.
        self.transcriptText = nil
        self.transcriptFileName = transcriptFileName
        self.transcriptFilePath = transcriptFilePath
        self.summary = summary
        self.status = status
        self.folderID = folderID
    }
}
