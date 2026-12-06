// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation
import AppKit
import AVFoundation

// MARK: - 会议库（唯一数据源）
//
// 取代旧 NotesManager：录音、转写、翻译、声纹、总结、手记全部挂在 Meeting 聚合根上。
// 文件夹从"存储位置"降级为"逻辑标签"——移动会议不再搬文件，只改 folderId。
// 所有写操作立即落盘 + 更新 index.json；transcript.json 只在需要时读写。

@MainActor
final class MeetingLibrary: ObservableObject {
    static let shared = MeetingLibrary()

    @Published var meetings: [Meeting] = []
    @Published var folders: [NoteFolder] = []
    /// 最近创建的会议 id：会议库视图据此自动选中（toast「查看」→ 直达新会议）
    @Published var lastCreatedMeetingId: UUID?
    /// 每次写 marks.json 后 +1，转写编辑器据此刷新标记列表（C1：恰好 4 处 = 1 声明 + 3 bump）
    @Published var marksRevision: Int = 0

    static let migrationFlag = SettingsKey.meetingMigrationV1Done.rawValue

    private let baseDir: URL
    private let indexFile: URL
    private let foldersFile: URL

    // MARK: 全文搜索缓存（MeetingLibrary+Search.swift 管理）
    var searchTextCache: [UUID: CachedText] = [:]

    // MARK: 防抖落盘（转写编辑器逐键击触发）
    private var transcriptDebounce: Task<Void, Never>?
    private var pendingTranscript: (meetingId: UUID, segments: [NoteSegment])?
    private var noteDebounce: Task<Void, Never>?
    private var pendingNote: (meetingId: UUID, text: String)?

    var activeMeetings: [Meeting] {
        meetings.filter { !$0.isDeleted }.sorted { $0.date > $1.date }
    }

    var trashedMeetings: [Meeting] {
        meetings.filter { $0.isDeleted }.sorted { ($0.deletedAt ?? $0.date) > ($1.deletedAt ?? $1.date) }
    }

    func meetings(inFolder folderId: UUID?) -> [Meeting] {
        activeMeetings.filter { $0.folderId == folderId }
    }

