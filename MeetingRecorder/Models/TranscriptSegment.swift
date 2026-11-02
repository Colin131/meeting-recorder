import Foundation

struct TranscriptSegment: Codable, Identifiable {
    let id: UUID
    let timestamp: TimeInterval
    let text: String
    let isFinal: Bool
    let locale: String

    init(timestamp: TimeInterval, text: String, isFinal: Bool, locale: String) {
        self.id = UUID()
        self.timestamp = timestamp
        self.text = text
        self.isFinal = isFinal
        self.locale = locale
    }

    var formattedTimestamp: String {
        let minutes = Int(timestamp) / 60
        let seconds = Int(timestamp) % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}
