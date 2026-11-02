import SwiftUI

struct PermissionOnboardingView: View {
    @Bindable var permissionManager: PermissionManager
    var onComplete: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "mic.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(.blue)

            Text("Welcome to MeetingRecorder")
                .font(.title)
                .bold()

            Text("To record and transcribe your meetings, we need a few permissions.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)

            VStack(spacing: 16) {
                PermissionRow(
                    title: "Screen Recording",
                    description: "Captures audio from Zoom/Teams (not screen content)",
                    icon: "rectangle.inset.filled.and.person.filled",
                    isGranted: permissionManager.screenRecordingGranted,
                    action: {
                        Task { await permissionManager.checkScreenRecording() }
                        if !permissionManager.screenRecordingGranted {
                            permissionManager.openScreenRecordingSettings()
                        }
                    }
                )

                PermissionRow(
                    title: "Microphone",
                    description: "Captures your voice during meetings",
                    icon: "mic.fill",
                    isGranted: permissionManager.microphoneGranted,
                    action: {
                        Task { await permissionManager.requestMicrophone() }
                    }
                )

                PermissionRow(
                    title: "Speech Recognition",
                    description: "Converts speech to text for transcription",
                    icon: "waveform",
                    isGranted: permissionManager.speechRecognitionGranted,
                    action: {
                        Task { await permissionManager.requestSpeechRecognition() }
                    }
                )
            }
            .padding()

            Button(action: {
                UserDefaults.standard.set(true, forKey: Constants.Defaults.hasCompletedOnboarding)
                onComplete()
            }) {
                Text(permissionManager.allPermissionsGranted ? "Get Started" : "Continue Anyway")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(false)

            if !permissionManager.allPermissionsGranted {
                Text("Some features may not work without all permissions")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(32)
        .frame(width: 480)
    }
}

struct PermissionRow: View {
    let title: String
    let description: String
    let icon: String
    let isGranted: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .frame(width: 32)
                .foregroundStyle(isGranted ? .green : .blue)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if isGranted {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.title3)
            } else {
                Button("Grant") { action() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
