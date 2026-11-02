import Foundation

final class AudioFileManager {
    private let baseDirectory: URL

    init(baseDirectory: URL = Constants.defaultStorageDirectory) {
        self.baseDirectory = baseDirectory
    }

    /// Create a new audio file URL for a meeting
    func createAudioFileURL(appName: String) throws -> URL {
        let dateDir = dateDirectory()
        try FileManager.default.createDirectory(at: dateDir, withIntermediateDirectories: true)

        let timestamp = Self.timeFormatter.string(from: Date())
        let filename = "\(appName.lowercased())-meeting-\(timestamp).m4a"
        return dateDir.appendingPathComponent(filename)
    }

    /// Get the directory for today's date
    func dateDirectory(for date: Date = Date()) -> URL {
        let dateString = Self.dateFormatter.string(from: date)
        return baseDirectory.appendingPathComponent(dateString, isDirectory: true)
    }

    /// List all audio files
    func listAudioFiles() -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var audioFiles: [URL] = []
        for case let fileURL as URL in enumerator {
            if fileURL.pathExtension == "wav" || fileURL.pathExtension == "m4a" {
                audioFiles.append(fileURL)
            }
        }

        return audioFiles.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Calculate total storage used
    func totalStorageUsed() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    var formattedStorageUsed: String {
        let bytes = totalStorageUsed()
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HHmmss"
        return f
    }()
}
