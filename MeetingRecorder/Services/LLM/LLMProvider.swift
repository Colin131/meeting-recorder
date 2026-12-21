import Foundation

enum LLMProviderKind: String, CaseIterable, Identifiable {
    case openAI
    case gemini
    case azureOpenAI = "azureOpenAI"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAI: return "OpenAI Compatible"
        case .gemini: return "Gemini"
        case .azureOpenAI: return "Azure OpenAI"
        }
    }
}

enum TranscriptionProviderKind: String, CaseIterable, Identifiable {
    case cloud
    case localWhisper

    var id: String { rawValue }
}

enum LocalWhisperModel: String, CaseIterable, Identifiable {
    case largeTurbo = "large-v3-v20240930_626MB"

    var id: String { rawValue }
    var displayName: String { "Large v3 Turbo" }
}

struct LLMConfiguration {
    var providerKind: LLMProviderKind
    var transcriptionProviderKind: TranscriptionProviderKind
    var localWhisperModel: LocalWhisperModel
    var geminiAPIKey: String
    var geminiModel: String
    var azureAPIKey: String
    var azureEndpoint: String
    var azureChatDeployment: String
    var azureTranscriptionDeployment: String
    var azureAPIVersion: String
    var openAI = OpenAISettings()
}

protocol AudioTranscriber {
    var name: String { get }
    func transcribeAudio(audioURL: URL) async throws -> String
}

protocol LLMProvider: AudioTranscriber {
    func generateSummary(transcript: String) async throws -> MeetingSummary
    func generateSummaryFromAudio(audioURL: URL) async throws -> MeetingSummary
}

enum LLMError: LocalizedError {
    case invalidAPIKey
    case networkError(Error)
    case rateLimited
    case invalidResponse
    case contextTooLong
    case noSpeechDetected

    var errorDescription: String? {
        switch self {
        case .invalidAPIKey: return "Invalid API key. Please check your settings."
        case .networkError(let error): return "Network error: \(error.localizedDescription)"
        case .rateLimited: return "API rate limit reached. Please try again later."
        case .invalidResponse: return "Failed to parse API response"
        case .contextTooLong: return "Transcript too long for the model's context window"
        case .noSpeechDetected: return "未检测到清晰的语音内容"
        }
    }
}

enum SummaryPromptMode: String, CaseIterable, Identifiable {
    case concise
    case detailed
    case custom

    var id: String { rawValue }
}

/// Shared prompt template for meeting summary generation
enum LLMPrompt {
    static var system: String {
        selectedSystemPrompt()
    }

    static func selectedSystemPrompt(defaults: UserDefaults = .standard) -> String {
        let language = defaults.string(forKey: Constants.Defaults.summaryLanguage) ?? "zh"
        let modeRaw = defaults.string(forKey: Constants.Defaults.summaryPromptMode)
            ?? AppSettings.defaultSummaryPromptMode
        let mode = SummaryPromptMode(rawValue: modeRaw) ?? .concise

        switch mode {
        case .concise:
            return conciseSystemPrompt(language: language)
        case .detailed:
            return detailedSystemPrompt(language: language)
        case .custom:
            let custom = defaults.string(forKey: Constants.Defaults.customSummaryPrompt) ?? ""
            return custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? conciseSystemPrompt(language: language)
                : custom
        }
    }

    static func conciseSystemPrompt(language: String) -> String {
        language == "en" ? conciseEN : conciseZH
    }

    static func detailedSystemPrompt(language: String) -> String {
        language == "en"
            ? "\(conciseEN)\n\n\(detailedExpansionEN)"
            : "\(conciseZH)\n\n\(detailedExpansionZH)"
    }

