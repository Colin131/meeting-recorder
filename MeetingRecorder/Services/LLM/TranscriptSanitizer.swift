import Foundation

/// Single source of truth for transcript noise/silence markers.
///
/// Two call sites must agree on this list, and previously each kept its own copy
/// (the LLMService guard that decides "no usable speech", and the TranscriptSheet
/// display that hides the sentinels from the user). When the lists drifted, a
/// marker stripped by one but not the other meant the guard and the display
/// disagreed — e.g. a transcript that summarizes fine but still shows raw
/// `[NO_SPEECH]` tokens, or vice-versa. Both now reference `TranscriptSanitizer`.
enum TranscriptSanitizer {
    /// Silence sentinels + common noise markers emitted across models/languages.
    /// `[NO_SPEECH]` is the contract token from `transcribeOnlyPrompt`; the rest are
    /// defensive (models occasionally emit `[silence]`, `[音乐]`, `[inaudible]`, …).
    static let noiseMarkers = [
        "[NO_SPEECH]", "[no_speech]", "[no speech]",
        "[SILENCE]", "[silence]", "[静音]", "[无声]", "[无语音]",
        "[音乐]", "[噪音]", "[BACKGROUND_NOISE]", "[MUSIC]",
        "[听不清]", "[unclear]", "[inaudible]", "[INAUDIBLE]"
    ]

    /// Strip every known marker from `raw`. Used by both the meaningful-length
    /// guard (LLMService) and the display path (TranscriptSheet) so they can never
    /// disagree about what counts as noise.
    static func stripMarkers(from raw: String) -> String {
        var text = raw
        for marker in noiseMarkers {
            text = text.replacingOccurrences(of: marker, with: "")
        }
        return text
    }

    /// True iff `raw` contained at least one marker (drives the
    /// "some segments omitted" note in the transcript view).
    static func containsMarker(_ raw: String) -> Bool {
        noiseMarkers.contains { raw.contains($0) }
    }
}
