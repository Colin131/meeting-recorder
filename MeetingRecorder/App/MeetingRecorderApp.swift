import SwiftUI

@main
struct MeetingRecorderApp: App {
    @State private var vm = MenuBarViewModel()
    @AppStorage(Constants.Defaults.hasCompletedOnboarding) private var hasCompletedOnboarding = false

    var body: some Scene {
        // PRIMARY WINDOW — opens by default on launch and when user clicks the Dock icon.
        // Recording controls live in its toolbar, so the user never depends on the menu bar
        // icon (which can be hidden behind the MacBook notch when other apps crowd the bar).
        Window("会议列表", id: "meetings") {
            MeetingListView(recordingVM: vm)
                .frame(minWidth: 800, minHeight: 560)
        }
        .commands {
            // Cmd+R to start recording, Cmd+. to stop — keyboard fallback if every UI path fails
            CommandGroup(after: .newItem) {
                Button(vm.isRecording ? "停止录制" : "开始录制") {
                    Task {
                        if vm.isRecording {
                            await vm.stopRecording()
                        } else {
                            await vm.startRecording()
                        }
                    }
                }
                .keyboardShortcut("r", modifiers: [.command])
            }
        }

        // Menu bar — kept as a quick-access shortcut, no longer the only entry point
        MenuBarExtra {
            MenuBarView(vm: vm)
        } label: {
            Image(systemName: vm.isRecording ? "record.circle.fill" : "mic.circle")
                .symbolRenderingMode(.hierarchical)
        }
        .menuBarExtraStyle(.window)

        // Settings window
        Window("设置", id: "settings") {
            SettingsView()
                .frame(width: 600, height: 620)
        }
        .windowResizability(.contentSize)

        // Onboarding window
        Window("欢迎", id: "onboarding") {
            PermissionOnboardingView(
                permissionManager: vm.permissionManager,
                onComplete: {}
            )
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}
