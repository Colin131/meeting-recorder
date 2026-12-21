import SwiftUI

struct SettingsView: View {
    @State private var vm = SettingsViewModel()
    private var lang: LanguageManager { .shared }

    var body: some View {
        TabView {
            GeneralSettingsView(vm: vm)
                .tabItem {
                    Label(lang.general, systemImage: "gear")
                }

            LLMSettingsView(vm: vm)
                .tabItem {
                    Label(lang.model, systemImage: "brain")
                }

            AudioSettingsView(vm: vm)
                .tabItem {
                    Label(lang.audio, systemImage: "waveform")
                }
        }
    }
}

struct GeneralSettingsView: View {
    @Bindable var vm: SettingsViewModel
    private var lang: LanguageManager { .shared }

    var body: some View {
        Form {
            Section(lang.uiLanguageLabel) {
                Picker(lang.uiLanguageLabel, selection: Binding(
                    get: { LanguageManager.shared.uiLanguage },
                    set: { LanguageManager.shared.uiLanguage = $0 }
                )) {
                    Text("中文").tag("zh")
                    Text("English").tag("en")
                }
                .pickerStyle(.segmented)

                Picker(lang.summaryLanguage, selection: $vm.summaryLanguage) {
                    Text("中文").tag("zh")
                    Text("English").tag("en")
                }
            }

            LabeledContent(lang.recognitionLanguage) {
                Text(lang.autoDetectLang)
                    .foregroundStyle(.secondary)
            }

            Section(lang.storage) {
                LabeledContent(lang.location) {
                    Text(Constants.defaultStorageDirectory.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                LabeledContent(lang.used) {
                    Text(vm.audioFileManager.formattedStorageUsed)
                }
            }

        }
        .formStyle(.grouped)
        .padding()
    }
}

struct LLMSettingsView: View {
    @Bindable var vm: SettingsViewModel
    private var lang: LanguageManager { .shared }

    var body: some View {
        Form {
            Section(lang.summaryPrompt) {
                Picker(lang.summaryPrompt, selection: $vm.summaryPromptMode) {
                    Text(lang.concisePrompt).tag(SummaryPromptMode.concise)
                    Text(lang.detailedPrompt).tag(SummaryPromptMode.detailed)
                    Text(lang.customPrompt).tag(SummaryPromptMode.custom)
                }
                .pickerStyle(.segmented)

                Text(promptModeDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let presetPrompt {
                    HStack {
                        Text(lang.presetPromptPreview)
                            .font(.caption.bold())
                        Spacer()
                        Text(lang.readOnly)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ScrollView {
                        Text(presetPrompt)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(10)
                    }
                    .frame(height: 260)
                    .background(Color.primary.opacity(0.035))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.secondary.opacity(0.25))
                    }
                } else {
                    TextEditor(text: $vm.customSummaryPrompt)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(height: 260)
                        .overlay {
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.secondary.opacity(0.25))
                        }

                    HStack {
                        Text(lang.customPromptFormatHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(lang.resetToConcisePrompt, action: vm.resetCustomSummaryPrompt)
                    }
                }
            }

            Section(lang.apiSettings) {
                Picker("Provider", selection: $vm.llmProvider) {
                    ForEach(LLMProviderKind.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section(lang.transcriptionEngine) {
                Picker(lang.transcriptionEngine, selection: $vm.transcriptionProvider) {
                    Text(lang.cloudTranscription).tag(TranscriptionProviderKind.cloud)
                    Text(lang.localWhisper).tag(TranscriptionProviderKind.localWhisper)
                }
                .pickerStyle(.segmented)

                if vm.transcriptionProvider == .localWhisper {
                    LabeledContent(lang.localWhisperModel) {
                        Text(LocalWhisperModel.largeTurbo.displayName)
                    }

                    LabeledContent(lang.localWhisperModelStatus) {
                        localWhisperStatus
                    }

                    if case .failed(let message) = vm.localWhisperModelStatus {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }

                    Text(lang.localWhisperNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(lang.cloudTranscriptionNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if vm.llmProvider == .openAI {
                OpenAISection(cloud: vm.transcriptionProvider == .cloud)
            }

            if vm.llmProvider == .gemini {
                Section("Gemini") {
                LabeledContent("Gemini API Key") {
                    if vm.geminiAPIKey.isEmpty {
                        Text("需要配置")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("已配置")
                            .foregroundStyle(.green)
                    }
                }

                SecureField("粘贴你的 Gemini API Key", text: $vm.geminiAPIKey)
                    .onChange(of: vm.geminiAPIKey) { _, _ in vm.saveAPIKey() }

                TextField("Model (e.g. gemini-2.5-flash)", text: $vm.geminiModel)
                }
            }

            if vm.llmProvider == .azureOpenAI {
                Section("Azure OpenAI") {
                    LabeledContent("Azure OpenAI API Key") {
                        if vm.azureOpenAIAPIKey.isEmpty {
                            Text("需要自定义 Key")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("已配置")
                                .foregroundStyle(.green)
                        }
                    }

                    SecureField("粘贴你的 Azure OpenAI API Key", text: $vm.azureOpenAIAPIKey)
                        .onChange(of: vm.azureOpenAIAPIKey) { _, _ in vm.saveAzureOpenAIAPIKey() }

                    TextField("Endpoint (https://xxx.openai.azure.com)", text: $vm.azureOpenAIEndpoint)
                        .textFieldStyle(.roundedBorder)

                    TextField("Chat deployment（用于生成纪要）", text: $vm.azureOpenAIChatDeployment)
                        .textFieldStyle(.roundedBorder)

                    if vm.transcriptionProvider == .cloud {
                        TextField("Transcription deployment（用于音频转录）", text: $vm.azureOpenAITranscriptionDeployment)
                            .textFieldStyle(.roundedBorder)
                    }

                    TextField("API Version", text: $vm.azureOpenAIAPIVersion)
                        .textFieldStyle(.roundedBorder)

                    Text(vm.transcriptionProvider == .cloud
                         ? "云端转录需要配置聊天部署和音频转录部署。"
                         : "纪要由 Azure 聊天部署生成，音频转录使用本地 Whisper，无需配置 Azure 音频转录部署。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                HStack {
                    Button(action: { Task { await vm.testConnection() } }) {
                        if vm.isTesting {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text(lang.testConnection)
                        }
                    }
                    .disabled(vm.isTesting)

                    if let result = vm.connectionTestResult {
                        Text(result)
                            .font(.caption)
                            .foregroundStyle(result.contains("成功") || result.contains("successful") ? .green : .red)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var promptModeDescription: String {
        switch vm.summaryPromptMode {
        case .concise:
            return lang.concisePromptDescription
        case .detailed:
            return lang.detailedPromptDescription
        case .custom:
            return lang.customPromptDescription
        }
    }

    private var presetPrompt: String? {
        switch vm.summaryPromptMode {
        case .concise:
            return LLMPrompt.conciseSystemPrompt(language: vm.summaryLanguage)
        case .detailed:
            return LLMPrompt.detailedSystemPrompt(language: vm.summaryLanguage)
        case .custom:
            return nil
        }
    }

    @ViewBuilder
    private var localWhisperStatus: some View {
        HStack(spacing: 8) {
            switch vm.localWhisperModelStatus {
            case .notDownloaded:
                Text(lang.localWhisperNotDownloaded)
                    .foregroundStyle(.secondary)
                prepareLocalWhisperButton(title: lang.downloadLocalWhisper, icon: "arrow.down.circle")
            case .downloading(let progress):
                ProgressView(value: progress)
                    .frame(width: 90)
                Text("\(Int(progress * 100))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            case .downloaded:
                Text(lang.localWhisperDownloaded)
                    .foregroundStyle(.secondary)
                prepareLocalWhisperButton(title: lang.loadLocalWhisper, icon: "bolt")
            case .ready:
                Label(lang.localWhisperReady, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .failed:
                prepareLocalWhisperButton(title: lang.retryLocalWhisper, icon: "arrow.clockwise")
            }
        }
    }

    private func prepareLocalWhisperButton(title: String, icon: String) -> some View {
        Button {
            Task { await vm.prepareLocalWhisperModel() }
        } label: {
            Label(title, systemImage: icon)
        }
        .disabled(vm.localWhisperModelStatus.isPreparing)
    }
}

struct AudioSettingsView: View {
    @Bindable var vm: SettingsViewModel
    private var lang: LanguageManager { .shared }

    var body: some View {
        Form {
            // Mic input picker — lets the user lock recording to a specific device
            // instead of following macOS's default-input. Critical for Bluetooth
            // headset users: BT mic shows up as "available" but doesn't actually
            // deliver audio while A2DP output is active. Picking "MacBook 麦克风"
            // here keeps recording reliable regardless of headset state.
            Section("麦克风输入") {
                HStack {
                    Picker("录音输入设备", selection: $vm.micInputDeviceUID) {
                        Text("跟随系统默认").tag("")
                        ForEach(vm.availableInputDevices, id: \.uid) { device in
                            Text(device.name).tag(device.uid)
                        }
                    }
                    Button(action: { vm.refreshAvailableInputDevices() }) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("刷新设备列表（插拔耳机 / 麦克风后用）")
                }
                if !vm.micInputDeviceUID.isEmpty,
                   AudioInputDeviceManager.resolveDevice(forUID: vm.micInputDeviceUID) == nil {
                    Text("⚠️ 当前选中的设备未连接，将回退到系统默认")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Text("蓝牙耳机的麦克风通常不工作（A2DP 输出模式下 mic 关闭）。建议固定选择「MacBook Pro 麦克风」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(lang.recordingSettings) {
                LabeledContent(lang.format) {
                    Text("AAC (M4A)")
                }

                LabeledContent(lang.sampleRate) {
                    Text("\(Int(Constants.Audio.sampleRate)) Hz")
                }

                LabeledContent(lang.channels) {
                    Text(lang.mono)
                }
            }

            Section {
                Text(lang.audioNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(lang.dictationNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
        .onAppear { vm.refreshAvailableInputDevices() }
    }
}

private struct OpenAISection: View {
    let cloud: Bool
    @AppStorage("openAIBaseURL") private var endpoint = OpenAISettings().endpoint
    @AppStorage("openAIChat") private var chat = OpenAISettings().chat
    @AppStorage("openAIAudio") private var audio = OpenAISettings().audio
    @State private var key = ""
    @State private var failed = false
    private var english: Bool { L10n.isEnglish }

    var body: some View {
        Section("OpenAI Compatible") {
            TextField("Base URL", text: $endpoint)
                .onChange(of: endpoint, initial: true) { _, value in
                    key = OpenAIKey.read(value)
                    failed = false
                }
            if let url = OpenAIKey.base(endpoint) {
                SecureField("API Key", text: Binding(get: { key }, set: { value in
                    key = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    failed = !OpenAIKey.save(key, to: url)
                }))
                .id(url)
                if failed {
                    Text(english ? "Could not save to Keychain." : "无法保存到钥匙串。").foregroundStyle(.red)
                } else if !key.isEmpty {
                    Text(english ? "Saved in Keychain" : "已存入钥匙串").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(english ? "Enter an HTTPS base URL." : "请输入 HTTPS 接口地址。").foregroundStyle(.red)
            }
            TextField(english ? "Chat model" : "纪要模型", text: $chat)
            if cloud {
                TextField(english ? "Transcription model" : "转录模型", text: $audio)
            }
            Text(english ? "For OpenAI, keep https://api.openai.com/v1 and paste your API key. Each URL uses a separate key." : "使用 OpenAI 官方服务时，保留 https://api.openai.com/v1，粘贴 API Key 即可。每个地址单独保存密钥。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
