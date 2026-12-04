import Foundation
import AppKit

@MainActor
final class NotesManager: ObservableObject {
    static let shared = NotesManager()

    @Published var folders: [NoteFolder] = []
    @Published var notes: [AppNote] = []
    @Published var selectedFolderId: UUID? = NoteFolder.meetingsId
    @Published var selectedNoteId: UUID? = nil

    private let baseDir: URL
    private let foldersFile: URL

    var notesInSelectedFolder: [AppNote] {
        notes.filter { $0.folderId == selectedFolderId }.sorted { $0.date > $1.date }
    }

    var folderTree: [(folder: NoteFolder, subfolders: [NoteFolder])] {
        let top = folders.filter { $0.parentId == nil }.sorted { $0.sortOrder < $1.sortOrder }
        return top.map { parent in
            let children = folders.filter { $0.parentId == parent.id }.sorted { $0.sortOrder < $1.sortOrder }
            return (folder: parent, subfolders: children)
        }
    }

    var selectedNote: AppNote? {
        guard let id = selectedNoteId else { return nil }
        return notes.first { $0.id == id }
    }

    var trashedNotes: [AppNote] {
        notes.filter { $0.isDeleted }.sorted { ($0.deletedAt ?? $0.date) > ($1.deletedAt ?? $1.date) }
    }

    private init() {
        baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BilingualCaption/notes")
        foldersFile = baseDir.appendingPathComponent("folders.json")
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        loadFolders()
        loadAllNotes()
    }

    // MARK: - Auto-create note from recording

    @discardableResult
    func createNoteFromRecording(
        segments: [TranscriptSegment],
        durationSeconds: Int,
        languageMode: String,
        sessionPath: String? = nil,
        folderId: UUID? = nil
    ) -> AppNote {
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd HH:mm"
        let title = "会议记录 \(fmt.string(from: Date()))"

        let noteSegs = segments
            .filter { $0.type == .final && !$0.originalText.isEmpty }
            .map { seg in
                NoteSegment(
                    timestampMs: seg.absoluteStartMs,
                    speaker: seg.speakerLabel ?? seg.displaySpeaker,
                    originalText: seg.originalText,
                    translatedText: seg.translatedText
                )
            }

        let note = AppNote(
            id: UUID(), title: title, date: Date(),
            folderId: folderId ?? NoteFolder.meetingsId,
            segments: noteSegs, aiSummary: nil, tags: [],
            durationSeconds: durationSeconds,
            languageMode: languageMode, sessionPath: sessionPath
        )
        saveNote(note)
        notes.insert(note, at: 0)
        selectedFolderId = note.folderId
        selectedNoteId = note.id
        return note
    }

    // MARK: - CRUD

