import Foundation
import AVFoundation
import Speech
import ScreenCaptureKit

@Observable
final class PermissionManager {
    var screenRecordingGranted = false
    var microphoneGranted = false
    var speechRecognitionGranted = false

    var allPermissionsGranted: Bool {
        screenRecordingGranted && microphoneGranted && speechRecognitionGranted
    }

    func checkAllPermissions() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.checkScreenRecording() }
            group.addTask { await self.checkMicrophone() }
            group.addTask { await self.checkSpeechRecognition() }
        }
    }

    @MainActor
    func checkScreenRecording() async {
        do {
            _ = try await SCShareableContent.current
            screenRecordingGranted = true
        } catch {
            screenRecordingGranted = false
        }
    }

    @MainActor
    func requestMicrophone() async {
        microphoneGranted = await AVCaptureDevice.requestAccess(for: .audio)
    }

    @MainActor
    func requestSpeechRecognition() async {
        speechRecognitionGranted = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private func checkMicrophone() async {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        await MainActor.run {
            microphoneGranted = status == .authorized
        }
    }

    private func checkSpeechRecognition() async {
        let status = SFSpeechRecognizer.authorizationStatus()
        await MainActor.run {
            speechRecognitionGranted = status == .authorized
        }
    }
}
