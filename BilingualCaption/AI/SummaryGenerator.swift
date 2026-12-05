// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

// MARK: - 总结类型

enum SummaryType: String, CaseIterable {
    case brief      = "一句话简报"
    case structured = "结构化总结"
    case minutes    = "会议纪要"
    case analysis   = "深度分析"
    case sales      = "销售复盘"
    case unanswered = "未回答问题"

    var prompt: String {
        switch self {
        case .brief:
            return "用一两句话总结以下会议的核心结论和最重要决定："
        case .structured:
            return "请结构化总结以下会议内容，包含：\n1. 核心议题\n2. 主要结论\n3. 待跟进事项（责任人/时间节点）\n4. 关键数据："
        case .minutes:
            return "请生成以下会议的正式会议纪要，格式包含：\n- 会议概要\n- 参会人（根据说话人标注）\n- 议题讨论\n- 决议事项\n- 下一步行动："
        case .analysis:
            return "请深度分析以下会议内容，包含：\n- 情感倾向与各方立场\n- 潜在风险点\n- 关键信息提取\n- 建议："
        case .sales:
            return "请按销售视角（SPIN 框架）分析以下会议，提取：\n- 客户痛点（Situation/Problem）\n- 隐含需求（Implication）\n- 客户期望（Need-payoff）\n- 下一步销售建议："
        case .unanswered:
            return """
            请从以下会议对话摘录中找出「未得到实质性回答」的提问。
            判断标准：
            - 后续对话中有人针对该问题给出了实质性回答 → 已回答（不列出）
            - 无人回应、被岔开话题、或回答明显敷衍/不充分 → 未回答（列出）
            输出格式（Markdown 无序列表）：
            - **问**：[问题原文或忠实摘要]（[提问人] [时间戳]）→ 现状：[未回应 / 被岔开 / 回答不充分：一句话说明]
            若所有提问均已得到实质性回答，只输出一行：所有提问均已得到回应。
            不要输出清单之外的内容：
            """
        }
    }

    var icon: String {
        switch self {
        case .brief:       return "text.quote"
        case .structured:  return "list.bullet.rectangle"
        case .minutes:     return "doc.text"
        case .analysis:    return "magnifyingglass"
        case .sales:       return "chart.bar.xaxis"
        case .unanswered:  return "questionmark.bubble"
        }
    }
}

// MARK: - 未回答问题专用输入组装（纯函数，可镜像测试）

/// 以每个检测到的问句为锚点，携带后续最多 windowSize 段回应窗口。
/// 相邻/重叠区间合并，优先保住全部问句；超预算时缩窗口不砍问题。
/// 零问句返回 nil（调用方提示"未检测到提问"，不调模型、不落盘）。
/// 注：isQuestion 来自 SpeakerStats.swift，禁止在此复制实现。
func buildUnansweredInput(
    segments: [NoteSegment],
    displayName: (String) -> String,
    maxChars: Int = 8000,
    windowSize: Int = 6
) -> String? {
    // 过滤空段（与 transcript(for:) 一致）
    let segs = segments.filter { !$0.originalText.isEmpty }
    guard !segs.isEmpty else { return nil }

    // 找全部问句下标
    let questionIndices = segs.indices.filter { isQuestion(segs[$0].originalText) }
    guard !questionIndices.isEmpty else { return nil }

    // 公用：构建并合并区间（主循环和兜底都调此函数，消除重复段）
    func mergedRanges(windowSize w: Int) -> [ClosedRange<Int>] {
        var merged: [ClosedRange<Int>] = []
        for r in questionIndices.map({ i in i...min(i + w, segs.count - 1) })
                                 .sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, r.lowerBound <= last.upperBound + 1 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else { merged.append(r) }
        }
        return merged
    }

    // 拼行（只含原文，不含译文；全部过 displayName）
    func renderLines(ranges: [ClosedRange<Int>]) -> String {
        ranges.flatMap { $0 }.map { i -> String in
            "[\(segs[i].displayTimestamp)] \(displayName(segs[i].speaker)): \(segs[i].originalText)"
        }.joined(separator: "\n")
    }

    // 逐步缩小窗口直到满足预算（优先保住全部问句）
    for w in [windowSize, 3, 1] {
        let result = renderLines(ranges: mergedRanges(windowSize: w))
        if result.count <= maxChars { return result }
    }

    // 仍超预算：窗口=0（只问句行本身），合并后截尾
    var result = renderLines(ranges: mergedRanges(windowSize: 0))
    if result.count > maxChars {
        result = String(result.prefix(maxChars)) + "\n...[内容过长已截断]"
    }
    return result
}

// MARK: - 客户洞察纯函数（mirror 测试覆盖）

