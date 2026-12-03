import Foundation

// MARK: - 会议聚合根
//
// 一场会议 = 一个自包含 bundle：
//   Application Support/BilingualCaption/meetings/<dirName>/
//     meeting.json     本结构体（元数据 + 状态标志）
//     transcript.json  [NoteSegment] 转写内容（声纹回填后直接改写此文件）
//     audio.wav        录音（从 sessions/ 归档而来）
//     summary.json     [String: String]（SummaryType.rawValue → 总结内容）
//     note.md          用户手记
//
// 旧体系里 sessions/（音频）、notes/（转写+笔记）、BackupView（文件系统扫描）
// 是三个互不相通的世界，sessionPath 从未被传递 → 关联断裂、统计造假。
// 现在一切资产挂在 Meeting 上，文件夹只是可选的组织维度（逻辑标签，不影响存储位置）。

struct Meeting: Identifiable, Codable, Equatable {
    let id: UUID
    var dirName: String            // bundle 目录名（meetings/ 下）
    var title: String
    var date: Date
    var durationSeconds: Int
    var languageMode: String
    var folderId: UUID?            // nil = 未分类；仅逻辑分组
    var tags: [String]
    var isDeleted: Bool
    var deletedAt: Date?
    var hasAudio: Bool
    var hasTranscript: Bool
    var hasSummary: Bool
    var hasUserNote: Bool
    var speakerCalibrated: Bool    // 声纹是否已回填（决定转写视图是否显示"待校准"）
    var source: String             // recording / recovery / file / imported-audio / note-migration
    var segmentCount: Int          // 冗余计数，列表展示不用每次读 transcript.json
    var schemaVersion: Int

    init(
        id: UUID = UUID(),
        dirName: String,
        title: String,
        date: Date,
        durationSeconds: Int,
        languageMode: String,
        folderId: UUID? = nil,
        tags: [String] = [],
        isDeleted: Bool = false,
        deletedAt: Date? = nil,
        hasAudio: Bool = false,
        hasTranscript: Bool = false,
        hasSummary: Bool = false,
        hasUserNote: Bool = false,
        speakerCalibrated: Bool = false,
        source: String = MeetingSource.recording,
        segmentCount: Int = 0,
        schemaVersion: Int = 1
    ) {
        self.id = id
        self.dirName = dirName
        self.title = title
        self.date = date
        self.durationSeconds = durationSeconds
        self.languageMode = languageMode
        self.folderId = folderId
        self.tags = tags
        self.isDeleted = isDeleted
        self.deletedAt = deletedAt
        self.hasAudio = hasAudio
        self.hasTranscript = hasTranscript
        self.hasSummary = hasSummary
        self.hasUserNote = hasUserNote
        self.speakerCalibrated = speakerCalibrated
        self.source = source
        self.segmentCount = segmentCount
        self.schemaVersion = schemaVersion
    }

    static func == (lhs: Meeting, rhs: Meeting) -> Bool { lhs.id == rhs.id }
}

enum MeetingSource {
    static let recording      = "recording"        // 实时录音
    static let recovery       = "recovery"         // 崩溃恢复（checkpoint）
    static let file           = "file"             // 离线转写存入
    static let importedAudio  = "imported-audio"   // 迁移：只有音频没有转写
    static let noteMigration  = "note-migration"   // 迁移：旧笔记（无音频匹配）
}
