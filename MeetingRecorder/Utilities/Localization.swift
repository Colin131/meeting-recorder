import Foundation
import SwiftUI

/// Observable language manager — views that use @Environment(\.lang) will refresh on change
@Observable
final class LanguageManager {
    static let shared = LanguageManager()

    var uiLanguage: String {
        didSet { UserDefaults.standard.set(uiLanguage, forKey: Constants.Defaults.uiLanguage) }
    }

    var isEnglish: Bool { uiLanguage == "en" }

    private init() {
        self.uiLanguage = UserDefaults.standard.string(forKey: Constants.Defaults.uiLanguage) ?? "zh"
    }
}

/// Convenience accessors — call on LanguageManager.shared
extension LanguageManager {
    // MARK: - Menu Bar
    var idle: String { isEnglish ? "Idle" : "待命" }
    var recording: String { isEnglish ? "Recording..." : "录制中..." }
    var stopping: String { isEnglish ? "Stopping..." : "停止中..." }
    var transcribing: String { isEnglish ? "Transcribing..." : "转录中..." }
    var generatingSummary: String { isEnglish ? "Generating summary..." : "生成纪要中..." }
    var error: String { isEnglish ? "Error" : "出错" }
    var startRecording: String { isEnglish ? "Start Recording" : "开始录制" }
    var stopRecording: String { isEnglish ? "Stop Recording" : "停止录制" }
    var viewMeetings: String { isEnglish ? "View Meetings..." : "会议列表..." }
    var settings: String { isEnglish ? "Settings..." : "设置..." }
    var quit: String { isEnglish ? "Quit Meeting Copilot" : "退出 Meeting Copilot" }
    var dismiss: String { isEnglish ? "Dismiss" : "关闭" }

    // MARK: - Meeting List
    var meetingList: String { isEnglish ? "Meetings" : "会议列表" }
    var noMeetings: String { isEnglish ? "No Meetings" : "暂无会议" }
    var noResults: String { isEnglish ? "No Results" : "无搜索结果" }
    var meetingsWillAppear: String { isEnglish ? "Recorded meetings will appear here" : "录制的会议将显示在这里" }
    var tryOtherKeywords: String { isEnglish ? "Try other keywords" : "尝试其他关键词" }
    var searchMeetings: String { isEnglish ? "Search meetings..." : "搜索会议..." }
    var delete: String { isEnglish ? "Delete" : "删除" }
    var selectMeeting: String { isEnglish ? "Select a Meeting" : "选择一个会议" }
    var selectFromList: String { isEnglish ? "Select a meeting from the list to view notes" : "从列表中选择一个会议查看纪要" }
    var meeting: String { isEnglish ? "Meeting" : "会议" }
    var moveToFolder: String { isEnglish ? "Move to Folder" : "移动到文件夹" }
    var removeFromFolder: String { isEnglish ? "Remove from Folder" : "移出文件夹" }
    var rename: String { isEnglish ? "Rename" : "重命名" }
    var deleteFolder: String { isEnglish ? "Delete Folder" : "删除文件夹" }
    var folderName: String { isEnglish ? "Folder name" : "文件夹名称" }
    var cancel: String { isEnglish ? "Cancel" : "取消" }
    var create: String { isEnglish ? "Create" : "创建" }
    var ok: String { isEnglish ? "OK" : "确定" }

