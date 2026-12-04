// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

// MARK: - Folder

struct NoteFolder: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var parentId: UUID?
    var isDefault: Bool
    var defaultKey: String?
    let createdAt: Date
    var sortOrder: Int

    static let meetingsId  = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let dictationId = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    static let transcribeId = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    static let minutesId   = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
    static let trashId     = UUID(uuidString: "00000000-0000-0000-0000-000000000099")!  // 虚拟垃圾箱

    static let defaultFolders: [NoteFolder] = [
        NoteFolder(id: meetingsId,   name: "会议录音",   parentId: nil, isDefault: true, defaultKey: "meetings",   createdAt: Date(), sortOrder: 0),
        NoteFolder(id: minutesId,    name: "会议纪要",   parentId: nil, isDefault: true, defaultKey: "minutes",    createdAt: Date(), sortOrder: 1),
        NoteFolder(id: dictationId,  name: "听写记录", parentId: nil, isDefault: true, defaultKey: "dictation",  createdAt: Date(), sortOrder: 1),
        NoteFolder(id: transcribeId, name: "文件转写", parentId: nil, isDefault: true, defaultKey: "transcribe", createdAt: Date(), sortOrder: 2),
    ]
}

// MARK: - Bilingual Segment

struct NoteSegment: Codable {
    var timestampMs: Int64
    var speaker: String
    var originalText: String
    var translatedText: String?

    var displayTimestamp: String {
        let totalSec = Int(max(0, timestampMs) / 1000)
        let m = totalSec / 60; let s = totalSec % 60
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - Note

struct AppNote: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    let date: Date
    var folderId: UUID?
    var segments: [NoteSegment]
    var aiSummary: String?
    var tags: [String]
    var durationSeconds: Int
    var languageMode: String
    var sessionPath: String?
    var isDeleted: Bool = false
    var deletedAt: Date? = nil

    func toMarkdown() -> String {
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd HH:mm"
        let dateStr = fmt.string(from: date)
        let durStr = String(format: "%d:%02d", durationSeconds / 60, durationSeconds % 60)
        let spk = Array(Set(segments.map(\.speaker))).sorted().joined(separator: ", ")

        var md = "# \(title)\n\n"
        md += "**日期：** \(dateStr)  |  **时长：** \(durStr)  |  **语言：** \(languageMode)  |  **说话人：** \(spk.isEmpty ? "未知" : spk)\n\n"
        if let summary = aiSummary, !summary.isEmpty { md += "## AI 总结\n\n\(summary)\n\n" }
        md += "---\n\n"
        for seg in segments {
            md += "### \(seg.displayTimestamp) — \(seg.speaker)\n\n"
            md += "> **原文：** \(seg.originalText)\n"
            if let t = seg.translatedText, !t.isEmpty { md += "> **译文：** \(t)\n" }
            md += "\n"
        }
        return md
    }

    var snippet: String { segments.first?.originalText ?? "" }

    static func == (lhs: AppNote, rhs: AppNote) -> Bool { lhs.id == rhs.id }
}

// MARK: - 按发言人整理（讲话块合并）

extension Array where Element == NoteSegment {
    /// 连续同说话人的相邻段合并为一段（一人一段）。
    /// 时间戳取首段起点；文本拼接 CJK 直连、英文补空格。
    /// 说话人标签以笔记现有数据为准：声纹已回填 → 按真实说话人合并；
    /// 未回填 → 按启发式标签（或"我/对方"）合并。
    func mergedBySpeaker() -> [NoteSegment] {
        var out: [NoteSegment] = []
        for seg in self {
            if var last = out.last, last.speaker == seg.speaker {
                last.originalText = Self.joinNoteTexts(last.originalText, seg.originalText)
                if let t = seg.translatedText, !t.isEmpty {
                    last.translatedText = Self.joinNoteTexts(last.translatedText ?? "", t)
                }
                out[out.count - 1] = last
            } else {
                out.append(seg)
            }
        }
        return out
    }

    /// 段间拼接：任一端是 CJK 就直接相连，否则补空格（英文单词不能粘一起）
    private static func joinNoteTexts(_ a: String, _ b: String) -> String {
        guard let last = a.last, let first = b.first else { return a + b }
        if isCJKChar(last) || isCJKChar(first) { return a + b }
        return a + " " + b
    }

    private static func isCJKChar(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { s in
            (0x4E00...0x9FFF).contains(s.value) ||    // CJK 统一表意文字
            (0x3000...0x303F).contains(s.value) ||    // 中文标点（。，、？！）
            (0xFF00...0xFFEF).contains(s.value)       // 全角字符
        }
    }
}