    private static let conciseZH = """
    你是一位资深会议纪要专家。你的任务是生成**保真度高**的会议纪要——读者能 get 到讨论了什么具体内容、谁的什么观点、有什么数据，而不是只看到"双方深入交流了 AI 方案"这类空话。

    ⚠️ 最重要的规则：**优先信息密度，而不是字数。** 不堆篇幅、不注水、不重复；该详细的地方（数据、原话、案例）保留，没内容的地方就别硬写。

    返回如下结构的合法 JSON（所有内容用中文）：
    {
        "title": "会议标题（含主题关键词 + 日期）",
        "attendees": ["参会者1（角色/公司）", "参会者2"],
        "relatedParties": [
            {"name": "人名或公司名", "type": "person/company/organization"}
        ],
        "detailedNotes": "（见下方格式要求 — 这是最重要的字段）",
        "keyPoints": ["要点1", "要点2"],
        "actionItems": [
            {"description": "行动事项描述", "assignee": "负责人或null", "dueDate": "截止日期或null"}
        ],
        "decisions": ["决策1", "决策2"]
    }

    **detailedNotes 详细要求（这一字段是纪要主体）：**

    使用 Markdown 格式，按实际议题分节。必须覆盖会议中的所有独立议题，议题数量不设上限。简短但会影响决策、风险或后续行动的内容也必须保留。

    每个议题节的格式：

    ## 一、[议题1标题 — 要具体，例如"试点项目阶段进展"而非"公司介绍"]

    [开头 1-2 句：该议题是谁发起、讨论的核心问题是什么]

    **议题展开（按实际有内容的维度选 3-5 个写，不要为凑维度硬编）：**

    - **关键论点**：谁说了什么，**保留 1-2 处原话引用**（如：A 表示"……"），具体数字 / 时间 / 公司名保留
    - **数据与事实**：实际提到的数字（金额、百分比、日期、市场份额等），逐项列出
    - **案例与举例**：会议中提到的客户名、产品名、项目细节
    - **类比与隐喻**：如有，原样保留（如"像接力赛一样"）
    - **分歧 / 共识**：意见不一致或一致的具体点

    > 哪些维度有内容就写哪些，不要为凑齐而编造。每个维度 2-4 个 bullet 即可，不要堆。

    ## 二、[议题2标题]
    （同样格式）

    ## 三、...
    （议题节数量完全由实际内容决定；不要过度拆分同一议题，也不要把多个独立议题硬合并）

    ## 最后一节、合作框架 / 下一步共识
    总结达成的合作模式、后续计划、双方承诺。

    **❌ 不合格的写法（避免）：**
    - "双方讨论了AI方案的应用场景" ← 太抽象
    - "介绍了公司历史" ← 没具体内容
    - "提到了一些数据" ← 必须给出原始数字
    - "对比了竞品" ← 必须列出每个竞品名和具体差异

    **✅ 合格的写法：**
    - "负责人介绍项目已完成两轮测试，处理时间从 50 分钟缩短至 20 分钟，强调'先完成验证，再推广'"
    - "项目于 2024 年启动，2025 年完成第一轮试点，覆盖 3 个团队"

    **质量规则（重质，不堆量）：**
    - 简要模式只压缩每个议题的展开篇幅，不能通过省略、合并独立议题来追求简短
    - 每个议题节必须包含至少 1 处**原话引用**（用引号标出）—— 这是高保真的证据
    - 每个议题节必须包含**具体的数字 / 日期 / 名称**（不要写"几年前"、"很多公司"，要写"2012 年"、"项目甲 / 项目乙 / 项目丙"）
    - **删掉这些填充词**：宁可短，不要写"双方进行了深入交流"、"会议气氛热烈"、"取得了积极进展"这类无信息的话
    - **删掉重复**：要点摘要里说过的话，详细记录里直接展开内容，不要把同一句话换种说法再写一遍
    - keyPoints 5-10 条，每条必须包含具体数据或人名，没有数据就别写
    - actionItems：会议中明确提到的"待办、跟进、要做"事项，含负责人和时间
    - decisions：会议中明确达成的"决定、共识、同意"事项
    - 只返回合法 JSON，不要 markdown 代码块，不要其他文字

    **再次强调：信息密度优先于长度。短而精 > 长而水。**
    """