    func meeting(id: UUID) -> Meeting? {
        meetings.first { $0.id == id }
    }

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        baseDir = support.appendingPathComponent("BilingualCaption/meetings", isDirectory: true)
        indexFile = baseDir.appendingPathComponent("index.json")
        foldersFile = baseDir.appendingPathComponent("folders.json")
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        loadFolders()
        loadIndex()
        // App 退出前 flush 所有 pending 防抖写盘，防止最后一秒编辑丢失
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.flushTranscriptNow()
            self?.flushUserNoteNow()
        }
        // C1：App 从后台切回时对账，清除被外部删除的幽灵会议
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.reconcileIndexWithDisk() }
        }
    }

    // MARK: - Bundle 路径

    func bundleDir(for meetingId: UUID) -> URL? {
        guard let m = meeting(id: meetingId) else { return nil }
        return baseDir.appendingPathComponent(m.dirName, isDirectory: true)
    }

    private func bundleDir(forMeeting m: Meeting) -> URL {
        baseDir.appendingPathComponent(m.dirName, isDirectory: true)
    }

    private func transcriptURL(_ m: Meeting) -> URL { bundleDir(forMeeting: m).appendingPathComponent("transcript.json") }
    private func summaryURL(_ m: Meeting) -> URL    { bundleDir(forMeeting: m).appendingPathComponent("summary.json") }
    private func userNoteURL(_ m: Meeting) -> URL   { bundleDir(forMeeting: m).appendingPathComponent("note.md") }
    private func correctedURL(_ m: Meeting) -> URL  { bundleDir(forMeeting: m).appendingPathComponent("corrected.json") }
    func audioURL(_ m: Meeting) -> URL              { bundleDir(forMeeting: m).appendingPathComponent("audio.wav") }

    private func makeDirName(date: Date, id: UUID) -> String {
        let fmt = DateFormatter(); fmt.dateFormat = "yyyyMMdd_HHmmss"
        return "\(fmt.string(from: date))_\(id.uuidString.prefix(6).lowercased())"
    }

    // MARK: - 创建会议

    /// 录音停止时调用：立即把转写落盘成 bundle（音频随后由 attachAudio 归档）。
    @discardableResult
    /// 来源 → 默认文件夹（B2：录音进「会议录音」，文件转写进「文件转写」）。
    /// 显式传入的 folderId 优先，映射只是默认值。前提：目标文件夹必须存在，否则返回 nil。
    static func defaultFolderId(forSource source: String, folders: [NoteFolder]) -> UUID? {
        let target: UUID? = {
            switch source {
            case MeetingSource.recording, MeetingSource.recovery: return NoteFolder.meetingsId
            case MeetingSource.file: return NoteFolder.transcribeId
            default: return nil
            }
        }()
        guard let t = target, folders.contains(where: { $0.id == t }) else { return nil }
        return t
    }

    func createMeetingFromRecording(
        segments: [TranscriptSegment],
        durationSeconds: Int,
        languageMode: String,
        folderId: UUID? = nil,
        customerId: UUID? = nil,
        presetId: String? = nil,
        source: String = MeetingSource.recording,
        date: Date = Date()   // 崩溃恢复时传 checkpoint 的 savedAt，标题/日期反映真实会议时间
    ) -> Meeting {
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd HH:mm"
        let noteSegs = Self.noteSegments(from: segments)
        var meeting = Meeting(
            dirName: "",   // 占位：dirName 依赖会议自身 id，创建后立刻回填
            title: "会议记录 \(fmt.string(from: date))",
            date: date,
            durationSeconds: durationSeconds,
            languageMode: languageMode,
            folderId: folderId ?? Self.defaultFolderId(forSource: source, folders: folders),
            hasTranscript: !noteSegs.isEmpty,
            source: source,
            segmentCount: noteSegs.count
        )
        meeting.dirName = makeDirName(date: meeting.date, id: meeting.id)
        meeting.customerId = customerId
        meeting.presetId = presetId
        writeBundle(meeting, transcript: noteSegs)
        meetings.insert(meeting, at: 0)
        lastCreatedMeetingId = meeting.id
        saveIndex()
        return meeting
    }

    /// 离线转写结果存入会议库
    @discardableResult
    func createMeetingFromFileTranscription(
        fileName: String,
        segments: [TranscriptSegment],
        durationSeconds: Int
    ) -> Meeting {
        let noteSegs = Self.noteSegments(from: segments)
        var meeting = Meeting(
            dirName: "",
            title: "转写：\(fileName)",
            date: Date(),
            durationSeconds: durationSeconds,
            languageMode: "文件转写",
            folderId: Self.defaultFolderId(forSource: MeetingSource.file, folders: folders),
            hasTranscript: !noteSegs.isEmpty,
            source: MeetingSource.file,
            segmentCount: noteSegs.count
        )
        meeting.dirName = makeDirName(date: meeting.date, id: meeting.id)
        writeBundle(meeting, transcript: noteSegs)
        meetings.insert(meeting, at: 0)
        lastCreatedMeetingId = meeting.id
        saveIndex()
        return meeting
    }

    static func noteSegments(from segments: [TranscriptSegment]) -> [NoteSegment] {
        segments
            .filter { $0.type == .final && !$0.originalText.isEmpty }
            .map { seg in
                NoteSegment(
                    timestampMs: seg.absoluteStartMs,
                    speaker: seg.speakerLabel ?? seg.displaySpeaker,
                    originalText: seg.originalText,
                    translatedText: seg.translatedText
                )
            }
    }

    /// 录音文件归档：移入 bundle（不是复制——sessions/ 不再保留副本），返回 bundle 内新路径。
    /// diarization 必须等新路径返回后再派发，否则文件被移走会读空。
    @discardableResult
    func attachAudio(meetingId: UUID, fromPath path: String) -> String? {
        // AUD-1: 每个失败分支补日志，消除静默点
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else {
            NSLog("[MeetingLibrary] attachAudio 失败：meetingId %@ 不在内存列表中", meetingId.uuidString)
            return nil
        }
        let src = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: src.path) else {
            NSLog("[MeetingLibrary] attachAudio 失败：源文件不存在（guard 2 竞态？）路径=%@", path)
            return nil
        }
        let dest = audioURL(meetings[idx])
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: src, to: dest)
            meetings[idx].hasAudio = true
            saveMeetingMeta(meetings[idx])
            saveIndex()
            // 源 session 目录已空（只剩 session_meta.json），整体清掉，杜绝第二套存储世界
            try? FileManager.default.removeItem(at: src.deletingLastPathComponent())
            return dest.path
        } catch {
            NSLog("⚠️ MeetingLibrary: 音频归档失败 \(path): \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - 转写内容

    func loadTranscript(meetingId: UUID) -> [NoteSegment] {
        guard let m = meeting(id: meetingId),
              let data = try? Data(contentsOf: transcriptURL(m)),
              let segs = try? JSONDecoder().decode([NoteSegment].self, from: data) else { return [] }
        return segs
    }

    func saveTranscript(meetingId: UUID, segments: [NoteSegment]) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        writeTranscript(meetings[idx], segments: segments)
        meetings[idx].hasTranscript = !segments.isEmpty
        meetings[idx].segmentCount = segments.count
        saveMeetingMeta(meetings[idx])
        saveIndex()
        invalidateSearchCache(meetingId: meetingId)
    }

    /// 转写编辑器专用：内存态立即更新，落盘延迟 1s（防止逐键击频繁 IO）。
    /// 声纹回填、批量操作请用 saveTranscript（立即落盘）。
    func saveTranscriptDebounced(meetingId: UUID, segments: [NoteSegment]) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        // 内存态立即更新，UI 读到的永远是最新值
        meetings[idx].hasTranscript = !segments.isEmpty
        meetings[idx].segmentCount = segments.count
        // 切会议时先 flush 旧会议，防止单槽覆盖导致旧会议编辑丢失
        if let p = pendingTranscript, p.meetingId != meetingId { flushTranscriptNow() }
        pendingTranscript = (meetingId, segments)
        transcriptDebounce?.cancel()
        transcriptDebounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.flushTranscriptNow() }
        }
    }

    func flushTranscriptNow() {
        guard let p = pendingTranscript else { return }
        pendingTranscript = nil
        transcriptDebounce?.cancel()
        transcriptDebounce = nil
        guard let idx = meetings.firstIndex(where: { $0.id == p.meetingId }) else { return }
        writeTranscript(meetings[idx], segments: p.segments)
        saveMeetingMeta(meetings[idx])
        saveIndex()
        invalidateSearchCache(meetingId: p.meetingId)
    }

    /// 手记专用：内存态立即更新，落盘延迟 1s。
    func saveUserNoteDebounced(meetingId: UUID, text: String) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        meetings[idx].hasUserNote = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let p = pendingNote, p.meetingId != meetingId { flushUserNoteNow() }
        pendingNote = (meetingId, text)
        noteDebounce?.cancel()
        noteDebounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.flushUserNoteNow() }
        }
    }

    func flushUserNoteNow() {
        guard let p = pendingNote else { return }
        pendingNote = nil
        noteDebounce?.cancel()
        noteDebounce = nil
        guard let idx = meetings.firstIndex(where: { $0.id == p.meetingId }) else { return }
        try? p.text.write(to: userNoteURL(meetings[idx]), atomically: true, encoding: .utf8)
        saveMeetingMeta(meetings[idx])
        saveIndex()
        invalidateSearchCache(meetingId: p.meetingId)
    }

    /// 声纹回填：用最新 ASR segments 重写 transcript.json（说话人标签已更新）。
    func updateTranscript(meetingId: UUID, fromASR segments: [TranscriptSegment]) {
        saveTranscript(meetingId: meetingId, segments: Self.noteSegments(from: segments))
    }

    // MARK: - 离线校正版（corrected.json）

    /// 离线校正版是独立产物：大模型重转写 + 声纹分人，原始 transcript.json（原料）不动。
    func loadCorrected(meetingId: UUID) -> [NoteSegment] {
        guard let m = meeting(id: meetingId),
              let data = try? Data(contentsOf: correctedURL(m)),
              let segs = try? JSONDecoder().decode([NoteSegment].self, from: data) else { return [] }
        return segs
    }

    func saveCorrected(meetingId: UUID, segments: [NoteSegment]) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }),
              let data = try? JSONEncoder().encode(segments) else { return }
        do { try data.write(to: correctedURL(meetings[idx]), options: .atomic) }
        catch { NSLog("[Parlavox] corrected.json 写入失败: %@", error.localizedDescription); return }
        meetings[idx].hasCorrected = !segments.isEmpty
        saveMeetingMeta(meetings[idx])
        saveIndex()
        invalidateSearchCache(meetingId: meetingId)
    }

    func markSpeakerCalibrated(_ meetingId: UUID) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        meetings[idx].speakerCalibrated = true
        saveMeetingMeta(meetings[idx])
        saveIndex()
    }

    /// 按发言人整理：连续同说话人合并成整段。overwrite=false 生成副本会议，原件保留。
    @discardableResult
    /// 文件转写等无音频回填路径的会议：手动消除「待回填」徽章。
    func dismissCalibrationBadge(meetingId: UUID) {
        markSpeakerCalibrated(meetingId)
    }

    /// 「重试回填」的音频路径：仅当 bundle 内音频真实存在时返回。
    /// 触发与结果写回由 ASREngineManager.retryDiarization 完成——
    /// 结果路由（expectedDiarizationPath 校验）和 speakerTracker 都在它手里。
    func audioPathForDiarizationRetry(meetingId: UUID) -> String? {
        guard let m = meeting(id: meetingId), m.hasAudio else { return nil }
        let path = audioURL(m).path
        guard FileManager.default.fileExists(atPath: path) else {
            NSLog("[Parlavox] 重试回填：音频文件不存在 %@", path)
            return nil
        }
        return path
    }

    // MARK: - 说话人重命名（只写 meeting.json，不动 transcript.json / corrected.json）

    /// 写 speakerNames[raw] = displayName（trim 后为空或与 raw 相同则忽略）。
    /// 允许把多个原始标签映射成同一显示名（显示层合并）。
    func renameSpeaker(meetingId: UUID, from raw: String, to displayName: String) {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != raw else { return }
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        meetings[idx].speakerNames[raw] = name
        saveMeetingMeta(meetings[idx])
    }

    /// 删除 speakerNames[raw]，该原始标签恢复显示原始值。
    func clearSpeakerName(meetingId: UUID, raw: String) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        meetings[idx].speakerNames.removeValue(forKey: raw)
        saveMeetingMeta(meetings[idx])
    }

    // MARK: - 声纹时间区间落盘（speakers.json，三产出处接线后 last-writer-wins）

    private func speakerTurnsURL(_ m: Meeting) -> URL {
        bundleDir(forMeeting: m).appendingPathComponent("speakers.json")
    }

    /// 把声纹分离结果写入 bundle/speakers.json（.atomic + NSLog，镜像 marks 范式）。
    /// last-writer-wins 有意为之：同 audio.wav+SpeakerKit，三次结果语义等价。
    func saveSpeakerTurns(meetingId: UUID, turns: [SpeakerTurn]) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }),
              let data = try? JSONEncoder().encode(turns) else { return }
        do { try data.write(to: speakerTurnsURL(meetings[idx]), options: .atomic) }
        catch { NSLog("[Parlavox] speakers.json 写入失败: %@", error.localizedDescription) }
    }

    func loadSpeakerTurns(meetingId: UUID) -> [SpeakerTurn] {
        guard let m = meeting(id: meetingId),
              let data = try? Data(contentsOf: speakerTurnsURL(m)),
              let turns = try? JSONDecoder().decode([SpeakerTurn].self, from: data) else { return [] }
        return turns
    }

    // MARK: - 录音打点（marks.json，独立于 transcript.json，红线①③）

    private func marksURL(_ m: Meeting) -> URL {
        bundleDir(forMeeting: m).appendingPathComponent("marks.json")
    }

    private func writeMarks(_ marks: [Mark], meeting: Meeting) {
        guard let data = try? JSONEncoder().encode(marks) else { return }
        do { try data.write(to: marksURL(meeting), options: .atomic) }
        catch { NSLog("[Parlavox] marks.json 写入失败: %@", error.localizedDescription) }
    }

    func loadMarks(meetingId: UUID) -> [Mark] {
        guard let m = meeting(id: meetingId),
              let data = try? Data(contentsOf: marksURL(m)),
              let marks = try? JSONDecoder().decode([Mark].self, from: data) else { return [] }
        return marks.sorted { $0.timestampMs < $1.timestampMs }
    }

    @discardableResult
    func addMark(meetingId: UUID, timestampMs: Int64) -> Mark? {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return nil }
        var marks = loadMarks(meetingId: meetingId)
        let mark = Mark(timestampMs: timestampMs)
        marks.append(mark)
        writeMarks(marks, meeting: meetings[idx])
        marksRevision += 1   // C1 bump ① — 三个写方法各自显式 bump，grep 恰好 4 处
        meetings[idx].marksCount = marks.count
        saveMeetingMeta(meetings[idx])
        return mark
    }

    func updateMarkNote(meetingId: UUID, markId: UUID, note: String) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        var marks = loadMarks(meetingId: meetingId)
        guard let mi = marks.firstIndex(where: { $0.id == markId }) else { return }
        marks[mi].note = note
        writeMarks(marks, meeting: meetings[idx])
        marksRevision += 1   // C1 bump ②
        saveMeetingMeta(meetings[idx])
    }

    func deleteMark(meetingId: UUID, markId: UUID) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        var marks = loadMarks(meetingId: meetingId)
        marks.removeAll { $0.id == markId }
        writeMarks(marks, meeting: meetings[idx])
        marksRevision += 1   // C1 bump ③
        meetings[idx].marksCount = marks.count
        saveMeetingMeta(meetings[idx])
    }

    // MARK: - 总结

    func saveSummary(meetingId: UUID, type: String, content: String) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        var all = loadSummaries(meetingId: meetingId)
        all[type] = content
        // per-key 合并（重新生成一种不丢其他类型）——勿改为整体覆盖写
        if let data = try? JSONEncoder().encode(all) {
            do { try data.write(to: summaryURL(meetings[idx]), options: .atomic) }
            catch { NSLog("[Parlavox] summary.json 写入失败: %@", error.localizedDescription) }
        }
        summariesCache[meetingId] = all
        meetings[idx].hasSummary = true
        saveMeetingMeta(meetings[idx])
        saveIndex()
        invalidateSearchCache(meetingId: meetingId)
    }

    /// 总结带内存缓存：会议详情「总结」Tab 每次渲染都调 loadSummaries，
    /// 不缓存就是每次渲染一次磁盘读（v2 评审发现）；saveSummary 时同步更新
    private var summariesCache: [UUID: [String: String]] = [:]

    func loadSummaries(meetingId: UUID) -> [String: String] {
        if let cached = summariesCache[meetingId] { return cached }
        var dict: [String: String] = [:]
        if let m = meeting(id: meetingId),
           let data = try? Data(contentsOf: summaryURL(m)),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            dict = decoded
        }
        summariesCache[meetingId] = dict
        return dict
    }

    // MARK: - 用户手记

    func saveUserNote(meetingId: UUID, text: String) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        try? text.write(to: userNoteURL(meetings[idx]), atomically: true, encoding: .utf8)
        meetings[idx].hasUserNote = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        saveMeetingMeta(meetings[idx])
        saveIndex()
        invalidateSearchCache(meetingId: meetingId)
    }

    func loadUserNote(meetingId: UUID) -> String {
        guard let m = meeting(id: meetingId),
              let text = try? String(contentsOf: userNoteURL(m), encoding: .utf8) else { return "" }
        return text
    }

    // MARK: - 会议 CRUD

    func renameMeeting(_ meetingId: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        meetings[idx].title = trimmed
        saveMeetingMeta(meetings[idx])
        saveIndex()
    }

    /// 移动到文件夹：只改逻辑标签，bundle 位置不变（这是和旧体系的核心区别）
    func moveMeeting(_ meetingId: UUID, toFolder folderId: UUID?) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        meetings[idx].folderId = folderId
        saveMeetingMeta(meetings[idx])
        saveIndex()
    }

    func deleteMeeting(_ meetingId: UUID) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        meetings[idx].isDeleted = true
        meetings[idx].deletedAt = Date()
        saveMeetingMeta(meetings[idx])
        saveIndex()
    }

    func restoreMeeting(_ meetingId: UUID) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        meetings[idx].isDeleted = false
        meetings[idx].deletedAt = nil
        saveMeetingMeta(meetings[idx])
        saveIndex()
    }

    func permanentlyDeleteMeeting(_ meetingId: UUID) {
        guard let m = meeting(id: meetingId) else { return }
        try? FileManager.default.removeItem(at: bundleDir(forMeeting: m))
        meetings.removeAll { $0.id == meetingId }
        summariesCache.removeValue(forKey: meetingId)
        searchTextCache.removeValue(forKey: meetingId)   // C3: 永久删除才清缓存
        saveIndex()
    }

    func emptyTrash() {
        for m in trashedMeetings { permanentlyDeleteMeeting(m.id) }
    }

    // MARK: - 文件夹 CRUD（逻辑分组，不涉及文件移动）

    @discardableResult
    func createFolder(name: String, parentId: UUID? = nil) -> NoteFolder {
        let folder = NoteFolder(id: UUID(), name: name, parentId: parentId, isDefault: false,
                                defaultKey: nil, createdAt: Date(), sortOrder: folders.count)
        folders.append(folder)
        saveFolders()
        return folder
    }

    func renameFolder(_ folder: NoteFolder, to name: String) {
        guard !folder.isDefault, let idx = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        folders[idx].name = name
        saveFolders()
    }

    func deleteFolder(_ folder: NoteFolder) {
        guard !folder.isDefault else { return }
        // 文件夹内的会议回到"未分类"，不删内容
        for i in meetings.indices where meetings[i].folderId == folder.id {
            meetings[i].folderId = nil
            saveMeetingMeta(meetings[i])
        }
        folders.removeAll { $0.id == folder.id || $0.parentId == folder.id }
        saveFolders()
        saveIndex()
    }

    // MARK: - 客户关联

    /// 关联/解绑客户（nil = 解除关联）
    func assignCustomer(_ meetingId: UUID, to customerId: UUID?) {
        guard let idx = meetings.firstIndex(where: { $0.id == meetingId }) else { return }
        meetings[idx].customerId = customerId
        saveMeetingMeta(meetings[idx]); saveIndex()
    }

    /// 删除客户时批量解绑（照 deleteFolder 的"置 nil 不删内容"语义）
    func unbindCustomerEverywhere(_ customerId: UUID) {
        for i in meetings.indices where meetings[i].customerId == customerId {
            meetings[i].customerId = nil
            saveMeetingMeta(meetings[i])
        }
        saveIndex()
    }

    // MARK: - 导出

    enum MeetingExportFormat: String, CaseIterable, Identifiable {
        case markdown = "md"
        case srt = "srt"
        case csv = "csv"
        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .markdown: return "Markdown (.md)"
            case .srt:      return "字幕 (.srt)"
            case .csv:      return "表格 (.csv)"
            }
        }
    }

    func buildMarkdown(for meeting: Meeting) -> String {
        let segments = loadTranscript(meetingId: meeting.id)
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd HH:mm"
        let durStr = String(format: "%d:%02d", meeting.durationSeconds / 60, meeting.durationSeconds % 60)
        let spk = Array(Set(segments.map { meeting.displaySpeaker($0.speaker) })).sorted().joined(separator: ", ")

        let marks = loadMarks(meetingId: meeting.id)
        var md = "# \(meeting.title)\n\n"
        var headerLine = "**日期：** \(fmt.string(from: meeting.date))  |  **时长：** \(durStr)  |  **语言：** \(meeting.languageMode)  |  **说话人：** \(spk.isEmpty ? "未知" : spk)"
        if meeting.marksCount > 0 { headerLine += "  |  **标记：** \(meeting.marksCount)" }  // C3
        md += headerLine + "\n\n"

        let summaries = loadSummaries(meetingId: meeting.id)
        if !summaries.isEmpty {
            for (type, content) in summaries.sorted(by: { $0.key < $1.key }) {
                md += "## AI 总结（\(type)）\n\n\(content)\n\n"
            }
        }
        let note = loadUserNote(meetingId: meeting.id)
        if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            md += "## 手记\n\n\(note)\n\n"
        }
        md += "---\n\n"
        // C3：复用 interleaveMarks，标记行输出为 > ⚑ **mm:ss** 速记
        for item in interleaveMarks(segments: segments, marks: marks) {
            switch item {
            case .segment(_, let seg):
                md += "### \(seg.displayTimestamp) — \(meeting.displaySpeaker(seg.speaker))\n\n"
                md += "> **原文：** \(seg.originalText)\n"
                if let t = seg.translatedText, !t.isEmpty { md += "> **译文：** \(t)\n" }
                md += "\n"
            case .mark(let mark):
                md += "> ⚑ **\(mark.displayTimestamp)**"
                if !mark.note.isEmpty { md += " \(mark.note)" }
                md += "\n\n"
            }
        }
        return md
    }

    func exportMeeting(_ meeting: Meeting, format: MeetingExportFormat = .markdown) {
        let content: String
        switch format {
        case .markdown:
            content = buildMarkdown(for: meeting)
        case .srt, .csv:
            let segs = loadTranscript(meetingId: meeting.id).map { seg in
                TranscriptSegment(
                    channel: .local, type: .final,
                    absoluteStartMs: seg.timestampMs,
                    absoluteEndMs: seg.timestampMs,
                    originalText: seg.originalText,
                    translatedText: seg.translatedText,
                    speakerLabel: meeting.displaySpeaker(seg.speaker),
                    asrEngine: "meeting"
                )
            }
            content = format == .srt ? ExportManager.exportSRT(segments: segs)
                                     : ExportManager.exportCSV(segments: segs)
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(meeting.title).\(format.rawValue)"
        panel.allowedContentTypes = [.init(filenameExtension: format.rawValue) ?? .plainText]
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            try? content.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - 统计

    func storageSizeMB() -> Double {
        guard let enumerator = FileManager.default.enumerator(
            at: baseDir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Double = 0
        for case let fileURL as URL in enumerator {
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Double(size) / 1024 / 1024
        }
        return total
    }

    // MARK: - 持久化

    private func writeBundle(_ meeting: Meeting, transcript: [NoteSegment]) {
        let dir = bundleDir(forMeeting: meeting)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONEncoder().encode(meeting).write(to: dir.appendingPathComponent("meeting.json"))
            if !transcript.isEmpty { writeTranscript(meeting, segments: transcript) }
        } catch {
            NSLog("⚠️ MeetingLibrary: 会议保存失败「\(meeting.title)」→ \(dir.path): \(error.localizedDescription)")
            assertionFailure("会议保存失败: \(error)")
        }
    }

    private func writeTranscript(_ meeting: Meeting, segments: [NoteSegment]) {
        guard let data = try? JSONEncoder().encode(segments) else { return }
        try? data.write(to: transcriptURL(meeting))
    }

    private func saveMeetingMeta(_ meeting: Meeting) {
        guard let data = try? JSONEncoder().encode(meeting) else { return }
        let url = bundleDir(forMeeting: meeting).appendingPathComponent("meeting.json")
        do { try data.write(to: url, options: .atomic) }
        catch { NSLog("[Parlavox] meeting.json 写入失败: %@", error.localizedDescription) }
    }

    private func saveIndex() {
        guard let data = try? JSONEncoder().encode(meetings) else { return }
        // .atomic：系统写临时文件再 rename，首次创建和覆盖都安全
        do { try data.write(to: indexFile, options: .atomic) }
        catch { NSLog("[Parlavox] saveIndex failed: %@", error.localizedDescription) }
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexFile),
              let decoded = try? JSONDecoder().decode([Meeting].self, from: data) else { return }
        meetings = decoded.sorted { $0.date > $1.date }
        reconcileIndexWithDisk()
    }

    /// 启动对账：校验 index 中每条记录的 bundle 是否仍存在。
    /// 注：这是对已知路径的 N 次存在性校验，不是目录扫描——不违反红线⑧。
    /// 反向情况（bundle 存在但 index 无记录的孤儿目录）不处理，不扫描。
    func reconcileIndexWithDisk() {
        guard !meetings.isEmpty else { return }
        let fm = FileManager.default
        var ghosts: [Meeting] = []
        var alive: [Meeting] = []
        for m in meetings {
            if fm.fileExists(atPath: bundleDir(forMeeting: m).path) { alive.append(m) }
            else { ghosts.append(m) }
        }
        guard !ghosts.isEmpty else { return }
        NSLog("[Parlavox] 启动对账：%d 场会议 bundle 被外部删除，移出列表", ghosts.count)
        // 清理 searchTextCache 中的幽灵条目
        for g in ghosts { searchTextCache.removeValue(forKey: g.id) }
        // 更新列表（视图层 onChange(of: library.meetings) 会自动清理 selectedMeetingIds）
        meetings = alive.sorted { $0.date > $1.date }
        saveIndex()
    }

    /// AUD-1: 检测 bundle 内三个文件的存在状态（纯函数，可 mirror 测试）
    static func detectFileFlags(bundleDir: URL) -> (hasAudio: Bool, hasSummary: Bool, hasCorrected: Bool) {
        let fm = FileManager.default
        return (
            fm.fileExists(atPath: bundleDir.appendingPathComponent("audio.wav").path),
            fm.fileExists(atPath: bundleDir.appendingPathComponent("summary.json").path),
            fm.fileExists(atPath: bundleDir.appendingPathComponent("corrected.json").path)
        )
    }

    /// AUD-1: 三标志一致性自检（文件实况 ↔ hasAudio/hasSummary/hasCorrected）
    /// 在 migrateLegacyIfNeeded 之后调用，作为启动自愈的泛化版本。
    func reconcileFileFlags() {
        var fixed = 0
        for idx in meetings.indices where !meetings[idx].isDeleted {
            var m = meetings[idx]
            let flags = Self.detectFileFlags(bundleDir: bundleDir(forMeeting: m))
            var changed = false
            if m.hasAudio    != flags.hasAudio    { m.hasAudio    = flags.hasAudio;    changed = true }
            if m.hasSummary  != flags.hasSummary  { m.hasSummary  = flags.hasSummary;  changed = true }
            if m.hasCorrected != flags.hasCorrected { m.hasCorrected = flags.hasCorrected; changed = true }
            if changed {
                meetings[idx] = m
                saveMeetingMeta(m)
                fixed += 1
            }
        }
        if fixed > 0 {
            saveIndex()
            NSLog("[MeetingLibrary] 启动自检修复 %d 场会议标志位与文件实况不一致", fixed)
        } else {
            NSLog("[MeetingLibrary] 启动自检通过：0 场不一致")
        }
    }

    private func saveFolders() {
        if let data = try? JSONEncoder().encode(folders) { try? data.write(to: foldersFile) }
    }

    private func loadFolders() {
        // 新体系不预置默认文件夹（未分类即够用）；旧体系迁移时会把旧文件夹带进来
        guard let data = try? Data(contentsOf: foldersFile),
              let decoded = try? JSONDecoder().decode([NoteFolder].self, from: data) else { return }
        folders = decoded
    }
}