/// 提示词渲染：{客户} → customerName；{输入} → input（含则替换，否则末尾追加）。
/// body 空白时回退出厂模板 body，避免空提示词发出请求。
func renderInsightPrompt(templateBody: String, customerName: String, input: String) -> String {
    let body = templateBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? InsightTemplate.factoryBody : templateBody
    var result = body.replacingOccurrences(of: "{客户}", with: customerName)
    if result.contains("{输入}") {
        result = result.replacingOccurrences(of: "{输入}", with: input)
    } else {
        result += "\n\n---\n\n\(input)"
    }
    return result
}

/// 完整签名 = base 签名 + 模板内容哈希（切换模板即失配）。
func insightFullSignature(base: String, templateBody: String) -> String {
    base + "|tpl:" + String(stableHash(templateBody))
}

/// FNV-1a 64 位稳定哈希。禁止用内置 hash（进程间随机，B4 教训）。
func stableHash(_ s: String) -> UInt64 {
    var h: UInt64 = 14695981039346656037
    for b in s.utf8 { h ^= UInt64(b); h = h &* 1099511628211 }
    return h
}

/// 输入签名：会议 id 升序 + 各会议总结内容哈希。内容变化即失配。
func customerInsightSignature(meetings: [Meeting], summariesByMeeting: [UUID: [String: String]]) -> String {
    meetings.map(\.id).sorted { $0.uuidString < $1.uuidString }.map { id in
        let summaries = summariesByMeeting[id] ?? [:]
        let content = summaries.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined()
        return "\(id.uuidString):\(stableHash(content))"
    }.joined(separator: ",")
}

/// 聚合输入组装：按日期倒序，单场封顶 perMeetingCap 字，总计封顶 maxChars 丢最旧保最新。
/// 全部会议均无总结 → nil。
func buildCustomerInsightInput(
    customerName: String,
    meetings: [Meeting],
    summariesByMeeting: [UUID: [String: String]],
    perMeetingCap: Int = 3000,
    maxChars: Int = 12000
) -> String? {
    let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
    let sorted = meetings.sorted { $0.date > $1.date }
    var blocks: [String] = []
    for m in sorted {
        guard let summaries = summariesByMeeting[m.id], !summaries.isEmpty else { continue }
        let body = summaries.sorted { $0.key < $1.key }.map { "【\($0.key)】\($0.value)" }.joined(separator: "\n")
        var block = "## \(m.title)（\(fmt.string(from: m.date))）\n\(body)"
        if block.count > perMeetingCap { block = String(block.prefix(perMeetingCap)) + "...[截断]" }
        blocks.append(block)
    }
    guard !blocks.isEmpty else { return nil }
    // 丢最旧（尾部）保最新
    var result = blocks.joined(separator: "\n\n")
    while result.count > maxChars && blocks.count > 1 {
        blocks.removeLast()
        result = blocks.joined(separator: "\n\n")
    }
    if result.count > maxChars { result = String(result.prefix(maxChars)) + "\n...[超预算截断]" }
    return result
}

// MARK: - 总结生成器（单例）
//
// 原来是独立的「AI 总结」导航页：在 A 页面选会议、生成，结果存成另一篇笔记——
// 同一会议出现"转写笔记 + 总结笔记"两个实体，内容同源却割裂。
// 现在生成能力下沉到会议详情的「总结」Tab：选类型 → 生成 → 自动写进本场会议
// bundle 的 summary.json。单例保证切 Tab、切窗口时生成任务不丢。

@MainActor
final class SummaryGenerator: ObservableObject {
    static let shared = SummaryGenerator()

    @Published var ollamaAvailable = false
    @Published var generatingId: UUID? = nil            // 正在生成的会议 id
    @Published var generatingCustomerId: UUID? = nil    // 正在生成洞察的客户 id
    @Published var errorMessages: [UUID: String] = [:]

    func checkOllama() async {
        let url = await OllamaSettingsManager.shared.endpointURL
        guard let u = URL(string: "\(url)/api/tags") else { return }
        let req = URLRequest(url: u, timeoutInterval: 3)
        ollamaAvailable = (try? await URLSession.shared.data(for: req)) != nil
    }

    /// 会议的转写文本（原文 + 译文）。
    /// 每次生成前现读现拼，不做缓存——声纹回填会改写 transcript.json，
    /// 缓存会让"重新生成"用到回填前的旧说话人标签（v2 评审发现）
    func transcript(for meeting: Meeting) -> String? {
        let segs = MeetingLibrary.shared.loadTranscript(meetingId: meeting.id)
            .filter { !$0.originalText.isEmpty }
        guard !segs.isEmpty else { return nil }
        return segs.map { seg in
            var line = "[\(seg.displayTimestamp)] \(meeting.displaySpeaker(seg.speaker)): \(seg.originalText)"
            if let t = seg.translatedText, !t.isEmpty { line += "\n  → \(t)" }
            return line
        }.joined(separator: "\n")
    }