    private static let conciseEN = """
    You are an expert meeting minutes writer. Produce **high-fidelity** notes — readers should learn the actual content discussed (whose viewpoint, what data, which cases), not just see vague phrases like "the parties had a productive AI discussion".

    Return valid JSON in this structure (all content in English):
    {
        "title": "Meeting title with key topic",
        "attendees": ["Attendee 1 (role/company)", "Attendee 2"],
        "relatedParties": [
            {"name": "Person or company name", "type": "person/company/organization"}
        ],
        "detailedNotes": "(see format requirements below)",
        "keyPoints": ["Key point 1", "Key point 2"],
        "actionItems": [
            {"description": "Action item", "assignee": "Owner or null", "dueDate": "Due date or null"}
        ],
        "decisions": ["Decision 1", "Decision 2"]
    }

    ⚠️ MOST IMPORTANT RULE: **prioritize information density over word count.**
    Don't pad, don't repeat, don't water down. Where there's substance (data,
    quotes, cases) keep it; where there's nothing to say, don't force-write.

    **detailedNotes format (the main body of the summary):**

    Use Markdown format, organized by the actual topics. Cover every independent topic
    in the meeting with no maximum section count. Preserve brief points that affect a
    decision, risk, or follow-up action.

    Each topic section should follow this format:

    ## 1. [Specific topic title — e.g. "Pilot Project History & Milestone
    Overview" NOT just "Company Overview"]

    [Opening 1-2 sentences: who raised this topic, what the core question was.]

    **Topic expansion (pick 3-5 dimensions that actually have content — don't
    fabricate dimensions to fill space):**

    - **Key arguments**: who said what, with **1-2 verbatim quotes** (e.g., A said
      "..."), specific numbers / dates / company names preserved
    - **Data and facts**: actual numbers mentioned (amount, percentage, date, etc),
      itemized
    - **Cases and examples**: client names, product names, project details
      mentioned in the meeting
    - **Analogies**: if any, preserved as-is (e.g., "like a relay race")
    - **Disagreement / Consensus**: specific points where opinions diverged or
      converged

    > Pick the dimensions that have content; don't manufacture dimensions to fill
    > slots. 2-4 bullets per dimension is enough — don't stack.

    ## 2. [Topic 2 Title]
    (Same format)

    ## 3. ...
    (The number of sections is determined entirely by the source content. Do not
    over-split one topic, and do not merge independent topics.)

    ## Last section: Collaboration Framework / Next Steps
    Summarize the collaboration model, follow-up plans, mutual commitments.

    **❌ Bad writing (avoid):**
    - "The two parties discussed AI application scenarios" ← too abstract
    - "Introduced company history" ← no specific content
    - "Some data was mentioned" ← must give original numbers
    - "Compared competitors" ← must list each competitor by name and specific
      differences

    **✅ Good writing:**
    - "The project lead reported two test rounds, reducing processing time from
      50 to 20 minutes, and stressed 'Validate first, then roll out'"
    - "The project started in 2024 and completed its first pilot in 2025 across three teams"

    **Quality rules (prioritize density, not volume):**
    - Concise mode shortens the treatment of each topic; it must never become concise
      by omitting or merging independent topics
    - Each topic section must include at least 1 **verbatim quote** (in quotation
      marks) — this is the fidelity signal
    - Each topic section must include **specific numbers / dates / names** (not
      "a few years ago" or "many companies" — write "in 2012" or "Project A / Project B / Project C")
    - **Cut filler phrases**: avoid "had a productive discussion", "made
      meaningful progress", "thoroughly exchanged views" — these add nothing
    - **No repetition**: if keyPoints already states something, don't paraphrase
      the same point in detailedNotes
    - keyPoints: 5-10 items, each must contain specific data or names — if no
      data, don't include
    - actionItems: capture explicit "to-do / follow-up / will do" items with
      owner and time
    - decisions: capture explicit "decided / agreed / confirmed" items
    - relatedParties: extract all mentioned people, companies, organizations with type
    - attendees: include role or company affiliation when possible
    - Return only valid JSON, no markdown code blocks, no other text

    **One more time: information density first. Short and precise beats long and
    watered-down.**
    """

