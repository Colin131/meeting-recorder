import SwiftUI
import UniformTypeIdentifiers

// MARK: - Drag & Drop Transfer

struct MeetingIDTransferable: Transferable, Codable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .meetingID)
    }
}

extension UTType {
    static let meetingID = UTType(exportedAs: "com.meetingrecorder.meeting-id")
}

// MARK: - Main View

struct MeetingListView: View {
    @State private var vm = MeetingListViewModel()
    /// Shared recording view model — also drives the menu bar. Lets the main window
    /// control recording so the user never depends on the (sometimes-hidden) menu bar icon.
    @Bindable var recordingVM: MenuBarViewModel
    @State private var searchText = ""
    private var lang: LanguageManager { .shared }
    @State private var showNewFolderField = false
    @State private var newFolderName = ""
    @State private var collapsedFolders: Set<UUID> = []
    @State private var pulseOpacity: Double = 1.0

    private var displayedMeetings: [Meeting] {
        if searchText.isEmpty { return vm.meetings }
        let query = searchText.lowercased()
        return vm.meetings.filter { meeting in
            if let title = meeting.summary?.title, title.lowercased().contains(query) { return true }
            if let notes = meeting.summary?.detailedNotes, notes.lowercased().contains(query) { return true }
            if let points = meeting.summary?.keyPoints, points.contains(where: { $0.lowercased().contains(query) }) { return true }
            if let decisions = meeting.summary?.decisions, decisions.contains(where: { $0.lowercased().contains(query) }) { return true }
            if let parties = meeting.summary?.relatedParties, parties.contains(where: { $0.name.lowercased().contains(query) }) { return true }
            if let transcript = meeting.transcriptText, transcript.lowercased().contains(query) { return true }
            return false
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(
                get: { vm.selectedMeeting?.id },
                set: { id in
                    if let id, let meeting = vm.meetings.first(where: { $0.id == id }) {
                        vm.selectMeeting(meeting)
                    }
                }
            )) {
                if displayedMeetings.isEmpty && vm.folders.isEmpty {
                    ContentUnavailableView(
                        searchText.isEmpty ? L10n.noMeetings : L10n.noResults,
                        systemImage: searchText.isEmpty ? "mic.slash" : "magnifyingglass",
                        description: Text(searchText.isEmpty ? L10n.meetingsWillAppear : L10n.tryOtherKeywords)
                    )
                } else {
                    // Folders
                    ForEach(vm.folders) { folder in
                        FolderSectionView(
                            folder: folder,
                            meetings: vm.meetings(in: folder, from: displayedMeetings),
                            isCollapsed: collapsedFolders.contains(folder.id),
                            onToggle: { toggleFolder(folder.id) },
                            onSelect: { vm.selectMeeting($0) },
                            onDelete: { vm.deleteMeeting($0) },
                            onRename: { vm.renameFolder(folder, to: $0) },
                            onDeleteFolder: { vm.deleteFolder(folder) },
                            onDrop: { meetingID in vm.moveMeeting(meetingID, toFolder: folder.id) },
                            onRemoveFromFolder: { meetingID in vm.moveMeeting(meetingID, toFolder: nil) }
                        )
                    }

                    // Unfoldered meetings grouped by date
                    let unfoldered = vm.unfolderedMeetings(from: displayedMeetings)
                    if !unfoldered.isEmpty {
                        let grouped = groupByDate(unfoldered)
                        ForEach(grouped, id: \.0) { date, meetings in
                            Section(date) {
                                ForEach(meetings) { meeting in
                                    MeetingRowView(meeting: meeting)
                                        .tag(meeting.id)
                                        .draggable(MeetingIDTransferable(id: meeting.id))
                                        .contextMenu {
                                            // Move to folder submenu
                                            if !vm.folders.isEmpty {
                                                Menu(LanguageManager.shared.moveToFolder) {
                                                    ForEach(vm.folders) { folder in
                                                        Button(folder.name) {
                                                            vm.moveMeeting(meeting.id, toFolder: folder.id)
                                                        }
                                                    }
                                                }
                                            }
                                            Divider()
                                            Button(L10n.delete, role: .destructive) {
                                                vm.deleteMeeting(meeting)
                                            }
                                        }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .frame(minWidth: 260)
            .navigationTitle(L10n.meetingList)
            .searchable(text: $searchText, placement: .sidebar, prompt: L10n.searchMeetings)
            .safeAreaInset(edge: .bottom) {
                // ALWAYS-VISIBLE recording control — main entry point that doesn't depend
                // on the menu bar icon. Sits at the bottom of the sidebar.
                recordingControlBar
            }
            .toolbar {
                ToolbarItemGroup {
                    Button(action: { showNewFolderField = true }) {
                        Image(systemName: "folder.badge.plus")
                    }
                    .popover(isPresented: $showNewFolderField) {
                        VStack(spacing: 8) {
                            TextField(LanguageManager.shared.folderName, text: $newFolderName)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 180)
                                .onSubmit { createFolder() }

                            HStack {
                                Button(LanguageManager.shared.cancel) {
                                    showNewFolderField = false
                                    newFolderName = ""
                                }
                                Button(LanguageManager.shared.create) { createFolder() }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(newFolderName.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        }
                        .padding()
                    }

                    Button(action: { vm.loadMeetings() }) {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        } detail: {
            if let meeting = vm.selectedMeeting {
                MeetingSummaryView(
                    meeting: meeting,
                    onSave: { updated in vm.updateMeeting(updated) },
                    onRegenerate: {
                        Task { try? await vm.regenerateSummary(for: meeting) }
                    },
                    llmService: vm.llmService,
                    regeneratingMeetingID: vm.regeneratingMeetingID,
                    regenerateError: vm.regenerateError,
                    onDismissError: { vm.dismissRegenerateError() },
                    onLoadTranscript: { vm.loadTranscript(for: meeting) },
                    onBackfillTranscript: { try await vm.backfillTranscript(for: meeting) }
                )
                // Re-create the detail view when summary changes (so @State picks up new
                // content) but NOT just on status flips (the regen indicator now reads
                // from regeneratingMeetingID directly, surviving navigation).
                .id("\(meeting.id.uuidString)-\(meeting.summary?.title.hashValue ?? 0)")
            } else {
                ContentUnavailableView(
                    L10n.selectMeeting,
                    systemImage: "doc.text",
                    description: Text(L10n.selectFromList)
                )
            }
        }
        .onAppear { vm.loadMeetings() }
    }

    // MARK: - Recording Control Bar

    /// Always-visible recording controls pinned to the sidebar bottom.
    /// Big enough to be unmissable; doesn't depend on the menu bar icon being reachable.
    @ViewBuilder
    private var recordingControlBar: some View {
        VStack(spacing: 8) {
            Divider()

            HStack(spacing: 10) {
                // Record / Stop button — color-coded so state is unambiguous
                Button(action: toggleRecording) {
                    HStack(spacing: 6) {
                        Image(systemName: recordingVM.isRecording ? "stop.circle.fill" : "record.circle")
                            .font(.title3)
                        Text(recordingVM.isRecording ? "停止录制" : "开始录制")
                            .font(.subheadline.bold())
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(recordingVM.isRecording ? Color.red : Color.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .keyboardShortcut("r", modifiers: [.command])
            }
            .padding(.horizontal, 12)

            // Status row — current state + duration if recording
            HStack(spacing: 6) {
                if recordingVM.isRecording {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 8, height: 8)
                        .opacity(pulseOpacity)
                    Text(formattedRecordingDuration)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(recordingVM.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Image(systemName: "circle")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(recordingVM.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .padding(.horizontal, 12)

            // Error display with action — surfaces permission/network errors that
            // would otherwise only show in the menu bar dropdown
            if let error = recordingVM.errorMessage {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                            .font(.caption)
                        Text(error)
                            .font(.caption)
                            .lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: 6) {
                        if recordingVM.errorAction != nil {
                            Button("前往设置") { recordingVM.performErrorAction() }
                                .font(.caption)
                                .controlSize(.small)
                                .buttonStyle(.borderedProminent)
                        }
                        Spacer()
                        Button("关闭") { recordingVM.dismissError() }
                            .font(.caption)
                            .controlSize(.small)
                    }
                }
                .padding(8)
                .background(.yellow.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .padding(.horizontal, 12)
            }
        }
        .padding(.bottom, 10)
        .background(.bar)
        .onChange(of: recordingVM.isRecording) { _, recording in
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

    private var formattedRecordingDuration: String {
        let duration = recordingVM.audioCaptureService.recordingDuration
        let h = Int(duration) / 3600
        let m = (Int(duration) % 3600) / 60
        let s = Int(duration) % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }

    private func toggleRecording() {
        Task {
            if recordingVM.isRecording {
                await recordingVM.stopRecording()
            } else {
                await recordingVM.startRecording()
            }
        }
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        vm.createFolder(name: name)
        newFolderName = ""
        showNewFolderField = false
    }

    private func toggleFolder(_ id: UUID) {
        if collapsedFolders.contains(id) {
            collapsedFolders.remove(id)
        } else {
            collapsedFolders.insert(id)
        }
    }

    private func groupByDate(_ meetings: [Meeting]) -> [(String, [Meeting])] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let grouped = Dictionary(grouping: meetings) { meeting in
            formatter.string(from: meeting.startDate)
        }
        return grouped.sorted { $0.key > $1.key }
    }
}

// MARK: - Folder Section

struct FolderSectionView: View {
    let folder: MeetingFolder
    let meetings: [Meeting]
    let isCollapsed: Bool
    let onToggle: () -> Void
    let onSelect: (Meeting) -> Void
    let onDelete: (Meeting) -> Void
    let onRename: (String) -> Void
    let onDeleteFolder: () -> Void
    let onDrop: (UUID) -> Void
    let onRemoveFromFolder: (UUID) -> Void

    @State private var showRenamePopover = false
    @State private var editName = ""
    @State private var isTargeted = false

    var body: some View {
        Section {
            // Folder header
            HStack(spacing: 6) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 10)

                Text(folder.name)
                    .font(.subheadline)
                    .bold()

                Spacer()

                Text("\(meetings.count)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary)
                    .clipShape(Capsule())
            }
            .contentShape(Rectangle())
            .onTapGesture { onToggle() }
            .contextMenu {
                Button(LanguageManager.shared.rename) {
                    editName = folder.name
                    showRenamePopover = true
                }
                Divider()
                Button(LanguageManager.shared.deleteFolder, role: .destructive) {
                    onDeleteFolder()
                }
            }
            .popover(isPresented: $showRenamePopover) {
                VStack(spacing: 8) {
                    TextField(LanguageManager.shared.folderName, text: $editName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)
                        .onSubmit { finishRename() }

                    HStack {
                        Button(LanguageManager.shared.cancel) {
                            showRenamePopover = false
                        }
                        Button(LanguageManager.shared.ok) { finishRename() }
                            .buttonStyle(.borderedProminent)
                            .disabled(editName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding()
            }
            .padding(.vertical, 2)
            .background(isTargeted ? Color.accentColor.opacity(0.15) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .dropDestination(for: MeetingIDTransferable.self) { items, _ in
                for item in items {
                    onDrop(item.id)
                }
                return true
            } isTargeted: { targeted in
                isTargeted = targeted
            }

            // Meetings inside folder
            if !isCollapsed {
                ForEach(meetings) { meeting in
                    MeetingRowView(meeting: meeting)
                        .tag(meeting.id)
                        .padding(.leading, 16)
                        .draggable(MeetingIDTransferable(id: meeting.id))
                        .contextMenu {
                            Button(LanguageManager.shared.removeFromFolder) {
                                onRemoveFromFolder(meeting.id)
                            }
                            Divider()
                            Button(L10n.delete, role: .destructive) {
                                onDelete(meeting)
                            }
                        }
                }
            }
        }
    }

    private func finishRename() {
        let name = editName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty {
            onRename(name)
        }
        showRenamePopover = false
    }
}

// MARK: - Meeting Row

struct MeetingRowView: View {
    let meeting: Meeting

    var body: some View {
        HStack {
            Image(systemName: appIcon)
                .foregroundStyle(appColor)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.summary?.title ?? "\(meeting.appName) \(L10n.meeting)")
                    .font(.headline)
                    .lineLimit(1)

                HStack {
                    Text(meeting.formattedDate)
                    if let duration = meeting.formattedDuration as String? {
                        Text("(\(duration))")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            statusBadge
        }
        .padding(.vertical, 2)
    }

    private var appIcon: String {
        switch meeting.appName {
        case "Zoom": return "video.fill"
        case "Teams": return "person.3.fill"
        default: return "mic.fill"
        }
    }

    private var appColor: Color {
        switch meeting.appName {
        case "Zoom": return .blue
        case "Teams": return .purple
        default: return .gray
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch meeting.status {
        case .recording:
            Image(systemName: "record.circle")
                .foregroundStyle(.red)
        case .transcribing:
            ProgressView()
                .controlSize(.small)
        case .summarizing:
            Image(systemName: "brain")
                .foregroundStyle(.orange)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
        }
    }
}
