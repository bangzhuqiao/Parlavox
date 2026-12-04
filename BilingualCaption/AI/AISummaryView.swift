import SwiftUI
import Foundation

// MARK: - 总结类型

enum SummaryType: String, CaseIterable {
    case brief      = "一句话简报"
    case structured = "结构化总结"
    case minutes    = "会议纪要"
    case analysis   = "深度分析"
    case sales      = "销售复盘"

    var prompt: String {
        switch self {
        case .brief:
            return "用一两句话总结以下会议的核心结论和最重要决定："
        case .structured:
            return "请结构化总结以下会议内容，包含：\n1. 核心议题\n2. 主要结论\n3. 待跟进事项（责任人/时间节点）\n4. 关键数据："
        case .minutes:
            return "请生成以下会议的正式会议纪要，格式包含：\n- 会议概要\n- 参会人（根据说话人标注）\n- 议题讨论\n- 决议事项\n- 下一步行动："
        case .analysis:
            return "请深度分析以下会议内容，包含：\n- 情感倾向与各方立场\n- 潜在风险点\n- 关键信息提取\n- 建议："
        case .sales:
            return "请按销售视角（SPIN 框架）分析以下会议，提取：\n- 客户痛点（Situation/Problem）\n- 隐含需求（Implication）\n- 客户期望（Need-payoff）\n- 下一步销售建议："
        }
    }

    var icon: String {
        switch self {
        case .brief:      return "text.quote"
        case .structured: return "list.bullet.rectangle"
        case .minutes:    return "doc.text"
        case .analysis:   return "magnifyingglass"
        case .sales:      return "chart.bar.xaxis"
        }
    }
}

// MARK: - AI 总结状态

@MainActor
final class AISummaryState: ObservableObject {
    @Published var ollamaAvailable = false
    @Published var generatingId: UUID? = nil
    @Published var generatedResults: [UUID: String] = [:]
    @Published var errorMessages: [UUID: String] = [:]
    @Published var savedNoteIds: [UUID: UUID] = [:]  // sourceNoteId → summaryNoteId

    // 直接从 NotesManager 读笔记列表（实时，不需要单独加载）
    var notes: [AppNote] { NotesManager.shared.notes.filter { !$0.isDeleted } }

    func checkOllama() async {
        let url = await OllamaSettingsManager.shared.endpointURL
        guard let u = URL(string: "\(url)/api/tags") else { return }
        let req = URLRequest(url: u, timeoutInterval: 3)
        ollamaAvailable = (try? await URLSession.shared.data(for: req)) != nil
    }

    // 把笔记的 segments 转成转写文本（原文 + 译文）
    func transcript(for note: AppNote) -> String? {
        let segs = note.segments.filter { !$0.originalText.isEmpty }
        guard !segs.isEmpty else { return nil }
        return segs.map { seg in
            var line = "[\(seg.displayTimestamp)] \(seg.speaker): \(seg.originalText)"
            if let t = seg.translatedText, !t.isEmpty { line += "\n  → \(t)" }
            return line
        }.joined(separator: "\n")
    }

