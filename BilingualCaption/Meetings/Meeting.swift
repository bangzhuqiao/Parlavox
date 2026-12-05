// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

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
    var customerId: UUID?          // nil = 未关联客户；仅逻辑关联
    var presetId: String?          // nil = 旧数据，按"zh"解释（decodeIfPresent 铁律）
    var tags: [String]
    var isDeleted: Bool
    var deletedAt: Date?
    var hasAudio: Bool
    var hasTranscript: Bool
    var hasSummary: Bool
    var hasUserNote: Bool
    var speakerCalibrated: Bool    // 声纹是否已回填（决定转写视图是否显示"待校准"）
    var hasCorrected: Bool         // 是否已生成离线校正版（bundle 内 corrected.json）
    var source: String             // recording / recovery / file / imported-audio / note-migration
    var segmentCount: Int          // 冗余计数，列表展示不用每次读 transcript.json
    var schemaVersion: Int
    var speakerNames: [String: String]  // 原始标签 → 显示名（mapping 在 meeting.json，不动段数据）
    var marksCount: Int                 // 冗余计数，列表徽章不用每次读 marks.json（⑧）

    /// 唯一映射出口：所有显示/导出/prompt 一律走这里，原始标签兜底原值
    func displaySpeaker(_ raw: String) -> String { speakerNames[raw] ?? raw }

    init(
        id: UUID = UUID(),
        dirName: String,
        title: String,
        date: Date,
        durationSeconds: Int,
        languageMode: String,
        folderId: UUID? = nil,
        customerId: UUID? = nil,
        tags: [String] = [],
        isDeleted: Bool = false,
        deletedAt: Date? = nil,
        hasAudio: Bool = false,
        hasTranscript: Bool = false,
        hasSummary: Bool = false,
        hasUserNote: Bool = false,
        speakerCalibrated: Bool = false,
        hasCorrected: Bool = false,
        source: String = MeetingSource.recording,
        segmentCount: Int = 0,
        schemaVersion: Int = 1,
        speakerNames: [String: String] = [:],
        marksCount: Int = 0
    ) {
        self.id = id
        self.dirName = dirName
        self.title = title
        self.date = date
        self.durationSeconds = durationSeconds
        self.languageMode = languageMode
        self.folderId = folderId
        self.customerId = customerId
        self.tags = tags
        self.isDeleted = isDeleted
        self.deletedAt = deletedAt
        self.hasAudio = hasAudio
        self.hasTranscript = hasTranscript
        self.hasSummary = hasSummary
        self.hasUserNote = hasUserNote
        self.speakerCalibrated = speakerCalibrated
        self.hasCorrected = hasCorrected
        self.source = source
        self.segmentCount = segmentCount
        self.schemaVersion = schemaVersion
        self.speakerNames  = speakerNames
        self.marksCount    = marksCount
    }

    // 自定义解码：hasCorrected 是后加字段，旧 meeting.json 没有它，
    // 用 decodeIfPresent 兜底 false，避免老数据解码失败
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id              = try c.decode(UUID.self, forKey: .id)
        dirName         = try c.decode(String.self, forKey: .dirName)
        title           = try c.decode(String.self, forKey: .title)
        date            = try c.decode(Date.self, forKey: .date)
        durationSeconds = try c.decode(Int.self, forKey: .durationSeconds)
        languageMode    = try c.decode(String.self, forKey: .languageMode)
        folderId        = try c.decodeIfPresent(UUID.self, forKey: .folderId)
        customerId      = try c.decodeIfPresent(UUID.self, forKey: .customerId)
        presetId        = try c.decodeIfPresent(String.self, forKey: .presetId)
        tags            = try c.decode([String].self, forKey: .tags)
        isDeleted       = try c.decode(Bool.self, forKey: .isDeleted)
        deletedAt       = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        hasAudio        = try c.decode(Bool.self, forKey: .hasAudio)
        hasTranscript   = try c.decode(Bool.self, forKey: .hasTranscript)
        hasSummary      = try c.decode(Bool.self, forKey: .hasSummary)
        hasUserNote     = try c.decode(Bool.self, forKey: .hasUserNote)
        speakerCalibrated = try c.decode(Bool.self, forKey: .speakerCalibrated)
        hasCorrected    = try c.decodeIfPresent(Bool.self, forKey: .hasCorrected) ?? false
        source          = try c.decode(String.self, forKey: .source)
        segmentCount    = try c.decode(Int.self, forKey: .segmentCount)
        schemaVersion   = try c.decode(Int.self, forKey: .schemaVersion)
        speakerNames    = try c.decodeIfPresent([String: String].self, forKey: .speakerNames) ?? [:]
        marksCount      = try c.decodeIfPresent(Int.self, forKey: .marksCount) ?? 0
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
