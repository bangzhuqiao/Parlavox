import SwiftUI
import AppKit

// MARK: - 状态

final class NotesViewState: ObservableObject {
    @Published var selectedFolderId: UUID? = nil
    @Published var selectedNoteId: UUID? = nil
    @Published var showNewFolder = false
    @Published var newFolderParentId: UUID? = nil
    @Published var renamingFolderId: UUID? = nil
    @Published var renamingNoteId: UUID? = nil
}

// MARK: - 主视图

struct NotesListView: View {
    @ObservedObject private var manager = NotesManager.shared
    @StateObject private var state = NotesViewState()

    var body: some View {
        HSplitView {
            NotesFolderPanel(manager: manager, state: state)
                .frame(minWidth: 160, idealWidth: 190, maxWidth: 240)

            NotesListPanel(manager: manager, state: state)
                .frame(minWidth: 220, idealWidth: 260, maxWidth: 320)

            NotesEditorPanel(manager: manager, state: state)
                .frame(minWidth: 300)
        }
        .sheet(isPresented: $state.showNewFolder) {
            NewFolderSheet(manager: manager, state: state)
        }
    }
}

// MARK: - 列1：文件夹面板

struct NotesFolderPanel: View {
    @ObservedObject var manager: NotesManager
    @ObservedObject var state: NotesViewState

    var topFolders: [NoteFolder] {
        manager.folders.filter { $0.parentId == nil }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("笔记").font(.headline).foregroundColor(.primary)
                Spacer()
                Button {
                    state.newFolderParentId = nil
                    state.showNewFolder = true
                } label: {
                    Image(systemName: "folder.badge.plus").foregroundColor(.secondary)
                }
                .buttonStyle(.plain).help("新建文件夹")
            }
            .padding(.horizontal, 12).padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(spacing: 2) {
                    // 全部笔记
                    FolderButton(
                        icon: "tray.full.fill", name: "全部笔记",
                        count: manager.notes.filter { !$0.isDeleted }.count,
                        color: .accentColor, isSelected: state.selectedFolderId == nil
                    ) { state.selectedFolderId = nil; state.selectedNoteId = nil }

                    Divider().padding(.horizontal, 8).padding(.vertical, 2)

                    // 用户文件夹
                    ForEach(topFolders) { folder in
                        FolderRowView(folder: folder, manager: manager, state: state)
                        ForEach(manager.folders.filter { $0.parentId == folder.id }) { sub in
                            FolderRowView(folder: sub, manager: manager, state: state, indent: true)
                        }
                    }

                    Divider().padding(.horizontal, 8).padding(.vertical, 4)

                    // 垃圾箱
                    FolderButton(
                        icon: "trash.fill", name: "垃圾箱",
                        count: manager.trashedNotes.count,
                        color: manager.trashedNotes.isEmpty ? .secondary : .red,
                        isSelected: state.selectedFolderId == NoteFolder.trashId
                    ) { state.selectedFolderId = NoteFolder.trashId; state.selectedNoteId = nil }
                }
                .padding(.vertical, 6).padding(.horizontal, 4)
            }

            Spacer(minLength: 0)
        }
        .background(Color.secondary.opacity(0.04))
    }
}

final class FolderRowViewState: ObservableObject {
    @Published var isRenaming = false
    @Published var renameText = ""
}

struct FolderRowView: View {
    let folder: NoteFolder
    @ObservedObject var manager: NotesManager
    @ObservedObject var state: NotesViewState
    var indent: Bool = false
    @StateObject private var rowState = FolderRowViewState()

    private var icon: String {
        switch folder.defaultKey {
        case "meetings":   return "video.circle.fill"
        case "minutes":    return "doc.text.fill"
        case "dictation":  return "mic.fill"
        case "transcribe": return "doc.badge.gearshape.fill"
        default:           return "folder.fill"
        }
    }
    private var color: Color {
        switch folder.defaultKey {
        case "meetings":   return .blue
        case "minutes":    return .purple
        case "dictation":  return .orange
        case "transcribe": return .green
        default:           return .accentColor
        }
    }

