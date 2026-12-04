// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation

// MARK: - Mirror types

private struct TSpeakerTurn {
    let label: String; let start: Double; let end: Double
}

private struct TSegment {
    let speaker: String; let originalText: String; let timestampMs: Int64
}

private struct TSpeakerStat: Equatable {
    let speaker: String
    var totalSeconds: Double
    var turnCount: Int
    var longestMonologue: Double
    var questionCount: Int
    var share: Double
}

// MARK: - Mirror isQuestion

private func isQuestion(_ text: String) -> Bool {
    var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return false }
    let stripSet = CharacterSet(charactersIn: "。！!~…")
    while let last = t.last, last.unicodeScalars.allSatisfy({ stripSet.contains($0) }) { t.removeLast() }
    guard let last = t.last else { return false }
    return last == "?" || last == "？" || last == "吗"
}

// MARK: - Mirror computeSpeakerStats

private func compute(
    turns: [TSpeakerTurn],
    segments: [TSegment],
    meetingDurationSeconds: Int,
    displayName: (String) -> String = { $0 }
) -> (stats: [TSpeakerStat], isApproximate: Bool) {

    struct Raw { var total: Double = 0; var turns: Int = 0; var longest: Double = 0; var q: Int = 0 }
    var raw: [String: Raw] = [:]

    if !turns.isEmpty {
        for t in turns {
            let d = max(0, t.end - t.start)
            raw[t.label, default: Raw()].total += d
            raw[t.label, default: Raw()].turns += 1
            raw[t.label, default: Raw()].longest = max(raw[t.label]!.longest, d)
        }
    } else {
        let endMs = Int64(meetingDurationSeconds) * 1000
        for (i, seg) in segments.enumerated() {
            let nxt = i + 1 < segments.count ? segments[i+1].timestampMs : endMs
            raw[seg.speaker, default: Raw()].total += max(0, Double(nxt - seg.timestampMs) / 1000.0)
        }
        // 轮次
        var blocks: [(String, Double)] = []
        for (i, seg) in segments.enumerated() {
            let nxt = Int64(meetingDurationSeconds) * 1000
            let next = i + 1 < segments.count ? segments[i+1].timestampMs : nxt
            let d = max(0, Double(next - seg.timestampMs) / 1000.0)
            if blocks.last?.0 == seg.speaker { blocks[blocks.count-1].1 += d }
            else { blocks.append((seg.speaker, d)) }
        }
        for b in blocks {
            raw[b.0, default: Raw()].turns += 1
            raw[b.0, default: Raw()].longest = max(raw[b.0]!.longest, b.1)
        }
    }

    for seg in segments {
        if isQuestion(seg.originalText) { raw[seg.speaker, default: Raw()].q += 1 }
    }

    // 显示名合并
    var merged: [String: Raw] = [:]
    for (r, v) in raw {
        let d = displayName(r)
        merged[d, default: Raw()].total += v.total
        merged[d, default: Raw()].turns += v.turns
        merged[d, default: Raw()].longest = max(merged[d]!.longest, v.longest)
        merged[d, default: Raw()].q += v.q
    }

    let total = merged.values.map(\.total).reduce(0, +)
    let result = merged.map { d, v in
        TSpeakerStat(speaker: d, totalSeconds: v.total, turnCount: v.turns,
                     longestMonologue: v.longest, questionCount: v.q,
                     share: total > 0 ? v.total / total : 0)
    }.sorted { $0.totalSeconds > $1.totalSeconds }

    return (result, turns.isEmpty)
}

// MARK: - 1-3 精确模式

@Suite("精确模式")
struct ExactModeTests {

    @Test("两人占比之和 ≈ 1.0")
    func twoPersonShareSum() {
        let turns = [TSpeakerTurn(label: "A", start: 0, end: 30),
                     TSpeakerTurn(label: "B", start: 30, end: 70)]
        let (stats, approx) = compute(turns: turns, segments: [], meetingDurationSeconds: 70)
        #expect(!approx)
        let sum = stats.map(\.share).reduce(0, +)
        #expect(abs(sum - 1.0) < 0.001)
    }

    @Test("最长独白 = 单轮最大值")
    func longestMonologue() {
        let turns = [TSpeakerTurn(label: "A", start: 0, end: 10),
                     TSpeakerTurn(label: "A", start: 10, end: 50),
                     TSpeakerTurn(label: "B", start: 50, end: 60)]
        let (stats, _) = compute(turns: turns, segments: [], meetingDurationSeconds: 60)
        let a = stats.first { $0.speaker == "A" }!
        #expect(abs(a.longestMonologue - 40) < 0.001)
    }