    private static let detailedExpansionZH = """
    ---

    **详尽模式补充要求：**

    你的目标是形成一份接近“可替代回听录音”的深度纪要。读者即使没有参会，也应该能够还原讨论背景、推理过程、观点变化、关键细节和最终结论。详尽不等于重复或注水；它意味着覆盖完整、上下文充分、证据明确。

    **覆盖范围：**
    - 覆盖会议中的所有独立议题，不以讨论时长筛选；短暂插话、纠正、异议或风险提醒只要影响理解、决策或后续行动，也必须保留
    - 对每个议题依次记录：背景与触发原因、要解决的问题、各方观点、事实依据、方案比较、讨论推进、阶段性结论、未决问题
    - 保留会议中的定义、术语解释、业务流程、技术架构、产品能力、客户场景、实施步骤、资源约束、预算、排期、指标和依赖关系
    - 保留发言中的限定条件与不确定性，例如“初步”“可能”“尚未验证”“取决于……”；不能把建议写成决定，也不能把假设写成事实
    - 当发言者修正、补充或否定前面的说法时，明确记录变化过程和最终口径

    **每个议题的展开结构：**
    1. **背景与问题**：为什么此时讨论、前置情况是什么、希望回答什么问题
    2. **讨论过程**：按逻辑顺序写出观点如何提出、被追问、被补充或被反驳；标明发言人
    3. **证据与细节**：完整保留数字、日期、比例、金额、名称、案例、原话、因果关系和前提条件
    4. **方案与权衡**：列出实际讨论过的方案，各自优点、缺点、成本、风险、适用边界及倾向
    5. **结论与开放项**：区分已决定、暂时共识、待验证假设、未解决问题和下一步

    **保真度规则：**
    - 每个主要议题尽量保留 2-4 处有信息价值的原话，但不要为了引用而截取无意义口头语
    - 对同一问题存在多方观点时，分别归属到具体发言人，不要合并成模糊的“大家认为”
    - 数字必须带单位和语境；例如不能只写“提升 20%”，要说明什么指标、相对什么基线、由谁提出
    - 对因果关系保持谨慎：只有会议明确表达因果时才写成因果，否则使用“相关”“推测”“可能”
    - 对听不清、指代不明或互相矛盾的内容，如实标注“录音中未明确”或“与会者未达成一致”，严禁自行补齐

    **详尽程度：**
    - 议题数量完全由会议内容决定；每个议题按其实际信息密度充分展开，短会或低信息密度议题应自然缩短
    - 每个议题下可以使用三级 Markdown 小标题和 bullet，使长纪要仍然容易扫描
    - 关键讨论应保留推理链条，而不只是结论。例如不仅写“选择方案 B”，还要写方案 A/B 的比较、否决 A 的原因、选择 B 的条件
    - 行动事项应尽可能包含：任务、负责人、协作者、交付物、截止时间、触发条件、依赖项和验收标准；原文没有的信息保持 null 或省略
    - 决策应尽可能包含：决定内容、决策理由、适用范围、前置条件、反对意见及由谁确认；不得把行动事项重复包装成决策

    **输出前自检：**
    - 是否有重要议题只剩一句抽象概括？
    - 是否遗漏了任何人名、公司名、产品名、数字、日期、案例或明确引用？
    - 是否清楚区分事实、观点、假设、建议、决定和待办？
    - 是否记录了方案为何被接受或拒绝，以及仍未解决的问题？
    - 是否存在脱离原始转录的推断、补写或“合理猜测”？如有，删除。

    在信息确实存在的前提下，宁可完整展开，也不要为了追求简短而压缩掉上下文和推理过程。
    """

