# Meeting Copilot

Meeting Copilot 是一款原生 macOS 会议录音与纪要工具。它同时采集系统音频和麦克风，在本地保存录音、转录原文与 Markdown 纪要，并通过 Gemini 或 Azure OpenAI 生成结构化会议总结。

## 功能

- 同时录制系统音频与麦克风，并生成可回放的 `.m4a` 文件
- 录制过程中按 5 分钟切片转录，降低长会议处理失败的风险
- 生成包含参会者、相关方、会议详细记录、要点、行动事项和决策的结构化纪要
- 提供“简要”“详尽”和“自定义”三种纪要提示词模式
- 支持用户自行配置 Gemini API Key 和 Azure OpenAI
- 转录可独立选择云端 API 或本地 Whisper；纪要仍由所选 Gemini/Azure 模型生成
- 支持中英文界面，以及独立设置纪要输出语言
- 支持会议搜索、文件夹整理、编辑、复制和导出 Markdown
- 支持查看转录原文，并为旧会议重新生成转录和纪要
- 重处理长录音时跳过明显静音的切片；检测异常时保守地继续转录
- 所有会议资料以普通文件保存在本地，便于备份、检索和外部工具处理

## 纪要模式

| 模式 | 用途 |
| --- | --- |
| 简要 | 默认模式。覆盖会议中的全部独立议题，以较短篇幅保留重点、结论与行动项。 |
| 详尽 | 覆盖相同的全部议题，并保留更多上下文、讨论过程、事实依据、方案权衡与未决问题。 |
| 自定义 | 使用用户提供的完整系统提示词，适合团队模板或特定行业格式。 |

“简要”和“详尽”只影响每个议题的展开深度，不会通过限制议题数量来缩短纪要。设置页会展示两种预设提示词的完整内容，自定义提示词可直接编辑并持久保存。

## 本地文件

默认数据目录：

```text
~/Documents/Meeting Copilot/
└── YYYY-MM-DD/
    ├── meeting-<name>.m4a
    ├── meeting-<name>.md
    └── meeting-<name>.transcript.md
```

- `.m4a`：混合后的完整会议录音
- `.md`：带 frontmatter 的会议纪要，可由应用或外部 Markdown 工具编辑
- `.transcript.md`：转录原文 sidecar 文件

应用会监听纪要文件的外部修改，并重新解析展示内容。复制会议纪要时会包含“会议详细记录”在内的完整 Markdown。

## 模型配置

### Gemini

在“设置 > 模型”中填写自己的 Gemini API Key 并选择模型。此源码副本不包含任何内置凭据。

### Azure OpenAI

选择 Azure OpenAI 后，需要配置：

- API Key
- Endpoint
- Chat deployment
- Audio transcription deployment
- API version

聊天与音频转录可以使用不同的 deployment。所有 API 凭据均由用户自行配置。

### 本地 Whisper

在“设置 > 模型 > 转录引擎”中选择“本地 Whisper”并下载 `Large v3 Turbo`。这是当前唯一支持的本地模型。

模型只在首次下载时需要网络，之后转录在本机离线完成。模型文件保存在：

```text
~/Library/Application Support/Meeting Copilot/WhisperModels/
```

本地 Whisper 仅负责音频转录。生成结构化会议纪要仍需访问当前选择的 Gemini 或 Azure OpenAI 服务。

## 系统要求

- macOS 14.0 或更高版本
- 麦克风权限
- 屏幕录制权限，用于通过 ScreenCaptureKit 采集系统音频
- 可访问所选纪要模型服务的网络环境；本地 Whisper 首次下载模型时也需要网络

请在录制前确认你有权记录会议，并遵守所在地法律、组织政策及会议参与者的知情同意要求。

## 开发

项目使用 SwiftUI、ScreenCaptureKit、AVFoundation 和 XcodeGen。

```bash
brew install xcodegen
cd /path/to/meeting_recorder
xcodegen generate
open MeetingRecorder.xcodeproj
```

命令行构建：

```bash
xcodebuild \
  -project MeetingRecorder.xcodeproj \
  -scheme MeetingRecorder \
  -configuration Debug \
  build
```

添加或删除 Swift 文件后，请重新执行 `xcodegen generate`。

生成可分发的通用架构 DMG：

```bash
./scripts/package-dmg.sh
```

产物会写入 `dist/`，并附带 SHA-256 校验文件。脚本默认使用 ad-hoc 签名；正式对外分发时，可通过 `CODE_SIGN_IDENTITY` 指定 Developer ID Application 证书，并通过 `NOTARY_PROFILE` 指定已保存的 `notarytool` 钥匙串配置：

```bash
CODE_SIGN_IDENTITY="Developer ID Application: Example (TEAMID)" \
NOTARY_PROFILE="meeting-recorder" \
./scripts/package-dmg.sh
```

## 仓库结构

```text
MeetingRecorder/
├── App/                 # 应用入口、权限和 entitlements
├── Models/              # 会议、纪要与设置模型
├── Services/
│   ├── LLM/             # Gemini、Azure OpenAI、本地 Whisper 与提示词
│   ├── AudioCaptureService.swift
│   ├── AudioActivityDetector.swift
│   └── MeetingDocumentFormat.swift
├── ViewModels/          # 录制、会议列表与设置状态
├── Views/               # 主窗口、纪要、菜单栏和设置界面
└── Utilities/           # 常量、本地化与凭据存储

MeetingRecorderTests/
├── AudioActivityDetectorTests.swift
├── LLMPromptTests.swift
└── TranscriptPersistenceTests.swift
```

Xcode 工程由根目录的 `project.yml` 生成。

## License

Original work in this repository is licensed under the [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE). Third-party materials remain subject to their respective terms.