    // MARK: - Summary View
    var relatedParties: String { isEnglish ? "Related Parties" : "相关方" }
    var attendees: String { isEnglish ? "Attendees" : "参会者" }
    var detailedNotes: String { isEnglish ? "Detailed Notes" : "会议详细记录" }
    var keyPointsSummary: String { isEnglish ? "Key Points" : "要点摘要" }
    var actionItems: String { isEnglish ? "Action Items" : "行动事项" }
    var decisions: String { isEnglish ? "Decisions" : "决策" }
    var generationFailed: String { isEnglish ? "Generation Failed" : "生成失败" }
    var tryRegenerate: String { isEnglish ? "Please try regenerating" : "请尝试重新生成" }
    var regenerateSummary: String { isEnglish ? "Regenerate Summary" : "重新生成纪要" }
    var processing: String { isEnglish ? "Processing..." : "处理中..." }
    var playAudio: String { isEnglish ? "Play Audio" : "播放录音" }
    var stopAudio: String { isEnglish ? "Stop Playing" : "停止播放" }
    var audioFile: String { isEnglish ? "Audio File" : "录音文件" }
    var save: String { isEnglish ? "Save" : "保存" }
    var edit: String { isEnglish ? "Edit" : "编辑" }
    var copied: String { isEnglish ? "Copied!" : "已复制!" }
    var copyAll: String { isEnglish ? "Copy All" : "复制全文" }
    var copyTranscriptPath: String { isEnglish ? "Copy MD Path" : "复制 MD 路径" }
    var copyTranscriptPathHelp: String { isEnglish ? "Copy the raw transcript Markdown file path" : "复制转录原文 Markdown 文件路径" }
    var noTranscriptPath: String { isEnglish ? "No raw transcript Markdown file yet" : "尚无转录原文 Markdown 文件" }
    var export: String { isEnglish ? "Export" : "导出" }
    var transcript: String { isEnglish ? "Transcript" : "原文" }
    var regenerate: String { isEnglish ? "Regenerate" : "重新生成" }
    var meetingTitle: String { isEnglish ? "Meeting Title" : "会议标题" }
    var noTranscript: String { isEnglish ? "No transcript available" : "暂无转录文本" }
    var transcriptTitle: String { isEnglish ? "Transcript" : "转录原文" }
    var close: String { isEnglish ? "Close" : "关闭" }
    var loadingTranscript: String { isEnglish ? "Loading transcript…" : "正在加载转录…" }
    var generateTranscript: String { isEnglish ? "Generate Transcript" : "生成转录" }
    var generatingTranscript: String { isEnglish ? "Transcribing audio…" : "正在转录音频…" }
    var transcriptBackfillHint: String { isEnglish
        ? "This meeting has audio but no saved transcript. Generate one from the recording."
        : "本次会议有录音但尚未保存转录文本。可基于录音生成转录。" }
    var transcriptIncompleteNote: String { isEnglish
        ? "Some segments were silent or could not be transcribed and are omitted."
        : "部分片段为静音或无法转录，已省略。" }
    var transcriptFailed: String { isEnglish ? "Transcription failed" : "转录失败" }
    var retry: String { isEnglish ? "Retry" : "重试" }

