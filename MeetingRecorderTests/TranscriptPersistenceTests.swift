import XCTest
// The app's Swift module name derives from its PRODUCT_NAME ("Meeting Copilot"),
// normalized to Meeting_Copilot. Import that module.
@testable import Meeting_Copilot

/// Tests for the raw-transcript persistence wiring (s01-01):
/// the `transcript:` frontmatter pointer round-trip, the sidecar file
/// save/lazy-load, and the display-time sentinel cleanup.
final class TranscriptPersistenceTests: XCTestCase {

    // MARK: - Frontmatter pointer round-trip

    /// A meeting with a transcript pointer must round-trip through encode/decode:
    /// the pointer (filename) and its resolved path survive, while transcriptText
    /// stays nil (it is lazily loaded, never inlined into the .md).
    func testTranscriptPointerRoundTrips() throws {
        let dir = URL(fileURLWithPath: "/tmp/im-meeting-test-dir", isDirectory: true)

        var meeting = Meeting(appName: "Meeting", bundleIdentifier: "system")
        meeting.audioFilePath = dir.appendingPathComponent("meeting-meeting-101010.m4a").path
        meeting.transcriptFileName = "meeting-meeting-101010.transcript.md"
        meeting.transcriptText = "这是完整的原始转录文本，应当只存在于 sidecar，不进入 .md body。"
        meeting.summary = MeetingSummary(
            title: "测试会议",
            attendees: nil, relatedParties: nil,
            keyPoints: [], actionItems: [], decisions: [],
            detailedNotes: "正文", rawResponse: nil, generatedAt: Date()
        )

        let encoded = MeetingDocumentFormat.encode(meeting)

        // The pointer is in the frontmatter…
        XCTAssertTrue(encoded.contains("transcript: meeting-meeting-101010.transcript.md"),
                      "frontmatter should carry the transcript pointer")
        // …and the raw transcript text is NOT inlined into the document body.
        XCTAssertFalse(encoded.contains("这是完整的原始转录文本"),
                       "raw transcript must never be written into the .md body")

        let decoded = try XCTUnwrap(MeetingDocumentFormat.decode(encoded, fallbackAudioDirectory: dir))
        XCTAssertEqual(decoded.transcriptFileName, "meeting-meeting-101010.transcript.md")
        XCTAssertEqual(decoded.transcriptFilePath,
                       dir.appendingPathComponent("meeting-meeting-101010.transcript.md").path)
        // Lazy: decode never loads the text.
        XCTAssertNil(decoded.transcriptText, "transcriptText must be nil after decode (lazy-loaded on open)")
    }

    /// A meeting with no transcript yet decodes to a nil pointer (so the UI offers
    /// the backfill button rather than a dangling reference).
    func testNoTranscriptPointerDecodesNil() throws {
        let dir = URL(fileURLWithPath: "/tmp/im-meeting-test-dir", isDirectory: true)

        var meeting = Meeting(appName: "Meeting", bundleIdentifier: "system")
        meeting.audioFilePath = dir.appendingPathComponent("meeting-meeting-090909.m4a").path
        meeting.summary = MeetingSummary(
            title: "无转录会议",
            attendees: nil, relatedParties: nil,
            keyPoints: [], actionItems: [], decisions: [],
            detailedNotes: "正文", rawResponse: nil, generatedAt: Date()
        )

        let encoded = MeetingDocumentFormat.encode(meeting)
        XCTAssertTrue(encoded.contains("transcript: "), "empty pointer line should still be present")

        let decoded = try XCTUnwrap(MeetingDocumentFormat.decode(encoded, fallbackAudioDirectory: dir))
        XCTAssertNil(decoded.transcriptFileName)
        XCTAssertNil(decoded.transcriptFilePath)
    }

    /// Copy/export paths depend on the summary markdown containing the detailed
    /// notes block. Pin this because the detailed notes are the most important
    /// section of the generated meeting document.
    func testSummaryMarkdownIncludesDetailedNotes() {
        let summary = MeetingSummary(
            title: "客户交流",
            attendees: ["Alex"],
            relatedParties: [MeetingSummary.RelatedParty(name: "Example Organization", type: "company")],
            keyPoints: ["明确讨论 RCA 场景"],
            actionItems: [],
            decisions: ["继续推进"],
            detailedNotes: "## 一、RCA 场景展开\n这里是详细会议纪要主体。",
            rawResponse: nil,
            generatedAt: Date()
        )

        let markdown = summary.toMarkdown()
        XCTAssertTrue(markdown.contains("## 会议详细记录"))
        XCTAssertTrue(markdown.contains("## 一、RCA 场景展开"))
        XCTAssertTrue(markdown.contains("这里是详细会议纪要主体。"))
    }