    func saveNote(_ note: AppNote) {
        let dir = noteDir(for: note.folderId)
        // 不再用 try? 静默吞错：落盘失败时用户看到的是"笔记根本没生成"，无从排查
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(note)
            try data.write(to: dir.appendingPathComponent("\(note.id.uuidString).json"))
            try note.toMarkdown().write(to: dir.appendingPathComponent("\(note.id.uuidString).md"),
                                        atomically: true, encoding: .utf8)
        } catch {
            NSLog("⚠️ NotesManager: 笔记保存失败「\(note.title)」→ \(dir.path): \(error.localizedDescription)")
            assertionFailure("笔记保存失败: \(error)")
        }
    }

    /// 笔记所在目录（用于日志与用户提示）
    func noteDirectoryURL(for folderId: UUID?) -> URL {
        noteDir(forFolderId: folderId ?? NoteFolder.meetingsId)
    }

    func updateNote(_ note: AppNote) {
        if let idx = notes.firstIndex(where: { $0.id == note.id }) { notes[idx] = note }
        saveNote(note)
    }

    /// pyannote 异步返回后，用最新 segments 回填笔记的说话人标签。
    /// 笔记在录音停止时即创建，而 diarization 可能数秒后才完成。
    func refreshNoteSpeakers(noteId: UUID, segments: [TranscriptSegment]) {
        guard let idx = notes.firstIndex(where: { $0.id == noteId }) else { return }
        var note = notes[idx]
        note.segments = segments
            .filter { $0.type == .final && !$0.originalText.isEmpty }
            .map { seg in
                NoteSegment(
                    timestampMs: seg.absoluteStartMs,
                    speaker: seg.speakerLabel ?? seg.displaySpeaker,
                    originalText: seg.originalText,
                    translatedText: seg.translatedText
                )
            }
        notes[idx] = note
        saveNote(note)
    }

    // MARK: - 按发言人整理

    /// 把连续同一说话人的转写段合并成整段（一人一段），生成新笔记或覆盖当前笔记。
    /// - overwrite=false：生成「原标题（按发言人整理）」新笔记并选中，原件保留；
    /// - overwrite=true：直接替换当前笔记的转写内容（标题、正文、元数据保留）。
    /// 合并用的是笔记里已有的说话人标签：声纹已回填则按真实说话人整理。
    @discardableResult
    func organizeBySpeaker(_ note: AppNote, overwrite: Bool) -> AppNote {
        let merged = note.segments.mergedBySpeaker()
        if overwrite {
            var target = note
            target.segments = merged
            updateNote(target)
            return target
        }
        let target = AppNote(
            id: UUID(), title: "\(note.title)（按发言人整理）", date: note.date,
            folderId: note.folderId,
            segments: merged, aiSummary: note.aiSummary, tags: note.tags,
            durationSeconds: note.durationSeconds,
            languageMode: note.languageMode, sessionPath: note.sessionPath
        )
        saveNote(target)
        notes.insert(target, at: 0)
        selectedFolderId = target.folderId
        selectedNoteId = target.id
        return target
    }

    func deleteNote(_ note: AppNote) {
        // 软删除：标记为已删除，不立即删除文件
        var updated = note
        updated.isDeleted = true
        updated.deletedAt = Date()
        updateNote(updated)
        if selectedNoteId == note.id { selectedNoteId = nil }
    }

    func restoreNote(_ note: AppNote) {
        var updated = note
        updated.isDeleted = false
        updated.deletedAt = nil
        updateNote(updated)
    }

    func emptyTrash() {
        for note in trashedNotes {
            notes.removeAll { $0.id == note.id }
            let dir = noteDir(for: note.folderId)
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(note.id.uuidString).json"))
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(note.id.uuidString).md"))
        }
    }

    func permanentlyDeleteNote(_ note: AppNote) {
        notes.removeAll { $0.id == note.id }
        if selectedNoteId == note.id { selectedNoteId = nil }
        let dir = noteDir(for: note.folderId)
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(note.id.uuidString).json"))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(note.id.uuidString).md"))
    }

    func moveNote(_ note: AppNote, to folderId: UUID?) {
        var updated = note
        let oldDir = noteDir(for: note.folderId)
        updated.folderId = folderId
        let newDir = noteDir(for: folderId)
        try? FileManager.default.createDirectory(at: newDir, withIntermediateDirectories: true)
        for ext in ["json", "md"] {
            try? FileManager.default.moveItem(
                at: oldDir.appendingPathComponent("\(note.id.uuidString).\(ext)"),
                to: newDir.appendingPathComponent("\(note.id.uuidString).\(ext)"))
        }
        updateNote(updated)
    }

    // MARK: - Folder CRUD

    @discardableResult
    func createFolder(name: String, parentId: UUID? = nil) -> NoteFolder {
        let folder = NoteFolder(id: UUID(), name: name, parentId: parentId, isDefault: false,
                                defaultKey: nil, createdAt: Date(), sortOrder: folders.count)
        folders.append(folder)
        saveFolders()
        try? FileManager.default.createDirectory(at: noteDir(forFolderId: folder.id), withIntermediateDirectories: true)
        return folder
    }

    func renameFolder(_ folder: NoteFolder, to name: String) {
        guard !folder.isDefault, let idx = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        folders[idx].name = name
        saveFolders()
    }

    func deleteFolder(_ folder: NoteFolder) {
        guard !folder.isDefault else { return }
        for note in notes.filter({ $0.folderId == folder.id }) { moveNote(note, to: NoteFolder.meetingsId) }
        folders.removeAll { $0.id == folder.id || $0.parentId == folder.id }
        saveFolders()
        if selectedFolderId == folder.id { selectedFolderId = NoteFolder.meetingsId }
    }

    // MARK: - Export

    enum ExportFormat: String, CaseIterable, Identifiable {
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

    func exportNote(_ note: AppNote, format: ExportFormat = .markdown) {
        let segs = note.segments.map { seg -> TranscriptSegment in
            var t = TranscriptSegment(
                channel: .local, type: .final,
                absoluteStartMs: seg.timestampMs,
                absoluteEndMs: seg.timestampMs,
                originalText: seg.originalText,
                translatedText: seg.translatedText,
                speakerLabel: seg.speaker,
                asrEngine: "note"
            )
            return t
        }
        let content: String
        switch format {
        case .markdown: content = note.toMarkdown()
        case .srt:      content = ExportManager.exportSRT(segments: segs)
        case .csv:      content = ExportManager.exportCSV(segments: segs)
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(note.title).\(format.rawValue)"
        panel.allowedContentTypes = [.init(filenameExtension: format.rawValue) ?? .plainText]
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            try? content.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(url)
        }
    }

    func exportNotesInFolder(_ folderId: UUID?) {
        let folderNotes = notes.filter { $0.folderId == folderId }
        guard !folderNotes.isEmpty else { return }
        let combined = folderNotes.map { $0.toMarkdown() }.joined(separator: "\n\n---\n\n")
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "笔记导出.md"
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            try? combined.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Persistence

    private func noteDir(for folderId: UUID?) -> URL { noteDir(forFolderId: folderId ?? NoteFolder.meetingsId) }
    private func noteDir(forFolderId id: UUID) -> URL { baseDir.appendingPathComponent(id.uuidString) }

    private func saveFolders() {
        if let data = try? JSONEncoder().encode(folders) { try? data.write(to: foldersFile) }
    }

    private func loadFolders() {
        var userFolders: [NoteFolder] = []
        if let data = try? Data(contentsOf: foldersFile),
           let decoded = try? JSONDecoder().decode([NoteFolder].self, from: data) {
            userFolders = decoded
        }
        var all = NoteFolder.defaultFolders
        for f in userFolders where !NoteFolder.defaultFolders.contains(where: { $0.id == f.id }) { all.append(f) }
        folders = all
        for f in NoteFolder.defaultFolders {
            try? FileManager.default.createDirectory(at: noteDir(forFolderId: f.id), withIntermediateDirectories: true)
        }
    }

    private func loadAllNotes() {
        var all: [AppNote] = []
        for folder in folders {
            let dir = noteDir(forFolderId: folder.id)
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file),
                      let note = try? JSONDecoder().decode(AppNote.self, from: data) else { continue }
                all.append(note)
            }
        }
        notes = all.sorted { $0.date > $1.date }
    }
}