    // MARK: - Settings
    var general: String { isEnglish ? "General" : "通用" }
    var model: String { isEnglish ? "Model" : "模型" }
    var audio: String { isEnglish ? "Audio" : "音频" }
    var recognitionLanguage: String { isEnglish ? "Recognition Language" : "识别语言" }
    var storage: String { isEnglish ? "Storage" : "存储" }
    var location: String { isEnglish ? "Location" : "位置" }
    var used: String { isEnglish ? "Used" : "已使用" }
    var apiSettings: String { isEnglish ? "API Settings" : "API 设置" }
    var transcriptionEngine: String { isEnglish ? "Transcription Engine" : "转录引擎" }
    var cloudTranscription: String { isEnglish ? "Cloud API" : "云端 API" }
    var localWhisper: String { isEnglish ? "Local Whisper" : "本地 Whisper" }
    var localWhisperModel: String { isEnglish ? "Whisper Model" : "Whisper 模型" }
    var localWhisperModelStatus: String { isEnglish ? "Model Status" : "模型状态" }
    var localWhisperNotDownloaded: String { isEnglish ? "Not downloaded" : "未下载" }
    var localWhisperDownloading: String { isEnglish ? "Downloading" : "正在下载" }
    var localWhisperDownloaded: String { isEnglish ? "Downloaded" : "已下载" }
    var localWhisperReady: String { isEnglish ? "Ready" : "已就绪" }
    var downloadLocalWhisper: String { isEnglish ? "Download Model" : "下载模型" }
    var loadLocalWhisper: String { isEnglish ? "Load Model" : "加载模型" }
    var retryLocalWhisper: String { isEnglish ? "Retry" : "重试" }
    var localWhisperNote: String { isEnglish
        ? "Large v3 Turbo is the supported local model. Download it once to transcribe offline on this Mac."
        : "本地转录仅支持 Large v3 Turbo。首次下载后即可在这台 Mac 上离线转录。" }
    var cloudTranscriptionNote: String { isEnglish
        ? "Audio is sent to the selected summary provider for transcription."
        : "音频将发送到当前纪要模型的云端接口进行转录。" }
    var usingCustomKey: String { isEnglish ? "Using custom key" : "使用自定义 Key" }
    var customAPIKey: String { isEnglish ? "Custom API Key (optional)" : "自定义 API Key（可选）" }
    var testConnection: String { isEnglish ? "Test Connection" : "测试连接" }
    var connectionSuccess: String { isEnglish ? "Connection successful!" : "连接成功！" }
    var recordingSettings: String { isEnglish ? "Recording Settings" : "录音设置" }
    var format: String { isEnglish ? "Format" : "格式" }
    var sampleRate: String { isEnglish ? "Sample Rate" : "采样率" }
    var channels: String { isEnglish ? "Channels" : "声道" }
    var mono: String { isEnglish ? "Mono" : "单声道" }
    var audioNote: String { isEnglish ? "Records system audio and microphone. Speech recognition and meeting summary generation start automatically after recording." : "录制系统音频和麦克风。录制完成后自动进行语音识别和会议纪要生成。" }
    var dictationNote: String { isEnglish ? "You need to enable \"System Settings → Keyboard → Dictation\" for speech recognition." : "需要开启「系统设置 → 键盘 → 听写」才能使用语音识别功能。" }
    var uiLanguageLabel: String { isEnglish ? "UI Language" : "界面语言" }
    var summaryLanguage: String { isEnglish ? "Summary Language" : "纪要语言" }
    var summaryPrompt: String { isEnglish ? "Summary Prompt" : "纪要提示词" }
    var concisePrompt: String { isEnglish ? "Concise" : "简要" }
    var detailedPrompt: String { isEnglish ? "Detailed" : "详尽" }
    var customPrompt: String { isEnglish ? "Custom" : "自定义" }
    var concisePromptDescription: String { isEnglish ? "Uses the current default prompt for focused, high-density minutes." : "使用当前默认提示词，生成重点突出、信息密度高的纪要。" }
    var detailedPromptDescription: String { isEnglish ? "Preserves more context, discussion progression, evidence, trade-offs, and open questions." : "保留更多上下文、讨论过程、事实依据、方案权衡和未决问题。" }
    var customPromptDescription: String { isEnglish ? "Uses your complete system prompt exactly as written." : "完全按照你编写的系统提示词生成纪要。" }
    var customPromptFormatHint: String { isEnglish ? "The prompt must request the app's compatible JSON structure." : "提示词需要要求模型返回应用兼容的 JSON 结构。" }
    var resetToConcisePrompt: String { isEnglish ? "Reset to Concise" : "重置为简要" }
    var presetPromptPreview: String { isEnglish ? "Preset Prompt" : "预设提示词" }
    var readOnly: String { isEnglish ? "Read only" : "只读" }
    var sendLogs: String { isEnglish ? "Send Error Logs" : "发送错误日志" }
    var autoDetectLang: String { isEnglish ? "Auto (Chinese/English)" : "自动识别（中文/英文）" }
}

/// Keep backward compat — L10n delegates to the shared singleton
enum L10n {
    static var shared: LanguageManager { .shared }
    static var isEnglish: Bool { shared.isEnglish }

