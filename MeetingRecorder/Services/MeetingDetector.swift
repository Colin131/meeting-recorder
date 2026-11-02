import Foundation
import AppKit
import ScreenCaptureKit
import Combine

struct DetectedMeeting {
    let app: NSRunningApplication
    let bundleIdentifier: String
    let appName: String
}

@Observable
final class MeetingDetector {
    private(set) var detectedMeeting: DetectedMeeting?
    private(set) var isMonitoring = false
    private var timer: Timer?

    /// Callbacks
    var onMeetingStarted: ((DetectedMeeting) -> Void)?
    var onMeetingEnded: (() -> Void)?

    func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true

        timer = Timer.scheduledTimer(withTimeInterval: Constants.detectionInterval, repeats: true) { [weak self] _ in
            self?.checkForMeetingApps()
        }
        // Check immediately
        checkForMeetingApps()
    }

    func stopMonitoring() {
        isMonitoring = false
        timer?.invalidate()
        timer = nil
    }

    private func checkForMeetingApps() {
        let runningApps = NSWorkspace.shared.runningApplications

        var foundMeeting: DetectedMeeting?

        for app in runningApps {
            guard let bundleID = app.bundleIdentifier,
                  let appName = Constants.meetingApps[bundleID] else {
                continue
            }

            // App is running, check if it's likely in a meeting
            if isMeetingActive(app: app) {
                foundMeeting = DetectedMeeting(
                    app: app,
                    bundleIdentifier: bundleID,
                    appName: appName
                )
                break
            }
        }

        let previousMeeting = detectedMeeting

        if let foundMeeting, previousMeeting == nil {
            detectedMeeting = foundMeeting
            onMeetingStarted?(foundMeeting)
        } else if foundMeeting == nil, previousMeeting != nil {
            detectedMeeting = nil
            onMeetingEnded?()
        }
    }

    private func isMeetingActive(app: NSRunningApplication) -> Bool {
        guard app.activationPolicy == .regular else { return false }

        guard let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }

        let appPID = app.processIdentifier
        let appWindows = windowList.filter { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t else { return false }
            return pid == appPID
        }

        // Only rely on window title keywords — no fallback guessing
        for window in appWindows {
            if let name = window[kCGWindowName as String] as? String, !name.isEmpty {
                for keyword in Constants.meetingWindowKeywords {
                    if name.localizedCaseInsensitiveContains(keyword) {
                        return true
                    }
                }
            }
        }

        return false
    }
}