    /// 生成总结并自动写进会议 bundle（summary.json[type]），会议详情「总结」Tab 立即可见
    func generate(meeting: Meeting, type: SummaryType) async {
        guard ollamaAvailable else {
            errorMessages[meeting.id] = "Ollama 未运行，请先执行 ollama serve"
            return
        }
        guard let transcript = transcript(for: meeting), !transcript.isEmpty else {
            errorMessages[meeting.id] = "此会议没有转写内容（segments 为空）"
            return
        }

        generatingId = meeting.id
        errorMessages[meeting.id] = nil

        let maxChars = 8000
        let input: String
        if type == .unanswered {
            // 问句锚点组装：每个问句 + 后续窗口，超预算缩窗口不砍问题
            let rawSegs = MeetingLibrary.shared.loadTranscript(meetingId: meeting.id)
                .filter { !$0.originalText.isEmpty }
            guard let q = buildUnansweredInput(
                segments: rawSegs,
                displayName: meeting.displaySpeaker,
                maxChars: maxChars
            ) else {
                // 零问句：提前复位后返回（提醒：generatingId 已置位，必须复位）
                generatingId = nil
                errorMessages[meeting.id] = "本场会议未检测到提问（? / ？ / 吗 结尾的句子）"
                return
            }
            input = q
        } else {
            input = transcript.count > maxChars
                ? String(transcript.prefix(maxChars)) + "\n...[内容过长已截断]"
                : transcript
        }

        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd HH:mm"
        let prompt = """
        \(type.prompt)

        会议标题：\(meeting.title)
        日期：\(fmt.string(from: meeting.date))
        时长：\(meeting.durationSeconds / 60)分钟
        语言模式：\(meeting.languageMode)

        ---

        \(input)
        """

        if let content = await ollamaChat(prompt: prompt) {
            MeetingLibrary.shared.saveSummary(meetingId: meeting.id, type: type.rawValue, content: content)
        } else {
            errorMessages[meeting.id] = "网络请求失败，请检查 Ollama 是否运行"
        }
        generatingId = nil
    }

    // MARK: - 客户洞察生成

    /// C1：isRecording 由视图层传入（ASREngineManager 不是单例，不能在此直接访问）
    func generateCustomerInsight(customer: Customer, isRecording: Bool) async {
        guard ollamaAvailable else {
            errorMessages[customer.id] = "Ollama 未运行，请先执行 ollama serve"; return
        }
        guard !isRecording else {
            errorMessages[customer.id] = "录音进行中，结束后再生成"; return
        }

        let meetings = MeetingLibrary.shared.meetings.filter { $0.customerId == customer.id && !$0.isDeleted }
        let summariesByMeeting = Dictionary(uniqueKeysWithValues: meetings.map {
            ($0.id, MeetingLibrary.shared.loadSummaries(meetingId: $0.id))
        })
        guard let input = buildCustomerInsightInput(
            customerName: customer.name,
            meetings: meetings,
            summariesByMeeting: summariesByMeeting
        ) else {
            errorMessages[customer.id] = "该客户还没有可聚合的会议总结"; return
        }

        generatingCustomerId = customer.id
        errorMessages[customer.id] = nil

        let settings = InsightSettings.shared
        let tpl = settings.activeTemplate
        let prompt = renderInsightPrompt(templateBody: tpl.body, customerName: customer.name, input: input)

        if let content = await ollamaChat(prompt: prompt,
                                          model: settings.effectiveModel,
                                          numPredict: settings.numPredict) {
            let baseSig = customerInsightSignature(meetings: meetings, summariesByMeeting: summariesByMeeting)
            let sig = insightFullSignature(base: baseSig, templateBody: tpl.body)
            CustomerLibrary.shared.saveInsight(
                CustomerInsight(signature: sig, content: content, generatedAt: Date()),
                for: customer.id
            )
        } else {
            errorMessages[customer.id] = "网络请求失败，请检查 Ollama 是否运行"
        }
        generatingCustomerId = nil
    }

    // MARK: - 共用 Ollama 网络层

    private func ollamaChat(prompt: String, model: String? = nil, numPredict: Int = 1200) async -> String? {
        let body: [String: Any] = [
            "model": model ?? OllamaSettingsManager.shared.selectedModel,
            "stream": false,
            "think": false,
            "messages": [
                ["role": "system", "content": "你是一个专业的会议记录助手，擅长从会议转写中提炼关键信息。请用中文回答。"],
                ["role": "user",   "content": prompt]
            ],
            "options": ["temperature": 0.3, "num_predict": numPredict]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let url  = URL(string: OllamaSettingsManager.shared.chatEndpoint) else { return nil }

        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let apiKey = OllamaSettingsManager.shared.apiKey
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        req.httpBody = data

        guard let (resp, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: resp) as? [String: Any] else { return nil }
        guard (json["error"] as? String) == nil else { return nil }
        guard var content = (json["message"] as? [String: Any])?["content"] as? String else { return nil }

        for (open, close) in [("<think>", "</think>"), ("[thinking]", "[/thinking]")] {
            if let e = content.range(of: close) {
                content = String(content[e.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if content.hasPrefix(open) {
                content = ""
            }
        }
        return content.isEmpty ? nil : content
    }
}
