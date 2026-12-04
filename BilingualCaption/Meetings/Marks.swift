// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

// MARK: - Mark

struct Mark: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var timestampMs: Int64   // 与 NoteSegment.timestampMs 同基（录音经过毫秒）
    var note: String = ""    // 速记，空 = 未补

    var displayTimestamp: String {
        let s = Int(max(0, timestampMs) / 1000)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0
            ? "\(h):\(String(format: "%02d", m)):\(String(format: "%02d", sec))"
            : String(format: "%02d:%02d", m, sec)
    }
}

// MARK: - TranscriptItem

/// 转写流中的元素：段（含原始下标）或标记。
/// 段保留原始 segments 下标，确保搜索跳转的 scrollTo(idx) 锚点不受标记插入影响。
enum TranscriptItem: Identifiable {
    case segment(Int, NoteSegment)
    case mark(Mark)

    var id: String {
        switch self {
        case .segment(let i, _): return "s\(i)"
        case .mark(let m):       return m.id.uuidString
        }
    }
}

// MARK: - interleaveMarks

/// 把标记按时间插入段流（纯函数，可直接单测）。
/// 排序规则：按 timestampMs 升序；同毫秒时标记排在段前（先标后说）。
/// 段的 Int 字段保持原始 segments.enumerated() 下标，供 scrollTo 锚点使用。
func interleaveMarks(segments: [NoteSegment], marks: [Mark]) -> [TranscriptItem] {
    let sortedMarks = marks.sorted { $0.timestampMs < $1.timestampMs }
    var result: [TranscriptItem] = []
    var mi = 0
    for (si, seg) in segments.enumerated() {
        // 插入所有 timestampMs <= seg.timestampMs 的标记（同毫秒时标记先）
        while mi < sortedMarks.count && sortedMarks[mi].timestampMs <= seg.timestampMs {
            result.append(.mark(sortedMarks[mi])); mi += 1
        }
        result.append(.segment(si, seg))
    }
    // 尾部剩余标记（时间晚于最后一段）
    while mi < sortedMarks.count { result.append(.mark(sortedMarks[mi])); mi += 1 }
    return result
}
