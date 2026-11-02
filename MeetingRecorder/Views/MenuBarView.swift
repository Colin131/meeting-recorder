import SwiftUI

struct MenuBarView: View {
    @Bindable var vm: MenuBarViewModel
    @Environment(\.openWindow) private var openWindow
    var lang: LanguageManager { .shared }

    @State private var pulseOpacity: Double = 1.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Status
            HStack {
                Circle()
                    .fill(vm.isRecording ? Color.red : Color.gray)
                    .frame(width: 8, height: 8)
                    .opacity(vm.isRecording ? pulseOpacity : 1)

                Text(vm.statusText)
                    .font(.headline)
            }
            .padding(.horizontal)
            .padding(.top, 8)

            if vm.isRecording {
                HStack {
                    Image(systemName: "waveform")
                    Text(formattedDuration)
                        .monospacedDigit()
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
            }

            Divider()

            // Recording control — one button
            if vm.isRecording {
                Button(action: { Task { await vm.stopRecording() } }) {
                    Label(L10n.stopRecording, systemImage: "stop.circle.fill")
                }
                .buttonStyle(.plain)
                .padding(.horizontal)
            } else {
                Button(action: { Task { await vm.startRecording() } }) {
                    Label(L10n.startRecording, systemImage: "record.circle")
                }
                .buttonStyle(.plain)
                .padding(.horizontal)
            }

            Divider()

            // Error display
            if let error = vm.errorMessage {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.yellow)
                        Text(error)
                            .font(.caption)
                            .lineLimit(5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack {
                        if vm.errorAction != nil {
                            Button("前往设置") {
                                vm.performErrorAction()
                            }
                            .font(.caption)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        Spacer()
                        Button(L10n.dismiss) { vm.dismissError() }
                            .font(.caption)
                    }
                }
                .padding(.horizontal)
                Divider()
            }

            // Navigation
            Button(action: openMeetingList) {
                Label(L10n.viewMeetings, systemImage: "list.bullet")
            }
            .buttonStyle(.plain)
            .padding(.horizontal)

            Button(action: openSettings) {
                Label(L10n.settings, systemImage: "gear")
            }
            .buttonStyle(.plain)
            .padding(.horizontal)

            Divider()

            Button(action: { NSApplication.shared.terminate(nil) }) {
                Label(L10n.quit, systemImage: "power")
            }
            .buttonStyle(.plain)
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .frame(width: 280)
        .task {
            await vm.initialize()
        }
        .onChange(of: vm.isRecording) { _, recording in
            if recording {
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                    pulseOpacity = 0.3
                }
            } else {
                withAnimation(.default) {
                    pulseOpacity = 1.0
                }
            }
        }
    }

    private var formattedDuration: String {
        let duration = vm.audioCaptureService.recordingDuration
        let hours = Int(duration) / 3600
        let minutes = (Int(duration) % 3600) / 60
        let seconds = Int(duration) % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private func openSettings() {
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openMeetingList() {
        openWindow(id: "meetings")
        NSApp.activate(ignoringOtherApps: true)
    }
}
