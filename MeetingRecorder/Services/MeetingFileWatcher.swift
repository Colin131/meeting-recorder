import Foundation
import os
import os.log

private let watcherLogger = Logger(subsystem: "com.meetingrecorder", category: "FileWatcher")

/// Process-wide suppression gate for the meeting file watcher.
///
/// Both write paths that touch the watched tree must be able to silence the
/// watcher's self-triggered reload, but they live in *different* view models:
///   - history backfill / regenerate runs inside `MeetingListViewModel` (which
///     owns the watcher), and
///   - finishing a new recording runs inside `MenuBarViewModel` (which has no
///     reference to the list VM at all).
///
/// Keeping the suppression flag as an instance field on the list VM meant only the
/// first path could use it — the new-recording path wrote `<base>.md` +
/// `<base>.transcript.md` (both watched `.md` files) with no way to suppress, so
/// every finished recording fired one redundant full reload. Hoisting the gate to
/// a process-global, checked once in the watcher callback, lets *both* paths arm it
/// symmetrically. It is a single timestamp, not architecture — no cross-VM wiring.
enum WatcherSuppression {
    /// Reloads are suppressed until this instant. `nil` / past = not suppressed.
    ///
    /// This is genuinely read/written across threads, so it must be synchronized:
    ///   - the writer `suppress()` is called from `MenuBarViewModel.stopRecording()`,
    ///     which is an `async` function on a non-`@MainActor` view model. After its
    ///     `await`s (audio stop + summarization) the continuation resumes on a
    ///     background cooperative thread, NOT main — so the write happens off-main.
    ///   - the reader `isActive` is checked from the watcher's `onChange` callback,
    ///     which hops to the main queue.
    /// A plain stored property would therefore be a data race (TSan reports it; under
    /// Swift 6 strict concurrency it's an error). We serialize both accesses through an
    /// `OSAllocatedUnfairLock` (available macOS 13+). The lock is acquired
    /// *synchronously* with no queue hop, so the timing contract is preserved: when
    /// `suppress()` returns, the new deadline is already visible — the gate is armed
    /// before the caller proceeds to write to the watched tree.
    private static let state = OSAllocatedUnfairLock<Date?>(initialState: nil)

    /// Arm suppression for `interval` seconds. Call immediately before a write we
    /// initiate to the watched tree so its debounced FSEvent doesn't reload state we
    /// already hold in memory. 1.5s comfortably covers the watcher's 0.5s batching.
    static func suppress(for interval: TimeInterval = 1.5) {
        let until = Date().addingTimeInterval(interval)
        state.withLock { $0 = until }
    }

    /// True iff a self-initiated write is still within its suppression window.
    static var isActive: Bool {
        state.withLock { suppressUntil in
            guard let until = suppressUntil else { return false }
            return Date() < until
        }
    }
}

/// Recursively watches a directory tree via FSEvents and fires `onChange` whenever
/// any **meaningful** file changes — currently scoped to `.md` files only so we don't
/// react to every audio buffer written during recording.
///
/// Why the .md filter:
///   During an active recording, AudioCaptureService writes audio frames to
///   `chunks_<base>/sys_N.m4a`, `mic_N.m4a`, and the parent `<base>.system.m4a`/
///   `<base>.mic.m4a` constantly (every few milliseconds). Without filtering, every
///   write triggered a full meeting-list reload, which under Xcode Debug build was
///   slow enough to cascade into a SwiftUI render loop and hang the UI completely.
///   Only `.md` changes represent user-visible content edits worth reloading for.
///
/// - Latency 500ms so multiple writes batch into a single notification.
/// - Callback dispatched to main queue so callers can safely touch UI state.
final class MeetingFileWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void
    private let queue = DispatchQueue(label: "com.meetingrecorder.filewatcher")

    init?(path: String, onChange: @escaping () -> Void) {
        self.onChange = onChange

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, numEvents, eventPathsPtr, _, _ in
            guard let info else { return }

            // Decode CFArray<CFString> of changed paths (we set kFSEventStreamCreateFlagUseCFTypes)
            let cfArray = Unmanaged<CFArray>.fromOpaque(eventPathsPtr).takeUnretainedValue()
            let paths = (cfArray as? [String]) ?? []

            // Only care about .md changes — audio file writes during recording would
            // otherwise spam reloads at every audio buffer write and cascade into a
            // SwiftUI render loop in Debug builds.
            let mdChanged = paths.contains { $0.hasSuffix(".md") }
            guard mdChanged else { return }

            let watcher = Unmanaged<MeetingFileWatcher>.fromOpaque(info).takeUnretainedValue()
            DispatchQueue.main.async {
                watcher.onChange()
            }
        }

        let pathsToWatch = [path] as CFArray
        // - kFSEventStreamCreateFlagFileEvents → per-file granularity (vs dir-level)
        // - kFSEventStreamCreateFlagNoDefer → fire immediately on first event
        // - kFSEventStreamCreateFlagUseCFTypes → eventPaths comes as CFArray<CFString>
        let flags = UInt32(
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagNoDefer |
            kFSEventStreamCreateFlagUseCFTypes
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.5,  // batching latency in seconds
            flags
        ) else {
            watcherLogger.error("Failed to create FSEventStream for \(path)")
            return nil
        }

        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
        watcherLogger.info("Watching \(path) for .md changes")
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
