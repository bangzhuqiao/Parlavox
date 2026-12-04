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

    // 尝试逐渐缩小窗口直到满足预算
    for w in [windowSize, 3, 1] {
        // 构建区间并合并重叠
        var ranges: [ClosedRange<Int>] = questionIndices.map { i in
            i...min(i + w, segs.count - 1)
        }
        // 合并相邻/重叠区间
        var merged: [ClosedRange<Int>] = []
        for r in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, r.lowerBound <= last.upperBound + 1 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }

        // 拼装行（只含原文，不含译文；全部过 displayName）
        var lines: [String] = []
        for range in merged {
            for i in range {
                let seg = segs[i]
                lines.append("[\(seg.displayTimestamp)] \(displayName(seg.speaker)): \(seg.originalText)")
            }
        }
        let result = lines.joined(separator: "\n")
        if result.count <= maxChars { return result }
    }

    // 仍超预算：截尾，但确保所有问句行保留
    var lines: [String] = []
    for range in questionIndices.map({ i -> ClosedRange<Int> in i...min(i + 1, segs.count - 1) }) {
        for i in range {
            let seg = segs[i]
            lines.append("[\(seg.displayTimestamp)] \(displayName(seg.speaker)): \(seg.originalText)")
        }
    }
    var result = lines.joined(separator: "\n")
    if result.count > maxChars {
        result = String(result.prefix(maxChars)) + "\n...[内容过长已截断]"
    }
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
    @Published var generatingId: UUID? = nil        // 正在生成的会议 id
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

        let body: [String: Any] = [
            "model": OllamaSettingsManager.shared.selectedModel,
            "stream": false,
            "think": false,
            "messages": [
                ["role": "system", "content": "你是一个专业的会议记录助手，擅长从会议转写中提炼关键信息。请用中文回答。"],
                ["role": "user",   "content": prompt]
            ],
            "options": ["temperature": 0.3, "num_predict": 1200]
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let url  = URL(string: OllamaSettingsManager.shared.chatEndpoint) else {
            generatingId = nil
            errorMessages[meeting.id] = "Ollama 配置错误"
            return
        }

        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let apiKey = OllamaSettingsManager.shared.apiKey
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        req.httpBody = data

        guard let (resp, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: resp) as? [String: Any] else {
            generatingId = nil
            errorMessages[meeting.id] = "网络请求失败，请检查 Ollama 是否运行"
            return
        }

        if let err = json["error"] as? String {
            generatingId = nil
            errorMessages[meeting.id] = "Ollama 错误：\(err)"
            return
        }

        guard var content = (json["message"] as? [String: Any])?["content"] as? String else {
            generatingId = nil
            errorMessages[meeting.id] = "响应格式错误（无 message.content）"
            return
        }

        // 去掉思考标签
        for (open, close) in [("<think>", "</think>"), ("[thinking]", "[/thinking]")] {
            if let e = content.range(of: close) {
                content = String(content[e.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if content.hasPrefix(open) {
                content = ""
            }
        }

        generatingId = nil
        // 自动保存进本场会议的 bundle：总结是会议的视图，不是独立实体
        MeetingLibrary.shared.saveSummary(meetingId: meeting.id, type: type.rawValue, content: content)
    }
}
