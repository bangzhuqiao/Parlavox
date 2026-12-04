// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation

// MARK: - Mirror helpers

private struct TSegment {
    let speaker: String
    let originalText: String
    let translatedText: String?
    let timestampMs: Int64

    init(_ speaker: String, _ text: String, ts: Int64 = 0, translated: String? = nil) {
        self.speaker = speaker; self.originalText = text
        self.translatedText = translated; self.timestampMs = ts
    }

    var displayTimestamp: String {
        let s = Int(max(0, timestampMs) / 1000)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

// MARK: - Mirror isQuestion（单源在 SpeakerStats.swift，测试侧复刻）

private func isQuestion(_ text: String) -> Bool {
    var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return false }
    let stripSet = CharacterSet(charactersIn: "。！!~…")
    while let last = t.last, last.unicodeScalars.allSatisfy({ stripSet.contains($0) }) { t.removeLast() }
    guard let last = t.last else { return false }
    return last == "?" || last == "？" || last == "吗"
}

// MARK: - Mirror buildUnansweredInput

private func buildUnansweredInput(
    segments: [TSegment],
    displayName: (String) -> String = { $0 },
    maxChars: Int = 8000,
    windowSize: Int = 6
) -> String? {
    let segs = segments.filter { !$0.originalText.isEmpty }
    guard !segs.isEmpty else { return nil }

    let questionIndices = segs.indices.filter { isQuestion(segs[$0].originalText) }
    guard !questionIndices.isEmpty else { return nil }

    for w in [windowSize, 3, 1] {
        var ranges = questionIndices.map { i in i...min(i + w, segs.count - 1) }
        var merged: [ClosedRange<Int>] = []
        for r in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, r.lowerBound <= last.upperBound + 1 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else { merged.append(r) }
        }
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

    // 截尾兜底
    var lines: [String] = []
    for i in questionIndices.flatMap({ i in [i, min(i + 1, segs.count - 1)] }) {
        let seg = segs[i]
        lines.append("[\(seg.displayTimestamp)] \(displayName(seg.speaker)): \(seg.originalText)")
    }
    var result = Array(Set(lines)).sorted().joined(separator: "\n")
    if result.count > maxChars { result = String(result.prefix(maxChars)) + "\n...[内容过长已截断]" }
    return result
}

// MARK: - 测试套件

@Suite("buildUnansweredInput")
struct UnansweredInputTests {

    @Test("1. 零问句 → nil")
    func noQuestions() {
        let segs = [TSegment("A", "今天天气很好"), TSegment("B", "是的")]
        #expect(buildUnansweredInput(segments: segs) == nil)
    }

    @Test("2. 单问句：窗口不越数组尾界")
    func singleQuestionWindow() {
        let segs = [TSegment("A", "价格能降吗", ts: 0),   // 问句
                    TSegment("B", "考虑一下", ts: 10_000),
                    TSegment("A", "好的", ts: 20_000)]
        let result = buildUnansweredInput(segments: segs, windowSize: 6)!
        // 窗口应包含问句及后续，不越界
        #expect(result.contains("价格能降吗"))
        #expect(result.contains("考虑一下"))
        #expect(result.contains("好的"))
    }

    @Test("3. 两个相邻问句（间距 < K）：中间段不重复输出")
    func adjacentQuestionsNoDuplicate() {
        let segs = [TSegment("A", "价格能降吗", ts: 0),     // 问句 i=0
                    TSegment("B", "中间回应", ts: 5_000),
                    TSegment("A", "什么时候交付？", ts: 10_000)] // 问句 i=2
        let result = buildUnansweredInput(segments: segs, windowSize: 6)!
        // 中间回应段只出现一次
        let count = result.components(separatedBy: "中间回应").count - 1
        #expect(count == 1)
    }

    @Test("4. 两个远离问句：两段区间各自完整、顺序保持")
    func distantQuestionsOrder() {
        let segs = [TSegment("A", "第一个问题？", ts: 0),
                    TSegment("B", "回应1", ts: 5_000),
                    TSegment("B", "填充1", ts: 10_000),
                    TSegment("B", "填充2", ts: 15_000),
                    TSegment("B", "填充3", ts: 20_000),
                    TSegment("B", "填充4", ts: 25_000),
                    TSegment("B", "填充5", ts: 30_000),
                    TSegment("B", "填充6", ts: 35_000),
                    TSegment("A", "第二个问题？", ts: 40_000),
                    TSegment("B", "回应2", ts: 45_000)]
        let result = buildUnansweredInput(segments: segs, windowSize: 2)!
        let first = result.range(of: "第一个问题")!
        let second = result.range(of: "第二个问题")!
        #expect(first.lowerBound < second.lowerBound)
        #expect(result.contains("回应1"))
        #expect(result.contains("回应2"))
    }

    @Test("5. 显示名映射：原始标签 → 真名出现在输出行")
    func displayNameMapping() {
        let segs = [TSegment("Speaker A", "价格能降吗")]
        let result = buildUnansweredInput(segments: segs, displayName: { _ in "张总" })!
        #expect(result.contains("张总"))
        #expect(!result.contains("Speaker A"))
    }

    @Test("6. 译文不进入输入（无 → 行）")
    func noTranslation() {
        let segs = [TSegment("A", "价格能降吗", ts: 0, translated: "Can the price drop?")]
        let result = buildUnansweredInput(segments: segs)!
        #expect(!result.contains("→"))
        #expect(!result.contains("Can the price drop"))
    }

    @Test("7. 超预算降级：所有问句仍在输出中")
    func budgetDegradation() {
        // 构造 4 个问句，每个后面跟 10 段长文本（总量 > 8000）
        var segs: [TSegment] = []
        for q in 0..<4 {
            segs.append(TSegment("A", "问题\(q)吗", ts: Int64(q * 100_000)))
            for r in 0..<10 {
                segs.append(TSegment("B", String(repeating: "回", count: 200), ts: Int64(q * 100_000 + r * 1000)))
            }
        }
        let result = buildUnansweredInput(segments: segs, maxChars: 2000, windowSize: 6)!
        // 所有问句原文必须在输出中
        for q in 0..<4 { #expect(result.contains("问题\(q)吗")) }
    }

    @Test("8a. ? 结尾被提取")
    func questionMarkExtracted() {
        let segs = [TSegment("A", "价格?")]
        #expect(buildUnansweredInput(segments: segs) != nil)
    }

    @Test("8b. 吗 结尾被提取（isQuestion R1 兜底）")
    func maEndingExtracted() {
        let segs = [TSegment("A", "这个价格还能降吗")]
        #expect(buildUnansweredInput(segments: segs) != nil)
    }
}