    var body: some View {
        Group {
            if rowState.isRenaming && !folder.isDefault {
                HStack(spacing: 6) {
                    Image(systemName: icon).foregroundColor(color).frame(width: 18)
                    TextField("", text: $rowState.renameText, onCommit: commitRename)
                        .textFieldStyle(.plain).font(.body)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .padding(.leading, indent ? 14 : 0)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.1)))
            } else {
                FolderButton(
                    icon: icon, name: folder.name,
                    count: manager.notes.filter { $0.folderId == folder.id && !$0.isDeleted }.count,
                    color: color, isSelected: state.selectedFolderId == folder.id, indent: indent
                ) { state.selectedFolderId = folder.id; state.selectedNoteId = nil }
                .contextMenu {
                    if !folder.isDefault {
                        Button("重命名") { beginRename() }
                        Divider()
                        Button("删除文件夹", role: .destructive) {
                            manager.deleteFolder(folder)
                            if state.selectedFolderId == folder.id {
                                state.selectedFolderId = nil
                                state.selectedNoteId = nil
                            }
                        }
                    }
                }
            }
        }
    }

    private func beginRename() {
        rowState.renameText = folder.name
        rowState.isRenaming = true
    }

    private func commitRename() {
        let name = rowState.renameText.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { manager.renameFolder(folder, to: name) }
        rowState.isRenaming = false
    }
}

struct FolderButton: View {
    let icon: String
    let name: String
    let count: Int
    let color: Color
    let isSelected: Bool
    var indent: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundColor(isSelected ? .white : color).frame(width: 18)
                Text(name).font(.body)
                    .foregroundColor(isSelected ? .white : .primary).lineLimit(1)
                Spacer()
                if count > 0 {
                    Text("\(count)").font(.caption2)
                        .foregroundColor(isSelected ? .white.opacity(0.75) : .secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .padding(.leading, indent ? 14 : 0)
            .background(RoundedRectangle(cornerRadius: 7).fill(isSelected ? color : Color.clear))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 列2：笔记列表

final class NotesListPanelState: ObservableObject {
    @Published var showEmptyTrashAlert = false
}

struct NotesListPanel: View {
    @ObservedObject var manager: NotesManager
    @ObservedObject var state: NotesViewState
    @StateObject private var panelState = NotesListPanelState()

    var isTrash: Bool { state.selectedFolderId == NoteFolder.trashId }

    var notes: [AppNote] {
        if isTrash { return manager.trashedNotes }
        let list = state.selectedFolderId == nil
            ? manager.notes.filter { !$0.isDeleted }
            : manager.notes.filter { $0.folderId == state.selectedFolderId && !$0.isDeleted }
        return list.sorted { $0.date > $1.date }
    }

    var folderName: String {
        if isTrash { return "垃圾箱" }
        guard let fid = state.selectedFolderId else { return "全部笔记" }
        return manager.folders.first { $0.id == fid }?.name ?? "笔记"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(folderName).font(.headline)
                Text("(\(notes.count))").font(.caption).foregroundColor(.secondary)
                Spacer()
                if isTrash {
                    if !manager.trashedNotes.isEmpty {
                        Button("清空垃圾箱") { panelState.showEmptyTrashAlert = true }
                            .foregroundColor(.red).font(.caption)
                    }
                } else {
                    Button(action: createNote) {
                        Image(systemName: "square.and.pencil").foregroundColor(.accentColor)
                    }
                    .buttonStyle(.plain).help("新建笔记 (⌘N)")
                    .keyboardShortcut("n", modifiers: .command)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)

            Divider()

            if notes.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: isTrash ? "trash" : "note.text")
                        .font(.largeTitle).foregroundColor(.secondary)
                    Text(isTrash ? "垃圾箱为空" : "没有笔记").foregroundColor(.secondary)
                    if !isTrash {
                        Button("新建笔记", action: createNote)
                            .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(notes) { note in
                            NoteRowButton(
                                note: note,
                                isSelected: state.selectedNoteId == note.id,
                                isTrash: isTrash
                            ) { state.selectedNoteId = note.id }
                        }
                    }
                    .padding(.vertical, 6).padding(.horizontal, 4)
                }
            }
        }
        .background(Color(.windowBackgroundColor))
        .alert("清空垃圾箱", isPresented: $panelState.showEmptyTrashAlert) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                manager.emptyTrash()
                state.selectedNoteId = nil
            }
        } message: {
            Text("将永久删除垃圾箱中的 \(manager.trashedNotes.count) 条笔记，不可恢复。")
        }
    }

    private func createNote() {
        let folderId: UUID
        if let sel = state.selectedFolderId,
           sel != NoteFolder.meetingsId, sel != NoteFolder.minutesId,
           sel != NoteFolder.trashId {
            folderId = sel
        } else {
            folderId = NoteFolder.dictationId
        }
        let note = AppNote(
            id: UUID(), title: "", date: Date(),
            folderId: folderId, segments: [], aiSummary: nil, tags: [],
            durationSeconds: 0, languageMode: "", sessionPath: nil
        )
        manager.saveNote(note)
        manager.notes.insert(note, at: 0)
        state.selectedNoteId = note.id
    }
}

final class NoteRowState: ObservableObject {
    @Published var isRenaming = false
    @Published var renameText = ""
}