    func testCopyMarkdownBackfillsDetailedNotesWhenRawBodyMissesThem() {
        var summary = MeetingSummary(
            title: "客户交流",
            attendees: ["Alex"],
            relatedParties: nil,
            keyPoints: ["明确讨论 RCA 场景"],
            actionItems: [],
            decisions: ["继续推进"],
            detailedNotes: "## 一、RCA 场景展开\n这里是详细会议纪要主体。",
            rawResponse: nil,
            generatedAt: Date()
        )
        summary.rawBody = """
        # 客户交流

        ## 参会者
        - Alex

        ## 要点摘要
        - 明确讨论 RCA 场景

        ## 决策
        - 继续推进
        """

        let markdown = summary.markdownForCopy()
        XCTAssertTrue(markdown.contains("## 会议详细记录"))
        XCTAssertTrue(markdown.contains("这里是详细会议纪要主体。"))
        XCTAssertLessThan(
            markdown.range(of: "## 会议详细记录")!.lowerBound,
            markdown.range(of: "## 要点摘要")!.lowerBound
        )
    }

    // MARK: - Sidecar save / lazy-load

    /// saveRawTranscript writes a sidecar file and loadRawTranscript reads it back —
    /// the persistence round-trip the 原文 view depends on.
    func testSidecarSaveAndLazyLoad() throws {
        let tmpRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("im-meeting-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let manager = NotesFileManager(baseDirectory: tmpRoot)
        let meeting = Meeting(appName: "Meeting", bundleIdentifier: "system")
        let text = "第一段。\n\n第二段。"

        let filename = try manager.saveRawTranscript(text, for: meeting)
        XCTAssertTrue(filename.hasSuffix(".transcript.md"), "sidecar should be a .transcript.md file")

        // Build a decoded-style meeting carrying the pointer, then lazy-load it back.
        var withPointer = meeting
        withPointer.transcriptFileName = filename
        let loaded = manager.loadRawTranscript(for: withPointer)
        XCTAssertEqual(loaded, text)
    }

    /// loadRawTranscript returns nil when the meeting has no pointer (nothing to read).
    func testLazyLoadReturnsNilWithoutPointer() {
        let tmpRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("im-meeting-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let manager = NotesFileManager(baseDirectory: tmpRoot)
        let meeting = Meeting(appName: "Meeting", bundleIdentifier: "system")
        XCTAssertNil(manager.loadRawTranscript(for: meeting))
    }

    // MARK: - Display-time sentinel cleanup

    /// [NO_SPEECH] and other noise markers are stripped for display and the blank
    /// runs they leave behind are collapsed.
    func testDisplayTextStripsSentinels() {
        let raw = "大家好。\n\n[NO_SPEECH]\n\n[音乐]\n\n讨论结束。"
        let shown = TranscriptSheet.displayText(raw)
        XCTAssertFalse(shown.contains("[NO_SPEECH]"))
        XCTAssertFalse(shown.contains("[音乐]"))
        XCTAssertTrue(shown.contains("大家好。"))
        XCTAssertTrue(shown.contains("讨论结束。"))
        XCTAssertFalse(shown.contains("\n\n\n"), "blank runs from removed sentinels should be collapsed")
    }

    /// An all-sentinel transcript sanitizes down to empty — the UI uses this to show
    /// an honest "no speech" state instead of a blank scroll view.
    func testAllSentinelDisplayTextIsEmpty() {
        XCTAssertTrue(TranscriptSheet.displayText("[NO_SPEECH]").isEmpty)
        XCTAssertTrue(TranscriptSheet.displayText("[NO_SPEECH]\n\n[silence]").isEmpty)
    }

    /// wasSanitized flags transcripts that contained markers (drives the
    /// "some segments omitted" note) and not clean ones.
    func testWasSanitizedDetection() {
        XCTAssertTrue(TranscriptSheet.wasSanitized("正常内容 [inaudible] 更多内容"))
        XCTAssertFalse(TranscriptSheet.wasSanitized("完全正常的转录，没有任何占位符。"))
    }

    // MARK: - Single source of truth for noise markers (M2)

    /// The display layer (TranscriptSheet) and the LLMService "no usable speech"
    /// guard previously each kept their own hand-copied marker list, which could
    /// drift. They now both delegate to `TranscriptSanitizer`. This test pins that:
    /// every marker in the canonical list must be stripped by the view's display
    /// path AND flagged by its wasSanitized check. If the view ever re-introduces a
    /// divergent local list that drops a marker, this fails.
    func testDisplayDelegatesToCanonicalMarkerSource() {
        XCTAssertFalse(TranscriptSanitizer.noiseMarkers.isEmpty,
                       "canonical marker list must be non-empty")
        for marker in TranscriptSanitizer.noiseMarkers {
            let raw = "前文 \(marker) 后文"
            XCTAssertFalse(TranscriptSheet.displayText(raw).contains(marker),
                           "display must strip canonical marker \(marker)")
            XCTAssertTrue(TranscriptSheet.wasSanitized(raw),
                          "wasSanitized must flag canonical marker \(marker)")
        }
    }

    /// The LLMService meaningful-length guard must treat the same canonical markers
    /// as noise: a transcript made of only `TranscriptSanitizer` markers must measure
    /// zero meaningful characters through the guard, which is what trips
    /// `noSpeechDetected`.
    ///
    /// This calls the *real* guard — `LLMService.sanitizedTranscriptLength` (exposed
    /// `internal` for exactly this) — not a re-implementation. So if the guard ever
    /// forks its own marker list and drops one of the canonical markers, that marker's
    /// letters survive sanitization, the count goes non-zero, and this fails. The
    /// previous version of this test re-inlined the filter and only ever stripped the
    /// canonical list with the canonical stripper (a tautology that stayed green no
    /// matter what `LLMService` actually did).
    func testGuardUsesCanonicalMarkerSource() {
        let service = LLMService()
        let allMarkers = TranscriptSanitizer.noiseMarkers.joined(separator: "\n\n")

        XCTAssertEqual(service.sanitizedTranscriptLength(allMarkers), 0,
                       "an all-marker transcript must measure zero meaningful chars through the real guard")
        XCTAssertFalse(service.hasMeaningfulTranscript(allMarkers),
                       "an all-marker transcript must be rejected as no speech")
    }

    func testShortRealTranscriptIsNotRejectedAsSilence() {
        let service = LLMService()
        let transcript = "我们测试一下模型效果使用本地VS2模型"

        XCTAssertEqual(service.sanitizedTranscriptLength(transcript), 19)
        XCTAssertTrue(service.hasMeaningfulTranscript(transcript),
                      "a short, clearly meaningful transcript must reach summary generation")
    }

    // MARK: - Blank-run collapse (m1)

    /// Long runs of consecutive blank lines (left after sentinels are removed)
    /// collapse to a single paragraph break in one pass — pins the `\n{3,}` regex
    /// behavior that replaced the old `while contains("\n\n\n")` loop.
    func testDisplayCollapsesLongNewlineRuns() {
        let raw = "第一段。\n\n\n\n\n\n第二段。"  // 6 newlines
        let shown = TranscriptSheet.displayText(raw)
        XCTAssertEqual(shown, "第一段。\n\n第二段。",
                       "5+ consecutive newlines must collapse to exactly one paragraph break")
        XCTAssertFalse(shown.contains("\n\n\n"))
    }

    /// CRLF line endings collapse the same as LF — `\r\n\r\n\r\n` must not survive as
    /// stray blank lines just because the bytes differ from `\n`.
    func testDisplayNormalizesCRLFRuns() {
        let raw = "第一段。\r\n\r\n\r\n\r\n第二段。"
        let shown = TranscriptSheet.displayText(raw)
        XCTAssertEqual(shown, "第一段。\n\n第二段。",
                       "CRLF runs must normalize + collapse to one paragraph break")
        XCTAssertFalse(shown.contains("\r"), "carriage returns must be normalized away")
    }
}