// MARK: - 旧体系迁移（notes/ + sessions/ → meetings/ bundle）
//
// 一次性、幂等（meetingMigrationV1Done 标记 + 同 id 跳过）。
// 原则：复制不移动——迁移完成后旧目录原样保留，用户确认无误后可手动删除。

extension MeetingLibrary {

    func migrateLegacyIfNeeded() {
        let ud = UserDefaults.standard
        guard !ud.bool(forKey: Self.migrationFlag) else { return }

        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let legacyNotesDir = support.appendingPathComponent("BilingualCaption/notes", isDirectory: true)
        let legacySessionsDir = support.appendingPathComponent("BilingualCaption/sessions", isDirectory: true)
        guard fm.fileExists(atPath: legacyNotesDir.path) || fm.fileExists(atPath: legacySessionsDir.path) else {
            ud.set(true, forKey: Self.migrationFlag)
            return
        }

        var migratedNotes = 0
        var migratedSummaries = 0
        var matchedAudio = 0
        var audioOnly = 0

        // 1) 文件夹：旧默认文件夹 + 用户自定义文件夹，folderId 原样保留
        let legacyFoldersFile = legacyNotesDir.appendingPathComponent("folders.json")
        var legacyUserFolders: [NoteFolder] = []
        if let data = try? Data(contentsOf: legacyFoldersFile),
           let decoded = try? JSONDecoder().decode([NoteFolder].self, from: data) {
            legacyUserFolders = decoded
        }
        if fm.fileExists(atPath: legacyNotesDir.path) {
            var all = NoteFolder.defaultFolders
            for f in legacyUserFolders where !all.contains(where: { $0.id == f.id }) { all.append(f) }
            folders = all
            saveFolders()
        }

        // 2) 旧笔记 → bundle（带转写的先建，纯总结的尝试挂回同源会议）
        var legacyNotes: [AppNote] = []
        let folderIdsToScan = (NoteFolder.defaultFolders.map(\.id) + legacyUserFolders.map(\.id))
        for folderId in Set(folderIdsToScan) {
            let dir = legacyNotesDir.appendingPathComponent(folderId.uuidString, isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file),
                      let note = try? JSONDecoder().decode(AppNote.self, from: data) else { continue }
                legacyNotes.append(note)
            }
        }