struct NoteRowButton: View {
    let note: AppNote
    let isSelected: Bool
    let isTrash: Bool
    let action: () -> Void
    @StateObject private var rowState = NoteRowState()

    var snippet: String {
        if let s = note.aiSummary, !s.isEmpty { return String(s.prefix(80)) }
        if let s = note.segments.first?.originalText, !s.isEmpty { return String(s.prefix(80)) }
        return ""
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                if rowState.isRenaming {
                    TextField("", text: $rowState.renameText, onCommit: commitRename)
                        .textFieldStyle(.plain).font(.body.weight(.semibold))
                        .foregroundColor(isSelected ? .white : .primary)
                } else {
                    Text(note.title.isEmpty ? "新笔记" : note.title)
                        .font(.body).fontWeight(isSelected ? .semibold : .regular)
                        .foregroundColor(isSelected ? .white : .primary).lineLimit(1)
                }
                HStack(spacing: 4) {
                    Text(note.date, style: .date)
                    if note.durationSeconds > 0 {
                        Text("·"); Text("\(note.durationSeconds/60)分")
                    }
                }
                .font(.caption2).foregroundColor(isSelected ? .white.opacity(0.75) : .secondary)
                if !snippet.isEmpty {
                    Text(snippet).font(.caption2)
                        .foregroundColor(isSelected ? .white.opacity(0.65) : .secondary)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7).fill(isSelected ? Color.accentColor : Color.clear))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if isTrash {
                Button("恢复") { NotesManager.shared.restoreNote(note) }
                Divider()
                Button("永久删除", role: .destructive) {
                    NotesManager.shared.permanentlyDeleteNote(note)
                }
            } else {
                Button("重命名") { beginRename() }
                Button("导出 Markdown") { NotesManager.shared.exportNote(note) }
                Divider()
                Button("移入垃圾箱", role: .destructive) {
                    NotesManager.shared.deleteNote(note)
                }
            }
        }
    }

    private func beginRename() {
        rowState.renameText = note.title
        rowState.isRenaming = true
    }

    private func commitRename() {
        let name = rowState.renameText.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty {
            var updated = note
            updated.title = name
            NotesManager.shared.updateNote(updated)
        }
        rowState.isRenaming = false
    }
}

// MARK: - 列3：编辑器面板

struct NotesEditorPanel: View {
    @ObservedObject var manager: NotesManager
    @ObservedObject var state: NotesViewState

    var selectedNote: AppNote? {
        guard let id = state.selectedNoteId else { return nil }
        return manager.notes.first { $0.id == id }
    }

    var body: some View {
        Group {
            if let note = selectedNote {
                NoteEditorView(note: note, manager: manager)
                    .id(note.id)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "note.text").font(.system(size: 48)).foregroundColor(.secondary)
                    Text("选择一条笔记").font(.title3).foregroundColor(.secondary)
                    Text("或点 ✏️ 新建").font(.caption).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(.textBackgroundColor))
    }
}

// MARK: - 笔记编辑器

final class NoteEditorState: ObservableObject {
    enum Tab: String, CaseIterable { case write = "笔记"; case transcript = "转写记录" }
    @Published var title = ""
    @Published var body = ""
    @Published var isDirty = false
    @Published var activeTab = Tab.transcript   // 默认显示转写记录
    @Published var copied = false
    @Published var showOverwriteConfirm = false   // 按发言人整理-覆盖确认
}

struct NoteEditorView: View {
    let note: AppNote
    @ObservedObject var manager: NotesManager
    @StateObject private var s = NoteEditorState()

    var body: some View {
        VStack(spacing: 0) {
            // 可编辑标题
            TextField("标题", text: $s.title, onCommit: save)
                .font(.title2.bold()).textFieldStyle(.plain)
                .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 2)
                .onChange(of: s.title) { _, _ in s.isDirty = true }

            // 元数据
            HStack(spacing: 8) {
                Image(systemName: "calendar").foregroundColor(.secondary)
                Text(note.date.formatted(date: .abbreviated, time: .shortened))
                if note.durationSeconds > 0 {
                    Text("·")
                    Image(systemName: "mic.fill").foregroundColor(.secondary)
                    Text("\(note.durationSeconds/60)分\(note.durationSeconds%60)秒")
                }
                if note.isDeleted {
                    Text("·").foregroundColor(.secondary)
                    Image(systemName: "trash").foregroundColor(.red).font(.caption2)
                    Text("已删除").font(.caption2).foregroundColor(.red)
                }
            }
            .font(.caption2).foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.bottom, 10)

