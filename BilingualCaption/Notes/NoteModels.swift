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
