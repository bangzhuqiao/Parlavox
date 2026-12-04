// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

// MARK: - SpeakerStat

struct SpeakerStat: Equatable {
    let speaker: String                   // 显示名（已过 displayName 聚合）
    var totalSeconds: Double              // 发言总时长
    var turnCount: Int                    // 轮次
    var longestMonologueSeconds: Double   // 最长单轮（独白）
    var questionCount: Int                // 提问次数
    var share: Double                     // 占比 0…1（聚合最后一步算）
}

// MARK: - 提问检测（R1/R2）

/// 判断一段文本是否为提问。
/// R1 兜底：剥离尾标点后以 ?/？/吗 结尾计为提问。
/// R2 排除：呢 结尾不计（高频陈述句尾词）。
func isQuestion(_ text: String) -> Bool {
    var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return false }
    // 剥离尾部句读字符（不含 ?/？ 本身）
    let stripSet = CharacterSet(charactersIn: "。！!~…")
    while let last = t.last, last.unicodeScalars.allSatisfy({ stripSet.contains($0) }) {
        t.removeLast()
    }
    guard let last = t.last else { return false }
    return last == "?" || last == "？" || last == "吗"
}

// MARK: - computeSpeakerStats

/// 纯函数——无副作用，可直接单测（参照 interleaveMarks 模式）。
/// turns 非空 → 精确模式（声纹时间区间）；turns 为空 → 近似模式（段间隔估算）。
/// 提问统计永远来自 segments（corrected.json 是 30s 大块，不适合按段计数）。
/// 聚合按显示名做（C3 教训前置）：先按原始标签聚合，再按 displayName 二次合并。
func computeSpeakerStats(
    turns: [SpeakerTurn],
    segments: [NoteSegment],
    meetingDurationSeconds: Int,
    displayName: (String) -> String
) -> (stats: [SpeakerStat], isApproximate: Bool) {

    // ── 一、按原始标签聚合 ─────────────────────────────────────────────

    struct RawStat {
        var totalSeconds: Double = 0
        var turnCount: Int = 0
        var longestMonologue: Double = 0
        var questionCount: Int = 0
    }

    var rawStats: [String: RawStat] = [:]

    if !turns.isEmpty {
        // 精确模式：用声纹时间区间
        for turn in turns {
            let dur = max(0, turn.end - turn.start)
            rawStats[turn.label, default: RawStat()].totalSeconds += dur
            rawStats[turn.label, default: RawStat()].turnCount += 1
            rawStats[turn.label, default: RawStat()].longestMonologue =
                max(rawStats[turn.label]!.longestMonologue, dur)
        }
    } else {
        // 近似模式：段间隔推时长
        let meetingEndMs = Int64(meetingDurationSeconds) * 1000
        for (i, seg) in segments.enumerated() {
            let nextMs = i + 1 < segments.count ? segments[i + 1].timestampMs : meetingEndMs
            let durMs = max(0, nextMs - seg.timestampMs)
            let durSec = Double(durMs) / 1000.0
            rawStats[seg.speaker, default: RawStat()].totalSeconds += durSec
        }
        // 轮次 = 连续同原始标签段合并后的块数（与 mergedBySpeaker 同语义）
        var blocks: [(speaker: String, durationSec: Double)] = []
        for (i, seg) in segments.enumerated() {
            let nextMs = i + 1 < segments.count ? segments[i + 1].timestampMs : meetingEndMs
            let durSec = max(0, Double(nextMs - seg.timestampMs) / 1000.0)
            if let prev = blocks.last, prev.speaker == seg.speaker {
                blocks[blocks.count - 1].durationSec += durSec
            } else {
                blocks.append((seg.speaker, durSec))
            }
        }
        for block in blocks {
            rawStats[block.speaker, default: RawStat()].turnCount += 1
            rawStats[block.speaker, default: RawStat()].longestMonologue =
                max(rawStats[block.speaker]!.longestMonologue, block.durationSec)
        }
    }

    // ── 二、提问统计（永远来自 segments，R1/R2 规则）─────────────────

    for seg in segments {
        if isQuestion(seg.originalText) {
            rawStats[seg.speaker, default: RawStat()].questionCount += 1
        }
    }

    // ── 三、按显示名二次合并 ──────────────────────────────────────────

    var merged: [String: RawStat] = [:]
    for (raw, stat) in rawStats {
        let disp = displayName(raw)
        merged[disp, default: RawStat()].totalSeconds += stat.totalSeconds
        merged[disp, default: RawStat()].turnCount += stat.turnCount
        merged[disp, default: RawStat()].longestMonologue =
            max(merged[disp]!.longestMonologue, stat.longestMonologue)
        merged[disp, default: RawStat()].questionCount += stat.questionCount
    }

    // ── 四、占比 + 排序 ───────────────────────────────────────────────

    let total = merged.values.map(\.totalSeconds).reduce(0, +)
    var result: [SpeakerStat] = merged.map { disp, raw in
        SpeakerStat(
            speaker: disp,
            totalSeconds: raw.totalSeconds,
            turnCount: raw.turnCount,
            longestMonologueSeconds: raw.longestMonologue,
            questionCount: raw.questionCount,
            share: total > 0 ? raw.totalSeconds / total : 0
        )
    }.sorted { $0.totalSeconds > $1.totalSeconds }

    return (result, turns.isEmpty)
}

// MARK: - 时长格式（与 Mark.displayTimestamp 一致）

func formatDuration(_ seconds: Double) -> String {
    let s = Int(max(0, seconds))
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0
        ? "\(h):\(String(format: "%02d", m)):\(String(format: "%02d", sec))"
        : String(format: "%02d:%02d", m, sec)
}