            // Tab（有转写记录时显示）
            if !note.segments.isEmpty {
                Picker("", selection: $s.activeTab) {
                    ForEach(NoteEditorState.Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20).padding(.bottom, 10)
                .frame(maxWidth: 220, alignment: .leading)
            }

            Divider()

            // 内容区
            switch s.activeTab {
            case .write:
                ZStack(alignment: .topLeading) {
                    if s.body.isEmpty {
                        Text("输入笔记内容…")
                            .foregroundColor(Color.secondary.opacity(0.6)).font(.body)
                            .padding(.horizontal, 20).padding(.top, 14).allowsHitTesting(false)
                    }
                    TextEditor(text: $s.body)
                        .font(.body)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .scrollContentBackground(.hidden).background(Color.clear)
                        .onChange(of: s.body) { _, _ in s.isDirty = true }
                }

            case .transcript:
                TranscriptEditorView(note: note, manager: manager)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                // 一键复制
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(note.toMarkdown(), forType: .string)
                    s.copied = true
                    Task { try? await Task.sleep(nanoseconds: 1_500_000_000); s.copied = false }
                } label: {
                    Label(s.copied ? "已复制" : "复制全文",
                          systemImage: s.copied ? "checkmark.circle.fill" : "doc.on.doc")
                        .foregroundColor(s.copied ? .green : nil)
                }

                if s.isDirty {
                    Button("保存", action: save).buttonStyle(.borderedProminent).controlSize(.small)
                }
                Button { manager.exportNote(note) } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                Menu {
                    ForEach(manager.folders.filter { $0.id != note.folderId && $0.id != NoteFolder.trashId }) { folder in
                        Button(folder.name) { manager.moveNote(note, to: folder.id) }
                    }
                } label: { Label("移动到", systemImage: "folder") }

                // 按发言人整理：连续同一说话人的转写段合并成整段（一人一段）。
                // 用笔记里已有的说话人标签——声纹回填后整理即为真实分人版本。
                Menu {
                    Button("生成新笔记（保留原件）") {
                        manager.organizeBySpeaker(note, overwrite: false)
                    }
                    Button("覆盖当前笔记…") { s.showOverwriteConfirm = true }
                } label: {
                    Label("按发言人整理", systemImage: "person.2.square.stack")
                }
                .disabled(note.segments.isEmpty)
                .help("把连续同一说话人的内容合并成整段；声纹回填后效果最佳")
            }
        }
        .alert("覆盖当前笔记？", isPresented: $s.showOverwriteConfirm) {
            Button("取消", role: .cancel) {}
            Button("覆盖", role: .destructive) {
                manager.organizeBySpeaker(note, overwrite: true)
            }
        } message: {
            Text("转写内容将被按发言人合并后的版本替换，此操作不可撤销。标题与笔记正文保留。")
        }
        .onAppear {
            s.title = note.title
            s.body = note.aiSummary ?? ""
            s.isDirty = false
            // 有转写内容就默认显示转写 tab，否则显示笔记 tab
            s.activeTab = note.segments.isEmpty ? .write : .transcript
        }
        .onDisappear { save() }
    }

    private func save() {
        guard s.isDirty else { return }
        var updated = note
        updated.title = s.title.trimmingCharacters(in: .whitespaces).isEmpty ? "新笔记" : s.title
        updated.aiSummary = s.body.trimmingCharacters(in: .whitespaces).isEmpty ? nil : s.body
        manager.updateNote(updated)
        s.isDirty = false
    }
}

// TranscriptEditorView, SegmentEditorRow, SegmentRowState, TranscriptEditorState
// defined in TranscriptEditorView.swift

// MARK: - 新建文件夹

final class NewFolderInputState: ObservableObject { @Published var name = "" }

struct NewFolderSheet: View {
    @ObservedObject var manager: NotesManager
    @ObservedObject var state: NotesViewState
    @StateObject private var input = NewFolderInputState()

    var parentName: String? {
        guard let pid = state.newFolderParentId else { return nil }
        return manager.folders.first { $0.id == pid }?.name
    }

    var body: some View {
        VStack(spacing: 20) {
            Text(state.newFolderParentId == nil ? "新建文件夹" : "新建子文件夹").font(.headline)
            if let p = parentName { Text("将在「\(p)」下创建").font(.caption).foregroundColor(.secondary) }
            TextField("文件夹名称", text: $input.name).textFieldStyle(.roundedBorder).onSubmit { create() }
            HStack(spacing: 12) {
                Button("取消") { state.showNewFolder = false }.keyboardShortcut(.cancelAction)
                Button("创建", action: create).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(input.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24).frame(width: 300)
    }

    private func create() {
        let name = input.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        _ = manager.createFolder(name: name, parentId: state.newFolderParentId)
        state.showNewFolder = false
    }
}
