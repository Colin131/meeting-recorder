import SwiftUI
import AVFoundation

struct MeetingSummaryView: View {
    @State private var meeting: Meeting
    var onSave: ((Meeting) -> Void)?
    var onRegenerate: (() -> Void)?
    /// Optional reference to the LLM service so the view can show progress while
    /// the user re-generates the summary from audio.
    var llmService: LLMService?
    /// ID of the meeting currently being regenerated. Lives in the parent view model
    /// so the indicator survives sidebar navigation away & back.
    var regeneratingMeetingID: UUID?
    /// Error message from the last regenerate attempt (if any).
    var regenerateError: String?
    /// Closure to dismiss the error banner.
    var onDismissError: (() -> Void)?
    /// Lazily fetch the meeting's persisted raw transcript (read from the sidecar
    /// file only when the user opens the 原文 view). Returns nil when none is stored.
    var onLoadTranscript: (() -> String?)?
    /// Backfill a historical meeting's transcript by re-transcribing its audio, then
    /// return the transcript text. Throws on failure (e.g. no speech detected).
    var onBackfillTranscript: (() async throws -> String)?

    @Environment(\.openWindow) private var openWindow
    @State private var showingTranscript = false
    @State private var showCopiedToast = false
    @State private var isEditing = false
    /// Buffer for the raw markdown body while the user is editing — mirrors the .md
    /// body directly so saves are byte-faithful.
    @State private var editedRawBody = ""
    @State private var audioPlayer: AVAudioPlayer?
    @State private var isPlaying = false
    @State private var hoveredToolbarControl: ToolbarControl?

    private enum ToolbarControl: Hashable {
        case playback
        case revealAudio
        case edit
        case externalEditor
        case copy
        case export
        case transcript
        case regenerate
        case settings
    }

    init(meeting: Meeting,
         onSave: ((Meeting) -> Void)? = nil,
         onRegenerate: (() -> Void)? = nil,
         llmService: LLMService? = nil,
         regeneratingMeetingID: UUID? = nil,
         regenerateError: String? = nil,
         onDismissError: (() -> Void)? = nil,
         onLoadTranscript: (() -> String?)? = nil,
         onBackfillTranscript: (() async throws -> String)? = nil) {
        self._meeting = State(initialValue: meeting)
        self.onSave = onSave
        self.onRegenerate = onRegenerate
        self.llmService = llmService
        self.regeneratingMeetingID = regeneratingMeetingID
        self.regenerateError = regenerateError
        self.onDismissError = onDismissError
        self.onLoadTranscript = onLoadTranscript
        self.onBackfillTranscript = onBackfillTranscript
    }

    /// True iff this meeting is the one being regenerated right now.
    /// Reads from the parent VM rather than `meeting.status` so navigation
    /// away and back doesn't drop the indicator.
    private var isRegenerating: Bool {
        regeneratingMeetingID == meeting.id
    }

    /// Concise local date+time format for the summary generation timestamp.
    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Header
                headerSection

                // Regeneration progress banner
                if isRegenerating {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("正在重新生成纪要")
                                .font(.subheadline.bold())
                            if let status = llmService?.processingStatus, !status.isEmpty {
                                Text(status)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(.orange.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(.orange.opacity(0.3), lineWidth: 1)
                    )
                }

                // Regeneration error banner — surfaces failures that the call site's `try?` would otherwise swallow.
                if let regenerateError, !isRegenerating {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("重新生成失败")
                                .font(.subheadline.bold())
                            Text(regenerateError)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 8) {
                                if let onRegenerate {
                                    Button("再试一次", action: onRegenerate)
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                }
                                if let onDismissError {
                                    Button("关闭", action: onDismissError)
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                }
                            }
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(.red.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(.red.opacity(0.3), lineWidth: 1)
                    )
                }