    func generateSummary(for note: AppNote, type: SummaryType) async {
        guard ollamaAvailable else {
            errorMessages[note.id] = "Ollama 未运行，请先执行 ollama serve"
            return
        }
        guard let transcript = transcript(for: note), !transcript.isEmpty else {
            errorMessages[note.id] = "此笔记没有转写内容（segments 为空）"
            return
        }

        generatingId = note.id
        errorMessages[note.id] = nil

        let maxChars = 8000
        let input = transcript.count > maxChars
            ? String(transcript.prefix(maxChars)) + "\n...[内容过长已截断]"
            : transcript

        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd HH:mm"
        let dateStr = fmt.string(from: note.date)
        let prompt = """
        \(type.prompt)

        会议标题：\(note.title)
        日期：\(dateStr)
        时长：\(note.durationSeconds / 60)分钟
        语言模式：\(note.languageMode)

        ---

        \(input)
        """

        let model      = OllamaSettingsManager.shared.selectedModel
        let endpoint   = OllamaSettingsManager.shared.chatEndpoint
        let apiKey     = OllamaSettingsManager.shared.apiKey

        let body: [String: Any] = [
            "model": model,
            "stream": false,
            "think": false,
            "messages": [
                ["role": "system", "content": "你是一个专业的会议记录助手，擅长从会议转写中提炼关键信息。请用中文回答。"],
                ["role": "user",   "content": prompt]
            ],
            "options": ["temperature": 0.3, "num_predict": 1200]
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let url  = URL(string: endpoint) else {
            generatingId = nil
            errorMessages[note.id] = "Ollama 配置错误"
            return
        }

        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        req.httpBody = data

        guard let (resp, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: resp) as? [String: Any] else {
            generatingId = nil
            errorMessages[note.id] = "网络请求失败，请检查 Ollama 是否运行"
            return
        }

        if let err = json["error"] as? String {
            generatingId = nil
            errorMessages[note.id] = "Ollama 错误：\(err)"
            return
        }

        guard var content = (json["message"] as? [String: Any])?["content"] as? String else {
            generatingId = nil
            errorMessages[note.id] = "响应格式错误（无 message.content）"
            return
        }

        // 去掉思考标签
        for (open, close) in [("<think>", "</think>"), ("[thinking]", "[/thinking]")] {
            if let e = content.range(of: close) {
                content = String(content[e.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if content.hasPrefix(open) {
                content = ""
            }
        }

        generatedResults[note.id] = content
        generatingId = nil

        // 自动保存到"会议纪要"文件夹
        await saveToNotes(sourceNote: note, summary: content, summaryType: type)
    }

    private func saveToNotes(sourceNote: AppNote, summary: String, summaryType: SummaryType) async {
        let noteTitle = "[\(summaryType.rawValue)] \(sourceNote.title)"
        var summaryNote = AppNote(
            id: UUID(),
            title: noteTitle,
            date: Date(),
            folderId: NoteFolder.minutesId,
            segments: [],
            aiSummary: summary,
            tags: ["AI总结", summaryType.rawValue],
            durationSeconds: sourceNote.durationSeconds,
            languageMode: sourceNote.languageMode,
            sessionPath: sourceNote.sessionPath
        )
        NotesManager.shared.saveNote(summaryNote)
        NotesManager.shared.notes.insert(summaryNote, at: 0)
        savedNoteIds[sourceNote.id] = summaryNote.id
    }

    func saveToNotesPublic(note: AppNote, type: SummaryType) async {
        guard let summary = generatedResults[note.id] else { return }
        await saveToNotes(sourceNote: note, summary: summary, summaryType: type)
    }
}

// 选择状态单独放 ObservableObject，避免 SwiftUI macro plugin 崩溃
final class AISummarySelection: ObservableObject {
    @Published var selectedNoteId: UUID? = nil
    @Published var selectedType: SummaryType = .minutes
}

// MARK: - 主视图

struct AISummaryView: View {
    @StateObject private var state = AISummaryState()
    @StateObject private var selection = AISummarySelection()

    var body: some View {
        HSplitView {
            // 左侧：笔记列表
            NotePickerPanel(state: state, selection: selection)
                .frame(minWidth: 220, idealWidth: 260, maxWidth: 320)

            // 右侧：生成详情
            if let id = selection.selectedNoteId,
               let note = state.notes.first(where: { $0.id == id }) {
                SummaryPanel(note: note, state: state, selection: selection)
            } else {
                emptySplash
            }
        }
        .task { await state.checkOllama() }
    }

    private var emptySplash: some View {
        VStack(spacing: 16) {
            Image(systemName: "sparkles")
                .font(.system(size: 48)).foregroundColor(.secondary)
            Text("从左侧选择一条会议记录").font(.title3).foregroundColor(.secondary)
            Text("选择总结类型后点击「生成总结」").font(.body).foregroundColor(.secondary)
            if !state.ollamaAvailable {
                Label("需要 Ollama 运行才能生成总结", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundColor(.orange)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 笔记选择列表（左侧）

struct NotePickerPanel: View {
    @ObservedObject var state: AISummaryState
    @ObservedObject var selection: AISummarySelection
    @ObservedObject private var manager = NotesManager.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Circle()
                    .fill(state.ollamaAvailable ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(state.ollamaAvailable ? "Ollama 已连接" : "Ollama 未运行")
                    .font(.caption2)
                    .foregroundColor(state.ollamaAvailable ? .green : .orange)
                Spacer()
                Button("刷新") { Task { await state.checkOllama() } }
                    .font(.caption2).buttonStyle(.plain).foregroundColor(.accentColor)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.secondary.opacity(0.06))

            Divider()

            let notes = state.notes
            if notes.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text").font(.largeTitle).foregroundColor(.secondary)
                    Text("暂无会议记录").foregroundColor(.secondary)
                    Text("录音结束后会出现在这里").font(.caption).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(notes, id: \.id, selection: $selection.selectedNoteId) { note in
                    NotePickerRow(note: note, state: state)
                        .tag(note.id)
                }
                .listStyle(.inset)
            }
        }
    }
}

struct NotePickerRow: View {
    let note: AppNote
    @ObservedObject var state: AISummaryState
    // 内联重命名状态
    @ObservedObject private var renameState = RenameState()

    var isGenerating: Bool { state.generatingId == note.id }
    var hasResult: Bool { state.generatedResults[note.id] != nil }
    var isSaved: Bool { state.savedNoteIds[note.id] != nil }
    var hasContent: Bool { state.transcript(for: note) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            // 标题：编辑模式用 TextField，否则用 Text
            if renameState.isEditing {
                TextField("", text: $renameState.text)
                    .font(.subheadline)
                    .textFieldStyle(.plain)
                    .onSubmit { commitRename() }
                    .onExitCommand { renameState.isEditing = false }
            } else {
                Text(note.title)
                    .font(.subheadline)
                    .lineLimit(1)
                    // 双击直接开始编辑
                    .onTapGesture(count: 2) { startRename() }
            }

            HStack(spacing: 4) {
                Text(note.date, style: .date).font(.caption2).foregroundColor(.secondary)
                if note.durationSeconds > 0 {
                    Text("·").foregroundColor(.secondary)
                    Text(note.durationSeconds.durationString).font(.caption2).foregroundColor(.secondary)
                }
                Text("·").foregroundColor(.secondary)
                Text("\(note.segments.count) 段").font(.caption2).foregroundColor(.secondary)
            }
            if isGenerating {
                Label("生成中…", systemImage: "arrow.clockwise").font(.caption2).foregroundColor(.orange)
            } else if isSaved {
                Label("已保存总结", systemImage: "checkmark.circle.fill").font(.caption2).foregroundColor(.green)
            } else if hasResult {
                Label("总结已生成", systemImage: "sparkles").font(.caption2).foregroundColor(.accentColor)
            } else if !hasContent {
                Label("无转写内容", systemImage: "exclamationmark.triangle").font(.caption2).foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 2)
        // 右键菜单
        .contextMenu {
            Button("重命名") { startRename() }
            Divider()
            Button("复制标题") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(note.title, forType: .string)
            }
        }
    }

    private func startRename() {
        renameState.text = note.title
        renameState.isEditing = true
    }

    private func commitRename() {
        let newTitle = renameState.text.trimmingCharacters(in: .whitespacesAndNewlines)
        renameState.isEditing = false
        guard !newTitle.isEmpty, newTitle != note.title else { return }
        var updated = note
        updated.title = newTitle
        NotesManager.shared.updateNote(updated)
    }
}

// 独立 ObservableObject 存重命名状态，避免 @State macro plugin 问题
private final class RenameState: ObservableObject {
    @Published var isEditing = false
    @Published var text = ""
}

// MARK: - 总结面板（右侧）

struct SummaryPanel: View {
    let note: AppNote
    @ObservedObject var state: AISummaryState
    @ObservedObject var selection: AISummarySelection

    private var selectedType: SummaryType { selection.selectedType }

    var isGenerating: Bool { state.generatingId == note.id }
    var result: String? { state.generatedResults[note.id] }
    var error: String? { state.errorMessages[note.id] }
    var isSaved: Bool { state.savedNoteIds[note.id] != nil }
    var hasContent: Bool { state.transcript(for: note) != nil }

    var body: some View {
        VStack(spacing: 0) {
            // ── 顶部控制栏 ──
            VStack(alignment: .leading, spacing: 10) {
                // 会议信息
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.title).font(.title2.bold())
                        HStack(spacing: 8) {
                            Label(DateFormatter.localizedString(from: note.date, dateStyle: .medium, timeStyle: .short),
                                  systemImage: "calendar")
                            if note.durationSeconds > 0 {
                                Label(note.durationSeconds.durationString, systemImage: "clock")
                            }
                            Label("\(note.segments.count) 段转写", systemImage: "text.alignleft")
                        }
                        .font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                }

                // ── 5 种总结类型选择（真正可点击，立即生效） ──
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(SummaryType.allCases, id: \.self) { type in
                            Button(action: { selection.selectedType = type }) {
                                Label(type.rawValue, systemImage: type.icon)
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(selectedType == type ? .accentColor : nil)
                            .background(
                                selectedType == type
                                    ? RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.1))
                                    : nil
                            )
                        }
                    }
                }

                // ── 生成按钮区 ──
                HStack(spacing: 10) {
                    Button {
                        Task { await state.generateSummary(for: note, type: selectedType) }
                    } label: {
                        if isGenerating {
                            Label("生成中…", systemImage: "arrow.clockwise")
                        } else {
                            Label("生成「\(selectedType.rawValue)」", systemImage: "sparkles")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!state.ollamaAvailable || isGenerating || !hasContent)

                    // 状态提示
                    if !state.ollamaAvailable {
                        Label("需要 Ollama", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundColor(.orange)
                    } else if !hasContent {
                        Label("无转写内容，无法总结", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundColor(.orange)
                    } else if isSaved {
                        Label("已保存到「会议纪要」", systemImage: "checkmark.circle.fill")
                            .font(.caption).foregroundColor(.green)
                    } else if result != nil {
                        Button("保存到「会议纪要」") {
                            Task { await state.saveToNotesPublic(note: note, type: selectedType) }
                        }
                        .buttonStyle(.bordered)
                    }

                    Spacer()

                    if let r = result {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(r, forType: .string)
                        } label: {
                            Label("复制", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            .padding(16)
            .background(Color.secondary.opacity(0.04))

            Divider()

            // ── 内容区 ──
            ScrollView {
                if let err = error {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                        Text(err).foregroundColor(.secondary)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if let r = result {
                    Text(r)
                        .font(.body)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                } else if isGenerating {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在生成「\(selectedType.rawValue)」…").foregroundColor(.secondary)
                        Text("基于 \(OllamaSettingsManager.shared.selectedModel) 分析 \(note.segments.count) 段转写内容")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: selectedType.icon)
                            .font(.system(size: 36)).foregroundColor(.secondary)
                        Text("选择总结类型后点击「生成」").foregroundColor(.secondary)
                        if hasContent {
                            Text("将分析 \(note.segments.count) 段、约 \(note.segments.map { $0.originalText.count }.reduce(0, +)) 字的转写内容")
                                .font(.caption).foregroundColor(.secondary)
                        } else {
                            Text("⚠️ 此笔记没有转写内容（可能是空笔记或仅含 AI 总结）")
                                .font(.caption).foregroundColor(.orange)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                }
            }
        }
    }
}
