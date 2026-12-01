import SwiftUI
import AppKit

// MARK: - 状态

final class NotesViewState: ObservableObject {
    @Published var selectedFolderId: UUID? = nil   // nil = 全部笔记
    @Published var selectedNoteId: UUID? = nil
    @Published var showNewFolder = false
    @Published var newFolderParentId: UUID? = nil
}

// MARK: - 主视图：三列 HSplitView（不嵌套 NavigationSplitView）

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

// MARK: - 列1：文件夹面板（Button 而非 List，避免选择失效）

struct NotesFolderPanel: View {
    @ObservedObject var manager: NotesManager
    @ObservedObject var state: NotesViewState

    var topFolders: [NoteFolder] {
        manager.folders.filter { $0.parentId == nil }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部栏
            HStack {
                Text("笔记").font(.headline).foregroundColor(.primary)
                Spacer()
                Button {
                    state.newFolderParentId = nil
                    state.showNewFolder = true
                } label: {
                    Image(systemName: "folder.badge.plus").foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("新建文件夹")
            }
            .padding(.horizontal, 12).padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(spacing: 2) {
                    // 全部笔记
                    FolderButton(
                        icon: "tray.full.fill",
                        name: "全部笔记",
                        count: manager.notes.count,
                        color: .accentColor,
                        isSelected: state.selectedFolderId == nil
                    ) {
                        state.selectedFolderId = nil
                        state.selectedNoteId = nil
                    }

                    Divider().padding(.horizontal, 8).padding(.vertical, 2)

                    // 文件夹
                    ForEach(topFolders) { folder in
                        FolderButton(
                            icon: folderIcon(folder),
                            name: folder.name,
                            count: manager.notes.filter { $0.folderId == folder.id }.count,
                            color: folderColor(folder),
                            isSelected: state.selectedFolderId == folder.id
                        ) {
                            state.selectedFolderId = folder.id
                            state.selectedNoteId = nil
                        }
                        // 子文件夹
                        ForEach(manager.folders.filter { $0.parentId == folder.id }) { sub in
                            FolderButton(
                                icon: "folder",
                                name: sub.name,
                                count: manager.notes.filter { $0.folderId == sub.id }.count,
                                color: .secondary,
                                isSelected: state.selectedFolderId == sub.id,
                                indent: true
                            ) {
                                state.selectedFolderId = sub.id
                                state.selectedNoteId = nil
                            }
                        }
                    }
                }
                .padding(.vertical, 6).padding(.horizontal, 4)
            }

            Spacer(minLength: 0)
        }
        .background(Color.secondary.opacity(0.04))
    }

    private func folderIcon(_ f: NoteFolder) -> String {
        switch f.defaultKey {
        case "meetings":  return "video.circle.fill"
        case "minutes":   return "doc.text.fill"
        case "dictation": return "mic.fill"
        case "transcribe":return "doc.badge.gearshape.fill"
        default:          return "folder.fill"
        }
    }

    private func folderColor(_ f: NoteFolder) -> Color {
        switch f.defaultKey {
        case "meetings":  return .blue
        case "minutes":   return .purple
        case "dictation": return .orange
        case "transcribe":return .green
        default:          return .accentColor
        }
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
                    .foregroundColor(isSelected ? .white : color)
                    .frame(width: 18)
                Text(name)
                    .font(.body)
                    .foregroundColor(isSelected ? .white : .primary)
                    .lineLimit(1)
                Spacer()
                if count > 0 {
                    Text("\(count)")
                        .font(.caption2)
                        .foregroundColor(isSelected ? .white.opacity(0.75) : .secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .padding(.leading, indent ? 14 : 0)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? color : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 列2：笔记列表

struct NotesListPanel: View {
    @ObservedObject var manager: NotesManager
    @ObservedObject var state: NotesViewState

    var notes: [AppNote] {
        let list = state.selectedFolderId == nil
            ? manager.notes
            : manager.notes.filter { $0.folderId == state.selectedFolderId }
        return list.sorted { $0.date > $1.date }
    }

    var folderName: String {
        guard let fid = state.selectedFolderId else { return "全部笔记" }
        return manager.folders.first { $0.id == fid }?.name ?? "笔记"
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部栏
            HStack {
                Text(folderName)
                    .font(.headline)
                Text("(\(notes.count))")
                    .font(.caption).foregroundColor(.secondary)
                Spacer()
                Button(action: createNote) {
                    Image(systemName: "square.and.pencil")
                        .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
                .help("新建笔记 (⌘N)")
                .keyboardShortcut("n", modifiers: .command)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)

            Divider()

            if notes.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "note.text").font(.largeTitle).foregroundColor(.secondary)
                    Text("没有笔记").foregroundColor(.secondary)
                    Button("新建笔记", action: createNote)
                        .buttonStyle(.borderedProminent).controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(notes) { note in
                            NoteRowButton(
                                note: note,
                                isSelected: state.selectedNoteId == note.id
                            ) {
                                state.selectedNoteId = note.id
                            }
                        }
                    }
                    .padding(.vertical, 6).padding(.horizontal, 4)
                }
            }
        }
        .background(Color(.windowBackgroundColor))
    }

    private func createNote() {
        let folderId: UUID
        if let sel = state.selectedFolderId,
           sel != NoteFolder.meetingsId, sel != NoteFolder.minutesId {
            folderId = sel
        } else {
            folderId = NoteFolder.dictationId
        }
        let note = AppNote(
            id: UUID(), title: "", date: Date(),
            folderId: folderId, segments: [],
            aiSummary: nil, tags: [],
            durationSeconds: 0, languageMode: "", sessionPath: nil
        )
        manager.saveNote(note)
        manager.notes.insert(note, at: 0)
        state.selectedNoteId = note.id
    }
}