                // Incomplete-transcription warning — surfaces meetings whose original
                // streaming flow had chunks fail and never get retried. The .md is
                // missing some content; one click rebuilds it from the full audio.
                if meeting.hasIncompleteTranscription && !isRegenerating {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("纪要可能不完整")
                                .font(.subheadline.bold())
                            Text("录制时部分音频段未能成功转录上传。完整音频已保存（见下方播放按钮），但当前纪要缺少这些段落的内容。点击下方按钮可基于完整音频重新生成。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let onRegenerate {
                                Button(action: onRegenerate) {
                                    Label("重新生成完整纪要", systemImage: "arrow.clockwise")
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .padding(.top, 2)
                            }
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(.orange.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(.orange.opacity(0.35), lineWidth: 1)
                    )
                }

                if let summary = meeting.summary {
                    // Render the meeting body as a single continuous markdown document —
                    // mirrors what the .md file looks like on disk so external agent
                    // edits and in-app view stay in lockstep.
                    if isEditing {
                        TextEditor(text: $editedRawBody)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 400)
                            .scrollContentBackground(.hidden)
                            .padding(8)
                            .background(.quaternary.opacity(0.3))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    } else if let raw = summary.rawBody, !raw.isEmpty {
                        // Strip the leading H1 — the title is already shown in the header
                        // section above. Avoids the same line appearing twice.
                        MarkdownText(markdown: stripLeadingTitle(raw))
                            .textSelection(.enabled)
                    } else {
                        // Old summaries without rawBody fall back to the canonical re-encoding
                        Text("(无内容)")
                            .foregroundStyle(.secondary)
                    }
                } else if meeting.status == .failed {
                    VStack(spacing: 16) {
                        ContentUnavailableView(
                            L10n.generationFailed,
                            systemImage: "exclamationmark.triangle",
                            description: Text(L10n.tryRegenerate)
                        )
                        if let onRegenerate {
                            Button(action: onRegenerate) {
                                Label(L10n.regenerateSummary, systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                } else if meeting.status == .summarizing || meeting.status == .transcribing {
                    HStack {
                        ProgressView()
                        Text(L10n.processing)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 40)
                }
            }
            .padding(24)
            .textSelection(.enabled)
        }
        .overlay(alignment: .topTrailing) {
            if let control = hoveredToolbarControl {
                Text(toolbarHelpText(for: control))
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(.separator.opacity(0.65), lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(0.14), radius: 5, y: 2)
                    .padding(.top, 8)
                    .padding(.trailing, 12)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: hoveredToolbarControl)
        .toolbar {
            ToolbarItemGroup {
                if let audioPath = meeting.audioFilePath,
                   FileManager.default.fileExists(atPath: audioPath) {
                    Button(action: { toggleAudioPlayback(path: audioPath) }) {
                        Label(isPlaying ? L10n.stopAudio : L10n.playAudio, systemImage: isPlaying ? "stop.fill" : "play.fill")
                    }
                    .help(isPlaying ? L10n.stopAudio : L10n.playAudio)
                    .onHover { updateToolbarHover(.playback, isHovering: $0) }

                    Button(action: { revealAudioInFinder(path: audioPath) }) {
                        Label(L10n.audioFile, systemImage: "folder")
                    }
                    .help("在 Finder 中显示录音文件")
                    .onHover { updateToolbarHover(.revealAudio, isHovering: $0) }
                }

                Button(action: toggleEditing) {
                    Label(isEditing ? L10n.save : L10n.edit, systemImage: isEditing ? "checkmark" : "pencil")
                }
                .help(isEditing ? "保存当前纪要修改" : "编辑会议纪要")
                .onHover { updateToolbarHover(.edit, isHovering: $0) }

                // Open in external markdown editor (Cursor, VSCode, etc) — gives the
                // user a full editor when the inline TextEditor isn't enough.
                Button(action: openInExternalEditor) {
                    Label("外部编辑器", systemImage: "arrow.up.right.square")
                }
                .help("在系统默认 Markdown 编辑器中打开 .md 文件")
                .onHover { updateToolbarHover(.externalEditor, isHovering: $0) }

                Button(action: copyToClipboard) {
                    Label(showCopiedToast ? L10n.copied : L10n.copyAll, systemImage: showCopiedToast ? "checkmark" : "doc.on.doc")
                }
                .help("复制完整会议纪要 Markdown")
                .onHover { updateToolbarHover(.copy, isHovering: $0) }

                Button(action: exportMarkdown) {
                    Label(L10n.export, systemImage: "square.and.arrow.up")
                }
                .help("导出会议纪要 Markdown 文件")
                .onHover { updateToolbarHover(.export, isHovering: $0) }

                Button(action: { showingTranscript.toggle() }) {
                    Label(L10n.transcript, systemImage: "text.alignleft")
                }
                .help("查看转录原文")
                .onHover { updateToolbarHover(.transcript, isHovering: $0) }

                if let onRegenerate {
                    Button(action: onRegenerate) {
                        if isRegenerating {
                            // Use a spinner so the user can clearly see the action is in flight
                            ProgressView().controlSize(.small)
                        } else {
                            Label(L10n.regenerate, systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isRegenerating)
                    .help(isRegenerating ? "正在重新生成…" : L10n.regenerate)
                    .onHover { updateToolbarHover(.regenerate, isHovering: $0) }
                }

                Button(action: openSettingsWindow) {
                    Label(L10n.settings, systemImage: "gear")
                }
                .help(L10n.settings)
                .onHover { updateToolbarHover(.settings, isHovering: $0) }
            }
        }
        .sheet(isPresented: $showingTranscript) {
            TranscriptSheet(
                preloadedTranscript: meeting.transcriptText,
                hasStoredTranscript: meeting.transcriptFileName?.isEmpty == false,
                transcriptFilePath: meeting.transcriptFilePath,
                hasAudio: {
                    guard let path = meeting.audioFilePath else { return false }
                    return FileManager.default.fileExists(atPath: path)
                }(),
                llmService: llmService,
                onLoadTranscript: onLoadTranscript,
                onBackfillTranscript: onBackfillTranscript,
                onTranscriptLoaded: { text in
                    // Cache into the in-memory meeting so reopening the sheet is instant.
                    meeting.transcriptText = text
                }
            )
        }
        .id(meeting.id)
    }

    // MARK: - Header

    @ViewBuilder
    private var headerSection: some View {
        HStack {
            VStack(alignment: .leading) {
                // Title is part of the markdown body (`# Title`) and editable there;
                // here we just display the parsed title for context.
                Text(meeting.summary?.title ?? "\(meeting.appName) \(L10n.meeting)")
                    .font(.title)
                    .bold()

                HStack {
                    Label(meeting.formattedDate, systemImage: "calendar")
                    if let _ = meeting.formattedDuration as String? {
                        Label(meeting.formattedDuration, systemImage: "clock")
                    }
                    Label(meeting.appName, systemImage: "video")
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)

                // Summary generation timestamp — helps tell whether the displayed
                // summary is the original or a regenerated version.
                if let generatedAt = meeting.summary?.generatedAt {
                    Label("纪要生成于 \(Self.timestampFormatter.string(from: generatedAt))",
                          systemImage: "sparkles")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()
        }
    }

    // MARK: - Helpers

    private func partyIcon(_ type: String) -> String {
        switch type {
        case "person": return "person"
        case "company": return "building.2"
        case "organization": return "person.3"
        default: return "tag"
        }
    }

    private func partyColor(_ type: String) -> Color {
        switch type {
        case "person": return .blue
        case "company": return .orange
        case "organization": return .purple
        default: return .gray
        }
    }

    private func toggleEditing() {
        if isEditing {
            // Save: update meeting's rawBody from the editor buffer, persist via parent
            meeting.summary?.rawBody = editedRawBody
            onSave?(meeting)
        } else {
            // Begin edit: snapshot current rawBody into the editor buffer
            editedRawBody = meeting.summary?.rawBody ?? ""
        }
        isEditing.toggle()
    }

    /// Drop the first `# Title` line (and any blank lines that follow it) from
    /// the markdown body. Keeps everything else exactly as-is. The title still
    /// shows in the header section, so this prevents it being shown twice.
    private func stripLeadingTitle(_ body: String) -> String {
        var lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // Skip leading blank lines, then drop the first `# ...` if present
        var i = 0
        while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
            i += 1
        }
        if i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") && !trimmed.hasPrefix("## ") {
                lines.remove(at: i)
                // Eat one trailing blank so we don't leave a big gap at the top
                if i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    lines.remove(at: i)
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Open the .md file in the user's default markdown editor (Cursor, VSCode, etc).
    /// Useful for power users who want full editor features instead of the inline TextEditor.
    private func openInExternalEditor() {
        guard let audioPath = meeting.audioFilePath else { return }
        // The .md sits next to the audio file with the same name stem
        let audioURL = URL(fileURLWithPath: audioPath)
        let mdURL = audioURL.deletingPathExtension().appendingPathExtension("md")
        if FileManager.default.fileExists(atPath: mdURL.path) {
            NSWorkspace.shared.open(mdURL)
        }
    }

    private func revealAudioInFinder(path: String) {
        NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
    }

    private func updateToolbarHover(_ control: ToolbarControl, isHovering: Bool) {
        if isHovering {
            hoveredToolbarControl = control
        } else if hoveredToolbarControl == control {
            hoveredToolbarControl = nil
        }
    }

    private func toolbarHelpText(for control: ToolbarControl) -> String {
        switch control {
        case .playback:
            return isPlaying ? "停止播放会议录音" : "播放会议录音"
        case .revealAudio:
            return "在 Finder 中显示录音文件"
        case .edit:
            return isEditing ? "保存当前纪要修改" : "编辑会议纪要"
        case .externalEditor:
            return "在系统默认 Markdown 编辑器中打开"
        case .copy:
            return "复制完整会议纪要"
        case .export:
            return "导出会议纪要 Markdown 文件"
        case .transcript:
            return "查看会议转录原文"
        case .regenerate:
            return isRegenerating ? "正在重新生成会议纪要" : "重新生成会议纪要"
        case .settings:
            return "打开应用设置"
        }
    }

    private func toggleAudioPlayback(path: String) {
        if isPlaying {
            audioPlayer?.stop()
            audioPlayer = nil
            isPlaying = false
        } else {
            do {
                audioPlayer = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
                audioPlayer?.play()
                isPlaying = true
                Task {
                    while let player = audioPlayer, player.isPlaying {
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                    await MainActor.run {
                        isPlaying = false
                    }
                }
            } catch {
                // Playback failed
            }
        }
    }

    private func exportMarkdown() {
        guard let markdown = fullMarkdownForCopy else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(meeting.summary?.title ?? L10n.meeting).md"
        panel.begin { response in
            if response == .OK, let url = panel.url {
                try? markdown.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    private func openSettingsWindow() {
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func copyToClipboard() {
        guard let markdown = fullMarkdownForCopy else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)

        showCopiedToast = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            showCopiedToast = false
        }
    }

    private var fullMarkdownForCopy: String? {
        if isEditing {
            return editedRawBody
        }
        return meeting.summary?.markdownForCopy()
    }
}

struct SummarySection<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.headline)

            content
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Simple flow layout for tags
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = layout(proposal: proposal, subviews: subviews)
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = layout(proposal: proposal, subviews: subviews)
        for (index, position) in result.positions.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y),
                                   proposal: .unspecified)
        }
    }

    private func layout(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, positions: [CGPoint]) {
        let maxWidth = proposal.width ?? .infinity
        var positions: [CGPoint] = []
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var maxHeight: CGFloat = 0
        var totalHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > maxWidth, currentX > 0 {
                currentX = 0
                currentY += maxHeight + spacing
                maxHeight = 0
            }
            positions.append(CGPoint(x: currentX, y: currentY))
            currentX += size.width + spacing
            maxHeight = max(maxHeight, size.height)
            totalHeight = currentY + maxHeight
        }

        return (CGSize(width: maxWidth, height: totalHeight), positions)
    }
}

/// Lightweight Markdown renderer that handles headers (#, ##, ###), bullet lists,
/// and inline formatting (**bold**, *italic*, `code`). Block-level structure is
/// parsed manually; inline syntax is delegated to `AttributedString(markdown:)`.
struct MarkdownText: View {
    let markdown: String

    private enum Block {
        case h1(String), h2(String), h3(String)
        case bullet(text: String, indent: Int)
        case checkbox(text: String, checked: Bool, indent: Int)
        case paragraph(String)
        case spacer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(parseBlocks(markdown).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(for block: Block) -> some View {
        switch block {
        case .h1(let text):
            inlineMarkdown(text)
                .font(.title).bold()
                .padding(.top, 14)
                .padding(.bottom, 4)
        case .h2(let text):
            inlineMarkdown(text)
                .font(.title2).bold()
                .padding(.top, 10)
                .padding(.bottom, 2)
        case .h3(let text):
            inlineMarkdown(text)
                .font(.title3).bold()
                .padding(.top, 6)
        case .bullet(let text, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•")
                    .foregroundStyle(.secondary)
                inlineMarkdown(text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(indent) * 16)
        case .checkbox(let text, let checked, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .foregroundStyle(checked ? Color.accentColor : .secondary)
                inlineMarkdown(text)
                    .strikethrough(checked, color: .secondary)
                    .foregroundStyle(checked ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(indent) * 16)
        case .paragraph(let text):
            inlineMarkdown(text)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .spacer:
            Color.clear.frame(height: 4)
        }
    }

    private func inlineMarkdown(_ text: String) -> Text {
        let opts = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let attr = try? AttributedString(markdown: text, options: opts) {
            return Text(attr)
        }
        return Text(text)
    }

    private func parseBlocks(_ markdown: String) -> [Block] {
        var blocks: [Block] = []
        let lines = markdown.components(separatedBy: "\n")
        for line in lines {
            // Count leading spaces (for nested bullets) before trimming
            let leadingSpaces = line.prefix { $0 == " " || $0 == "\t" }.count
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                blocks.append(.spacer)
                continue
            }

            if trimmed.hasPrefix("### ") {
                blocks.append(.h3(String(trimmed.dropFirst(4))))
            } else if trimmed.hasPrefix("## ") {
                blocks.append(.h2(String(trimmed.dropFirst(3))))
            } else if trimmed.hasPrefix("# ") {
                blocks.append(.h1(String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
                let checked = !trimmed.hasPrefix("- [ ] ")
                let indent = min(leadingSpaces / 2, 4)
                blocks.append(.checkbox(text: String(trimmed.dropFirst(6)), checked: checked, indent: indent))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let indent = min(leadingSpaces / 2, 4)
                blocks.append(.bullet(text: String(trimmed.dropFirst(2)), indent: indent))
            } else if let match = trimmed.range(of: #"^\d+\.\s"#, options: .regularExpression) {
                // Numbered list item — render as bullet for simplicity
                let body = String(trimmed[match.upperBound...])
                let indent = min(leadingSpaces / 2, 4)
                blocks.append(.bullet(text: body, indent: indent))
            } else {
                blocks.append(.paragraph(trimmed))
            }
        }
        return blocks
    }
}

/// The 原文 (raw transcript) sheet. Owns the full lifecycle:
/// - lazy-loads the persisted transcript from its sidecar on first open,
/// - cleans `[NO_SPEECH]` / noise sentinels for display,
/// - offers a "生成转录" backfill button for historical meetings that have audio
///   but no saved transcript, with loading + error states.
struct TranscriptSheet: View {
    /// Transcript already cached in memory (from a prior open), if any.
    let preloadedTranscript: String?
    /// Whether the meeting has a `transcript:` pointer (so a sidecar exists to read).
    let hasStoredTranscript: Bool
    /// Absolute path to the persisted transcript sidecar (`<base>.transcript.md`).
    let transcriptFilePath: String?
    /// Whether the meeting has a playable audio file (gates the backfill button).
    let hasAudio: Bool
    /// Optional LLM service — used only to surface progress text during backfill.
    var llmService: LLMService?
    /// Lazily read the persisted transcript from disk.
    var onLoadTranscript: (() -> String?)?
    /// Backfill the transcript by re-transcribing the audio; returns the new text.
    var onBackfillTranscript: (() async throws -> String)?
    /// Called when a transcript becomes available so the parent can cache it.
    var onTranscriptLoaded: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss

    /// Raw transcript currently held by the sheet (pre-sanitization).
    @State private var rawTranscript: String?
    @State private var didAttemptLoad = false
    @State private var isBackfilling = false
    @State private var backfillError: String?
    @State private var didCopyPath = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.transcriptTitle)
                    .font(.headline)
                Spacer()
                Button(action: copyTranscriptPath) {
                    Label(didCopyPath ? L10n.copied : L10n.copyTranscriptPath,
                          systemImage: didCopyPath ? "checkmark" : "doc.on.clipboard")
                }
                .disabled(transcriptFilePath?.isEmpty != false)
                .help(transcriptFilePath?.isEmpty == false ? L10n.copyTranscriptPathHelp : L10n.noTranscriptPath)

                Button(L10n.close) { dismiss() }
            }
            .padding()

            Divider()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 500, minHeight: 400)
        .onAppear(perform: loadIfNeeded)
    }

    // MARK: - State-driven content

    @ViewBuilder
    private var content: some View {
        if isBackfilling {
            backfillingState
        } else if let raw = rawTranscript, !Self.displayText(raw).isEmpty {
            transcriptContent(Self.displayText(raw), wasSanitized: Self.wasSanitized(raw))
        } else if rawTranscript != nil {
            // We have a transcript but it sanitized down to nothing (all sentinels) —
            // an honest "no speech" state rather than a blank scroll view.
            emptyState(noSpeech: true)
        } else {
            emptyState(noSpeech: false)
        }
    }

    private func transcriptContent(_ text: String, wasSanitized: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if wasSanitized {
                    Label(L10n.transcriptIncompleteNote, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(text)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
        }
    }

    private var backfillingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(L10n.generatingTranscript)
                .font(.subheadline)
            if let status = llmService?.processingStatus, !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    /// Shown when there's no transcript. If the meeting has audio and a backfill
    /// closure, offers to generate one; otherwise a plain "暂无转录" placeholder.
    @ViewBuilder
    private func emptyState(noSpeech: Bool) -> some View {
        VStack(spacing: 14) {
            Image(systemName: noSpeech ? "waveform.slash" : "text.alignleft")
                .font(.largeTitle)
                .foregroundStyle(.secondary)

            Text(L10n.noTranscript)
                .font(.headline)
                .foregroundStyle(.secondary)

            if let backfillError {
                Label("\(L10n.transcriptFailed)：\(backfillError)", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal)
            }

            // Backfill is offered only when there's audio to transcribe, a closure to
            // do it, and we're not already showing a (non-empty) stored transcript.
            if hasAudio, onBackfillTranscript != nil, !noSpeech {
                Text(L10n.transcriptBackfillHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 40)

                Button(action: runBackfill) {
                    Label(backfillError == nil ? L10n.generateTranscript : L10n.retry,
                          systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    // MARK: - Actions

    private func loadIfNeeded() {
        guard !didAttemptLoad else { return }
        didAttemptLoad = true

        if let preloaded = preloadedTranscript, !preloaded.isEmpty {
            rawTranscript = preloaded
            return
        }
        // Lazy-read from the sidecar only now (on open), never during list load.
        if hasStoredTranscript, let loaded = onLoadTranscript?(), !loaded.isEmpty {
            rawTranscript = loaded
            onTranscriptLoaded?(loaded)
        }
    }

    private func runBackfill() {
        guard let onBackfillTranscript, !isBackfilling else { return }
        backfillError = nil
        isBackfilling = true
        Task {
            do {
                let text = try await onBackfillTranscript()
                await MainActor.run {
                    rawTranscript = text
                    onTranscriptLoaded?(text)
                    isBackfilling = false
                }
            } catch {
                await MainActor.run {
                    backfillError = (error as? LLMError)?.errorDescription ?? error.localizedDescription
                    isBackfilling = false
                }
            }
        }
    }

    private func copyTranscriptPath() {
        guard let transcriptFilePath, !transcriptFilePath.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(transcriptFilePath, forType: .string)
        didCopyPath = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run {
                didCopyPath = false
            }
        }
    }

    // MARK: - Display sanitization

    /// Strip noise sentinels and collapse the blank runs they leave behind.
    /// Markers come from the shared `TranscriptSanitizer` so the display can never
    /// drift from the LLMService guard that decides "no usable speech".
    static func displayText(_ raw: String) -> String {
        // Normalize CRLF first so `\r\n\r\n\r\n` collapses the same as `\n\n\n`.
        var text = TranscriptSanitizer.stripMarkers(from: raw)
            .replacingOccurrences(of: "\r\n", with: "\n")
        // Collapse 3+ consecutive newlines (left by removed sentinels) down to a
        // single paragraph break, then trim. Regex handles arbitrarily long runs in
        // one pass (the old `while contains("\n\n\n")` looped once per extra blank).
        text = text.replacingOccurrences(
            of: "\n{3,}", with: "\n\n", options: .regularExpression
        )
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True iff sanitization actually removed any sentinel (so we can show the
    /// "some segments omitted" note).
    static func wasSanitized(_ raw: String) -> Bool {
        TranscriptSanitizer.containsMarker(raw)
    }
}