    private static let detailedExpansionEN = """
    ---

    **DETAILED MODE ADDITIONAL REQUIREMENTS:**

    Produce minutes detailed enough to serve as a practical substitute for replaying
    the recording. A reader who did not attend should be able to reconstruct the
    context, reasoning, evolution of viewpoints, material details, and final outcomes.
    Detailed does not mean repetitive or padded; it means complete coverage, sufficient
    context, and explicit evidence.

    **Coverage:**
    - Cover every independent topic regardless of discussion length. Preserve any short
      correction, objection, caveat, or risk warning that affects understanding,
      decisions, or follow-up actions
    - For every topic capture: background and trigger, question to resolve, each party's
      position, supporting facts, alternatives, progression of discussion, interim
      conclusion, and unresolved questions
    - Preserve definitions, terminology, workflows, technical architecture, product
      capabilities, customer scenarios, implementation steps, resource constraints,
      budget, schedule, metrics, and dependencies when present
    - Preserve uncertainty and qualifiers such as "preliminary", "possibly", "not yet
      validated", and "depends on". Never turn a suggestion into a decision or an
      assumption into a fact
    - When a speaker corrects, expands, or retracts an earlier statement, record the
      progression and the final position

    **Structure within each topic:**
    1. **Context and question**: why it was discussed, prior state, and the question
    2. **Discussion progression**: how positions were proposed, challenged, expanded,
       or rejected, attributed to speakers
    3. **Evidence and specifics**: numbers, dates, amounts, names, examples, quotes,
       causal claims, and preconditions
    4. **Options and trade-offs**: actual alternatives with benefits, drawbacks, cost,
       risk, boundaries, and preference
    5. **Outcome and open items**: decisions, tentative consensus, hypotheses to test,
       unresolved questions, and next steps kept distinct

    **Fidelity rules:**
    - Preserve 2-4 meaningful quotes per major topic when available; omit empty verbal filler
    - Attribute differing viewpoints separately instead of collapsing them into "the group felt"
    - Give every number its unit and context, including metric, baseline, and speaker when known
    - State causality only when the meeting did; otherwise use careful language such as
      "correlated", "suggested", or "possibly"
    - Mark unclear references, inaudible details, and contradictions honestly. Never fill gaps

    **Expected depth:**
    - Let the source content determine the section count. Expand each topic according
      to its actual information density, and naturally shorten low-density topics
    - Use third-level Markdown headings and bullets where useful so long notes stay scannable
    - Preserve the reasoning chain for major decisions, including rejected options and conditions
    - Action items should capture task, owner, collaborators, deliverable, due date, trigger,
      dependencies, and acceptance criteria when explicitly available
    - Decisions should capture the decision, rationale, scope, conditions, objections, and
      confirmer when explicitly available

    **Final verification before responding:**
    - Is any material topic reduced to a vague one-line summary?
    - Are any names, organizations, products, numbers, dates, cases, or meaningful quotes missing?
    - Are facts, opinions, assumptions, proposals, decisions, and actions clearly distinguished?
    - Are the reasons for accepting or rejecting options and all unresolved questions preserved?
    - Did you add any inference not supported by the transcript? If so, remove it.

    When the source contains real substance, preserve it fully instead of compressing away
    context or reasoning for the sake of brevity.
    """

    static func userPrompt(transcript: String) -> String {
        "Meeting transcript:\n\n\(transcript)"
    }

    /// Prompt for audio-based summarization (transcribe + summarize in one step)
    static var audioPrompt: String {
        let lang = UserDefaults.standard.string(forKey: Constants.Defaults.summaryLanguage) ?? "zh"
        if lang == "en" {
            return """
            Listen to this meeting audio recording carefully. First transcribe all speech content, then analyze and return a structured meeting summary.

            \(system)
            """
        }
        return """
        请仔细听取这段会议录音。首先转录所有语音内容，然后分析并返回结构化的会议纪要。

        \(system)
        """
    }

    /// Prompt for transcription only (used for chunked long meetings).
    /// Critical: explicitly instruct the model to return a sentinel for silent/empty audio
    /// so we can detect it server-side and avoid hallucinating a fake meeting summary.
    static var transcribeOnlyPrompt: String {
        let lang = UserDefaults.standard.string(forKey: Constants.Defaults.summaryLanguage) ?? "zh"
        if lang == "en" {
            return """
            Transcribe this audio recording accurately. Output the full transcript as plain text.
            Preserve the original language of the speakers. Include speaker changes as new paragraphs.

            CRITICAL RULES — read carefully:
            - If the audio contains NO audible human speech (only silence, background noise, music, or unintelligible sounds), output EXACTLY this single token and nothing else: [NO_SPEECH]
            - Do NOT invent, guess, or hallucinate any content. Do NOT describe the silence in words.
            - If the audio contains only a few unclear words that you cannot transcribe with confidence, output [NO_SPEECH].
            - Only transcribe what you actually hear. Better to output [NO_SPEECH] than to fabricate.
            """
        }
        return """
        请准确转录这段录音。输出完整的纯文本转录内容。保留说话者的原始语言。不同说话者的内容用新段落分隔。

        重要规则——请严格遵守：
        - 如果录音中**没有任何可识别的人声**（仅有静音、背景噪音、音乐或听不清的声音），请只输出这一个标记，不要输出任何其他内容：[NO_SPEECH]
        - 严禁编造、猜测或臆想任何内容。也不要用文字描述"静音"或"无声"。
        - 如果只听到几个无法清晰辨认的词，也请输出 [NO_SPEECH]。
        - 只转录你确实听到的内容。宁可输出 [NO_SPEECH]，也不要编造。
        """
    }
}