struct NoteRowButton: View {
    let note: AppNote
    let isSelected: Bool
    let action: () -> Void

    var snippet: String {
        if let s = note.aiSummary, !s.isEmpty { return String(s.prefix(80)) }
        if let s = note.segments.first?.originalText, !s.isEmpty { return String(s.prefix(80)) }
        return ""
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(note.title.isEmpty ? "新笔记" : note.title)
                    .font(.body)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundColor(isSelected ? .white : .primary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(note.date, style: .date)
                    if note.durationSeconds > 0 {
                        Text("·")
                        Text("\(note.durationSeconds/60)分")
                    }
                }
                .font(.caption2)
                .foregroundColor(isSelected ? .white.opacity(0.75) : .secondary)
                if !snippet.isEmpty {
                    Text(snippet)
                        .font(.caption2)
                        .foregroundColor(isSelected ? .white.opacity(0.65) : .secondary)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("导出 Markdown") { NotesManager.shared.exportNote(note) }
            Divider()
            Button("删除", role: .destructive) {
                NotesManager.shared.deleteNote(note)
            }
        }
    }
}

// MARK: - 列3：笔记编辑器面板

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
                    .id(note.id)   // 切换笔记时重建 editor
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "note.text")
                        .font(.system(size: 48)).foregroundColor(.secondary)
                    Text("选择一条笔记").font(.title3).foregroundColor(.secondary)
                    Text("或点 ✏️ 新建").font(.caption).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(.textBackgroundColor))
    }
}

// MARK: - 笔记编辑器（独立组件，每次切换笔记重建）

final class NoteEditorState: ObservableObject {
    enum Tab: String, CaseIterable { case write = "笔记"; case transcript = "转写记录" }
    @Published var title = ""
    @Published var body = ""
    @Published var isDirty = false
    @Published var activeTab = Tab.write
}

struct NoteEditorView: View {
    let note: AppNote
    @ObservedObject var manager: NotesManager
    @StateObject private var s = NoteEditorState()

    var body: some View {
        VStack(spacing: 0) {
            // 标题
            TextField("标题", text: $s.title, onCommit: save)
                .font(.title2.bold())
                .textFieldStyle(.plain)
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
            }
            .font(.caption2).foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.bottom, 10)

            // Tab（只有录音笔记才显示）
            if !note.segments.isEmpty {
                Picker("", selection: $s.activeTab) {
                    ForEach(NoteEditorState.Tab.allCases, id: \.self) {
                        Text($0.rawValue).tag($0)
                    }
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
                            .foregroundColor(Color.secondary.opacity(0.6))
                            .font(.body)
                            .padding(.horizontal, 20).padding(.top, 14)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $s.body)
                        .font(.body)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .scrollContentBackground(.hidden)
                        .background(Color.clear)
                        .onChange(of: s.body) { _, _ in s.isDirty = true }
                }

            case .transcript:
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(note.segments.indices, id: \.self) { i in
                            let seg = note.segments[i]
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                                    Text(seg.speaker).font(.caption.bold()).foregroundColor(.accentColor)
                                    Text(seg.displayTimestamp).font(.caption2.monospaced()).foregroundColor(.secondary)
                                }
                                Text(seg.originalText).font(.body)
                                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
                                    .textSelection(.enabled)
                                if let t = seg.translatedText, !t.isEmpty {
                                    Text(t).font(.body).foregroundColor(.secondary)
                                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.05)))
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        Color.clear.frame(height: 20)
                    }
                    .padding(16)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if s.isDirty {
                    Button("保存", action: save)
                        .buttonStyle(.borderedProminent).controlSize(.small)
                }
                Button { manager.exportNote(note) } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                Menu {
                    ForEach(manager.folders.filter { $0.id != note.folderId }) { folder in
                        Button(folder.name) { manager.moveNote(note, to: folder.id) }
                    }
                } label: { Label("移动到", systemImage: "folder") }
            }
        }
        .onAppear {
            s.title = note.title
            s.body = note.aiSummary ?? ""
            s.isDirty = false
            if note.title.isEmpty { /* 光标已在 TextEditor，让用户先填正文 */ }
        }
        .onDisappear { save() }
    }

    private func save() {
        guard s.isDirty else { return }
        var updated = note
        updated.title = s.title.trimmingCharacters(in: .whitespaces).isEmpty ? "新笔记" : s.title
        updated.aiSummary = s.body.trimmingCharacters(in: .whitespaces).isEmpty ? nil : s.body
        manager.updateNote(updated)
        if let idx = manager.notes.firstIndex(where: { $0.id == note.id }) {
            manager.notes[idx] = updated
        }
        s.isDirty = false
    }
}

// MARK: - 新建文件夹

final class NewFolderInputState: ObservableObject {
    @Published var name = ""
}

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
            Text(state.newFolderParentId == nil ? "新建文件夹" : "新建子文件夹")
                .font(.headline)
            if let p = parentName {
                Text("将在「\(p)」下创建").font(.caption).foregroundColor(.secondary)
            }
            TextField("文件夹名称", text: $input.name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { create() }
            HStack(spacing: 12) {
                Button("取消") { state.showNewFolder = false }
                    .keyboardShortcut(.cancelAction)
                Button("创建", action: create)
                    .buttonStyle(.borderedProminent)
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