    static var idle: String { shared.idle }
    static var recording: String { shared.recording }
    static var stopping: String { shared.stopping }
    static var transcribing: String { shared.transcribing }
    static var generatingSummary: String { shared.generatingSummary }
    static var error: String { shared.error }
    static var startRecording: String { shared.startRecording }
    static var stopRecording: String { shared.stopRecording }
    static var viewMeetings: String { shared.viewMeetings }
    static var settings: String { shared.settings }
    static var quit: String { shared.quit }
    static var dismiss: String { shared.dismiss }
    static var meetingList: String { shared.meetingList }
    static var noMeetings: String { shared.noMeetings }
    static var noResults: String { shared.noResults }
    static var meetingsWillAppear: String { shared.meetingsWillAppear }
    static var tryOtherKeywords: String { shared.tryOtherKeywords }
    static var searchMeetings: String { shared.searchMeetings }
    static var delete: String { shared.delete }
    static var selectMeeting: String { shared.selectMeeting }
    static var selectFromList: String { shared.selectFromList }
    static var meeting: String { shared.meeting }
    static var relatedParties: String { shared.relatedParties }
    static var attendees: String { shared.attendees }
    static var detailedNotes: String { shared.detailedNotes }
    static var keyPointsSummary: String { shared.keyPointsSummary }
    static var actionItems: String { shared.actionItems }
    static var decisions: String { shared.decisions }
    static var generationFailed: String { shared.generationFailed }
    static var tryRegenerate: String { shared.tryRegenerate }
    static var regenerateSummary: String { shared.regenerateSummary }
    static var processing: String { shared.processing }
    static var playAudio: String { shared.playAudio }
    static var stopAudio: String { shared.stopAudio }
    static var audioFile: String { shared.audioFile }
    static var save: String { shared.save }
    static var edit: String { shared.edit }
    static var copied: String { shared.copied }
    static var copyAll: String { shared.copyAll }
    static var copyTranscriptPath: String { shared.copyTranscriptPath }
    static var copyTranscriptPathHelp: String { shared.copyTranscriptPathHelp }
    static var noTranscriptPath: String { shared.noTranscriptPath }
    static var export: String { shared.export }
    static var transcript: String { shared.transcript }
    static var regenerate: String { shared.regenerate }
    static var meetingTitle: String { shared.meetingTitle }
    static var noTranscript: String { shared.noTranscript }
    static var transcriptTitle: String { shared.transcriptTitle }
    static var close: String { shared.close }
    static var loadingTranscript: String { shared.loadingTranscript }
    static var generateTranscript: String { shared.generateTranscript }
    static var generatingTranscript: String { shared.generatingTranscript }
    static var transcriptBackfillHint: String { shared.transcriptBackfillHint }
    static var transcriptIncompleteNote: String { shared.transcriptIncompleteNote }
    static var transcriptFailed: String { shared.transcriptFailed }
    static var retry: String { shared.retry }
    static var general: String { shared.general }
    static var model: String { shared.model }
    static var audio: String { shared.audio }
    static var recognitionLanguage: String { shared.recognitionLanguage }
    static var storage: String { shared.storage }
    static var location: String { shared.location }
    static var used: String { shared.used }
    static var apiSettings: String { shared.apiSettings }
    static var usingCustomKey: String { shared.usingCustomKey }
    static var customAPIKey: String { shared.customAPIKey }
    static var testConnection: String { shared.testConnection }
    static var connectionSuccess: String { shared.connectionSuccess }
    static var recordingSettings: String { shared.recordingSettings }
    static var format: String { shared.format }
    static var sampleRate: String { shared.sampleRate }
    static var channels: String { shared.channels }
    static var mono: String { shared.mono }
    static var audioNote: String { shared.audioNote }
    static var dictationNote: String { shared.dictationNote }
    static var summaryLanguage: String { shared.summaryLanguage }
    static var summaryPrompt: String { shared.summaryPrompt }
    static var concisePrompt: String { shared.concisePrompt }
    static var detailedPrompt: String { shared.detailedPrompt }
    static var customPrompt: String { shared.customPrompt }
    static var concisePromptDescription: String { shared.concisePromptDescription }
    static var detailedPromptDescription: String { shared.detailedPromptDescription }
    static var customPromptDescription: String { shared.customPromptDescription }
    static var customPromptFormatHint: String { shared.customPromptFormatHint }
    static var resetToConcisePrompt: String { shared.resetToConcisePrompt }
    static var presetPromptPreview: String { shared.presetPromptPreview }
    static var readOnly: String { shared.readOnly }
    static var sendLogs: String { shared.sendLogs }
}