        var pendingSummaryNotes: [AppNote] = []
        for note in legacyNotes where !meetings.contains(where: { $0.id == note.id }) {
            if !note.segments.isEmpty {
                let meeting = Meeting(
                    id: note.id,   // 沿用旧 id：幂等 + 外部引用不失效
                    dirName: makeDirName(date: note.date, id: note.id),
                    title: note.title.isEmpty ? "会议记录（迁移）" : note.title,
                    date: note.date,
                    durationSeconds: note.durationSeconds,
                    languageMode: note.languageMode.isEmpty ? "未知" : note.languageMode,
                    folderId: note.folderId,
                    tags: note.tags,
                    isDeleted: note.isDeleted,
                    deletedAt: note.deletedAt,
                    hasTranscript: true,
                    hasUserNote: !(note.aiSummary ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    speakerCalibrated: true,   // 迁移数据视为已整理过，不再显示"待回填"
                    source: note.sessionPath != nil ? MeetingSource.recording : MeetingSource.noteMigration,
                    segmentCount: note.segments.count
                )
                writeBundle(meeting, transcript: note.segments)
                if let body = note.aiSummary, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try? body.write(to: userNoteURL(meeting), atomically: true, encoding: .utf8)
                }
                meetings.insert(meeting, at: 0)
                migratedNotes += 1
            } else if let summary = note.aiSummary,
                      !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pendingSummaryNotes.append(note)
            }
            // 空笔记（无转写无内容）直接丢弃
        }

        // 纯总结笔记：标题模式 "[类型] 原标题"，挂到同源会议的 summary.json
        for note in pendingSummaryNotes {
            if let (typeKey, baseTitle) = Self.splitSummaryTitle(note.title),
               let target = meetings.first(where: { $0.title == baseTitle }),
               let summary = note.aiSummary {
                saveSummary(meetingId: target.id, type: typeKey, content: summary)
                migratedSummaries += 1
            } else if let summary = note.aiSummary {
                // 找不到源会议：落成独立的"仅总结"会议，内容放手记
                let meeting = Meeting(
                    id: note.id,
                    dirName: makeDirName(date: note.date, id: note.id),
                    title: note.title,
                    date: note.date,
                    durationSeconds: note.durationSeconds,
                    languageMode: note.languageMode.isEmpty ? "未知" : note.languageMode,
                    folderId: note.folderId,
                    tags: note.tags,
                    isDeleted: note.isDeleted,
                    deletedAt: note.deletedAt,
                    hasUserNote: true,
                    speakerCalibrated: true,
                    source: MeetingSource.noteMigration
                )
                writeBundle(meeting, transcript: [])
                try? summary.write(to: userNoteURL(meeting), atomically: true, encoding: .utf8)
                meetings.insert(meeting, at: 0)
                migratedNotes += 1
            }
        }

        // 3) sessions/ 音频：按时间窗匹配到会议（note.date − sessionStart ∈ [−60s, duration+900s]，最近者胜，一对一）
        struct SessionCand {
            let dir: URL
            let start: Date
            let audio: URL
            let duration: Double
        }
        var cands: [SessionCand] = []
        let dirFmt = DateFormatter(); dirFmt.dateFormat = "yyyyMMdd_HHmmss"
        if let dirs = try? fm.contentsOfDirectory(at: legacySessionsDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            for dir in dirs {
                let name = dir.lastPathComponent
                let prefix = String(name.prefix(15))   // "yyyyMMdd_HHmmss"
                guard let start = dirFmt.date(from: prefix) else { continue }
                let audio = dir.appendingPathComponent("audio_raw.wav")
                guard fm.fileExists(atPath: audio.path),
                      let af = try? AVAudioFile(forReading: audio) else { continue }
                let dur = Double(af.length) / af.processingFormat.sampleRate
                cands.append(SessionCand(dir: dir, start: start, audio: audio, duration: dur))
            }
        }

        var consumed = Set<Int>()
        for idx in meetings.indices where !meetings[idx].hasAudio && !meetings[idx].isDeleted {
            var best: Int? = nil
            var bestDelta = Double.greatestFiniteMagnitude
            for (ci, cand) in cands.enumerated() where !consumed.contains(ci) {
                let delta = meetings[idx].date.timeIntervalSince(cand.start)
                guard delta >= -60, delta <= cand.duration + 900 else { continue }
                if abs(delta) < bestDelta { bestDelta = abs(delta); best = ci }
            }
            if let ci = best {
                consumed.insert(ci)
                let dest = audioURL(meetings[idx])
                let dir = bundleDir(forMeeting: meetings[idx])
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                if (try? fm.copyItem(at: cands[ci].audio, to: dest)) != nil {
                    meetings[idx].hasAudio = true
                    saveMeetingMeta(meetings[idx])
                    matchedAudio += 1
                }
            }
        }

        // 4) 没匹配上的录音 → "仅录音"会议（音频有价值，不能静默丢掉）
        for (ci, cand) in cands.enumerated() where !consumed.contains(ci) {
            let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd HH:mm"
            var meeting = Meeting(
                dirName: "",
                title: "录音 \(fmt.string(from: cand.start))",
                date: cand.start,
                durationSeconds: Int(cand.duration),
                languageMode: "未知",
                hasAudio: true,
                source: MeetingSource.importedAudio
            )
            meeting.dirName = makeDirName(date: meeting.date, id: meeting.id)
            writeBundle(meeting, transcript: [])
            if (try? fm.copyItem(at: cand.audio, to: audioURL(meeting))) != nil {
                meetings.insert(meeting, at: 0)
                audioOnly += 1
            }
        }

        saveIndex()
        ud.set(true, forKey: Self.migrationFlag)
        NSLog("✅ MeetingLibrary 迁移完成：笔记 %d 场、总结回填 %d 条、音频匹配 %d 个、仅录音 %d 个（旧目录原样保留）",
              migratedNotes, migratedSummaries, matchedAudio, audioOnly)
    }

    /// "[会议纪要] 会议记录 xxx" → ("会议纪要", "会议记录 xxx")
    static func splitSummaryTitle(_ title: String) -> (typeKey: String, baseTitle: String)? {
        guard title.hasPrefix("["), let close = title.firstIndex(of: "]") else { return nil }
        let key = String(title[title.index(after: title.startIndex)..<close])
        let base = String(title[title.index(after: close)...]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, !base.isEmpty else { return nil }
        return (key, base)
    }
}