    @Test("轮次 = turns 条数（同标签多轮各计一次）")
    func turnCount() {
        let turns = [TSpeakerTurn(label: "A", start: 0, end: 5),
                     TSpeakerTurn(label: "B", start: 5, end: 10),
                     TSpeakerTurn(label: "A", start: 10, end: 20)]
        let (stats, _) = compute(turns: turns, segments: [], meetingDurationSeconds: 20)
        #expect(stats.first { $0.speaker == "A" }?.turnCount == 2)
        #expect(stats.first { $0.speaker == "B" }?.turnCount == 1)
    }
}

// MARK: - 4-6 近似模式

@Suite("近似模式")
struct ApproximateModeTests {

    @Test("空 turns → isApproximate == true，段间隔推时长")
    func approximateFlag() {
        let segs = [TSegment(speaker: "A", originalText: "", timestampMs: 0),
                    TSegment(speaker: "B", originalText: "", timestampMs: 30_000)]
        let (_, approx) = compute(turns: [], segments: segs, meetingDurationSeconds: 60)
        #expect(approx)
    }

    @Test("末段时长用会议时长兜底")
    func lastSegmentFallback() {
        let segs = [TSegment(speaker: "A", originalText: "", timestampMs: 0),
                    TSegment(speaker: "A", originalText: "", timestampMs: 50_000)]
        let (stats, _) = compute(turns: [], segments: segs, meetingDurationSeconds: 60)
        // A: 0→50s(50s) + 50→60s(10s) = 60s total
        #expect(abs(stats[0].totalSeconds - 60) < 0.1)
    }

    @Test("连续同标签 3 段 → 1 轮")
    func consecutiveSameLabelOneTurn() {
        let segs = [TSegment(speaker: "A", originalText: "", timestampMs: 0),
                    TSegment(speaker: "A", originalText: "", timestampMs: 10_000),
                    TSegment(speaker: "A", originalText: "", timestampMs: 20_000)]
        let (stats, _) = compute(turns: [], segments: segs, meetingDurationSeconds: 30)
        #expect(stats[0].turnCount == 1)
    }
}

// MARK: - 7-9 提问检测

@Suite("提问检测")
struct QuestionTests {

    @Test("? 计数")
    func questionMark() { #expect(isQuestion("你确定?")) }

    @Test("？ 计数")
    func questionMarkFull() { #expect(isQuestion("你确定？")) }

    @Test("尾部空白先 trim")
    func trailingWhitespace() { #expect(isQuestion("你确定？  ")) }

    @Test("吗 结尾计数（R1 兜底）")
    func maEnding() { #expect(isQuestion("你确定吗")) }

    @Test("吗。 计数（尾标点剥离 R1）")
    func maDotEnding() { #expect(isQuestion("你确定吗。")) }

    @Test("什么？！ 计数（剥叹号后见？）")
    func questionExclamation() { #expect(isQuestion("什么？！")) }

    @Test("呢 结尾不计数（R2）")
    func neEnding() { #expect(!isQuestion("正在讨论呢")) }

    @Test("好吧 不计数")
    func normalEnding() { #expect(!isQuestion("好吧")) }
}

// MARK: - 10 显示名合并

@Suite("显示名合并")
struct DisplayNameMergeTests {

    @Test("两个原始标签映射同名 → 合并为一行")
    func twoLabelsOneName() {
        let turns = [TSpeakerTurn(label: "Speaker A", start: 0, end: 30),
                     TSpeakerTurn(label: "Speaker B", start: 30, end: 60)]
        let display: (String) -> String = { _ in "张总" }
        let (stats, _) = compute(turns: turns, segments: [], meetingDurationSeconds: 60, displayName: display)
        #expect(stats.count == 1)
        #expect(stats[0].speaker == "张总")
        #expect(abs(stats[0].totalSeconds - 60) < 0.1)
        #expect(stats[0].turnCount == 2)
    }
}

// MARK: - 11-12 单人 & 防御

@Suite("边界情况")
struct EdgeCaseTests {

    @Test("单人会议占比 = 1.0")
    func singlePersonShare() {
        let turns = [TSpeakerTurn(label: "A", start: 0, end: 60)]
        let (stats, _) = compute(turns: turns, segments: [], meetingDurationSeconds: 60)
        #expect(stats.count == 1)
        #expect(abs(stats[0].share - 1.0) < 0.001)
    }

    @Test("乱序时间戳产生负时长 → clamp 为 0")
    func negativeClamp() {
        let segs = [TSegment(speaker: "A", originalText: "", timestampMs: 50_000),
                    TSegment(speaker: "A", originalText: "", timestampMs: 10_000)] // 乱序
        let (stats, _) = compute(turns: [], segments: segs, meetingDurationSeconds: 60)
        #expect(stats[0].totalSeconds >= 0)
    }
}
