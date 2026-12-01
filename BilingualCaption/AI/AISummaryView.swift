import SwiftUI
import Foundation

// MARK: - 会话记录（来自 sessions 目录）

struct SessionRecord: Identifiable {
    let id: UUID
    let title: String
    let date: Date
    let durationSeconds: Int
    let languageMode: String
    let sessionPath: URL
    let transcriptMD: String?   // 双语转写内容（用于 AI 总结输入）
    let segmentCount: Int

    var displayDuration: String {
        let m = durationSeconds / 60; let s = durationSeconds % 60
        return String(format: "%d:%02d", m, s)
    }
}

// MARK: - AI 总结状态

final class AISummaryState: ObservableObject {
    @Published var sessions: [SessionRecord] = []
    @Published var isLoadingSessions = false
    @Published var generatingId: UUID? = nil        // 正在生成总结的会话 ID
    @Published var generatedResults: [UUID: String] = [:]  // 已生成的总结
    @Published var errorMessages: [UUID: String] = [:]
    @Published var ollamaAvailable = false
    @Published var savedNoteIds: [UUID: UUID] = [:]  // sessionId → noteId（已保存到笔记）

    private let sessionsDir: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BilingualCaption/sessions")
    }()

    func checkOllama() async {
        let endpointForCheck = await OllamaSettingsManager.shared.endpointURL
        guard let url = URL(string: "\(endpointForCheck)/api/tags") else { return }
        let req = URLRequest(url: url, timeoutInterval: 2)
        let available = (try? await URLSession.shared.data(for: req)) != nil
        await MainActor.run { ollamaAvailable = available }
    }

    func loadSessions() async {
        await MainActor.run { isLoadingSessions = true }
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: sessionsDir, includingPropertiesForKeys: [.creationDateKey],
            options: .skipsHiddenFiles
        ) else {
            await MainActor.run { isLoadingSessions = false }
            return
        }

        var loaded: [SessionRecord] = []
        for dir in dirs {
            guard let meta = loadMeta(from: dir) else { continue }
            loaded.append(meta)
        }
        let sorted = loaded.sorted { $0.date > $1.date }
        await MainActor.run { sessions = sorted; isLoadingSessions = false }
    }

    private func loadMeta(from dir: URL) -> SessionRecord? {
        let metaURL = dir.appendingPathComponent("session_meta.json")
        guard let data = try? Data(contentsOf: metaURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            // 没有 meta，尝试从目录名推断
            let name = dir.lastPathComponent
            let date = (try? dir.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            let mdURL = dir.appendingPathComponent("transcript.md")
            let md = try? String(contentsOf: mdURL, encoding: .utf8)
            return SessionRecord(
                id: UUID(), title: name, date: date,
                durationSeconds: 0, languageMode: "auto",
                sessionPath: dir, transcriptMD: md, segmentCount: 0
            )
        }

        let sessionId = (json["session_id"] as? String).flatMap { UUID(uuidString: $0) } ?? UUID()
        let title = json["title"] as? String ?? dir.lastPathComponent
        let duration = json["duration_seconds"] as? Int ?? 0
        let langMode = json["language_mode"] as? String ?? "auto"
        let date: Date
        if let dateStr = json["date"] as? String {
            let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
            date = fmt.date(from: dateStr) ?? Date()
        } else {
            date = (try? dir.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        }

        // 读取 transcript.md 作为总结输入
        let mdURL = dir.appendingPathComponent("transcript.md")
        let md = try? String(contentsOf: mdURL, encoding: .utf8)

        return SessionRecord(
            id: sessionId, title: title, date: date,
            durationSeconds: duration, languageMode: langMode,
            sessionPath: dir, transcriptMD: md, segmentCount: 0
        )
    }

    func generateSummary(for session: SessionRecord, type: SummaryType) async {
        guard ollamaAvailable else {
            await MainActor.run { errorMessages[session.id] = "Ollama 未运行，请先执行 ollama serve" }
            return
        }
        guard let transcript = session.transcriptMD, !transcript.isEmpty else {
            await MainActor.run { errorMessages[session.id] = "此会话没有转写内容" }
            return
        }

        await MainActor.run {
            generatingId = session.id
            errorMessages[session.id] = nil
        }

        // 截断过长内容（Ollama 上下文限制）
        let maxChars = 8000
        let input = transcript.count > maxChars
            ? String(transcript.prefix(maxChars)) + "\n...[内容过长已截断]"
            : transcript

        let prompt = type.prompt + "\n\n会议标题：\(session.title)\n日期：\(session.date.formatted(date: .long, time: .shortened))\n时长：\(session.displayDuration)\n\n---\n\n\(input)"

        let model = await OllamaSettingsManager.shared.selectedModel
        let endpoint = await OllamaSettingsManager.shared.chatEndpoint
        let apiKey = await OllamaSettingsManager.shared.apiKey
        let disableThinking = await OllamaSettingsManager.shared.disableThinking

        let body: [String: Any] = [
            "model": model, "stream": false,
            "messages": [
                ["role": "system", "content": "你是一个专业的会议记录助手，擅长从会议转写中提炼关键信息。请用中文回答。"],
                ["role": "user", "content": prompt]
            ],
            "options": ["temperature": 0.3, "num_predict": 1000]
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let url = URL(string: endpoint) else {
            await MainActor.run { generatingId = nil; errorMessages[session.id] = "配置错误" }
            return
        }

        var req = URLRequest(url: url, timeoutInterval: 90)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        req.httpBody = data

        guard let (resp, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: resp) as? [String: Any],
              var content = (json["message"] as? [String: Any])?["content"] as? String else {
            await MainActor.run {
                generatingId = nil
                errorMessages[session.id] = "总结生成失败，请检查 Ollama 状态"
            }
            return
        }

        // 去掉思考标签
        if disableThinking {
            if let start = content.range(of: "<think>"), let end = content.range(of: "</think>") {
                content = String(content[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        await MainActor.run {
            generatedResults[session.id] = content
            generatingId = nil
        }

        // 自动保存到"会议纪要"文件夹
        await saveToNotes(session: session, summary: content, summaryType: type)
    }

    private func saveToNotes(session: SessionRecord, summary: String, summaryType: SummaryType) async {
        let noteTitle = "[\(summaryType.rawValue)] \(session.title)"
        let content = """
        # \(noteTitle)

        **原始会议：** \(session.title)
        **日期：** \(session.date.formatted(date: .long, time: .shortened))
        **时长：** \(session.displayDuration)
        **语言模式：** \(session.languageMode)
        **总结类型：** \(summaryType.rawValue)

        ---

        \(summary)
        """

        var note = AppNote(
            id: UUID(), title: noteTitle, date: Date(),
            folderId: NoteFolder.minutesId,  // 自动放入"会议纪要"文件夹
            segments: [], aiSummary: summary,
            tags: ["AI总结", summaryType.rawValue],
            durationSeconds: session.durationSeconds,
            languageMode: session.languageMode,
            sessionPath: session.sessionPath.path
        )
        note.segments = []  // 总结型笔记不带原始段落

        await MainActor.run {
            NotesManager.shared.saveNote(note)
            NotesManager.shared.notes.insert(note, at: 0)
            savedNoteIds[session.id] = note.id
        }
    }
}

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

// MARK: - 主视图

struct AISummaryView: View {
    @EnvironmentObject var asrManager: ASREngineManager
    @StateObject private var state = AISummaryState()
    @StateObject private var typeState = SummaryTypeState()

    var body: some View {
        NavigationSplitView {
            // 左侧：会话列表
            SessionListView(state: state, typeState: typeState)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 320)
        } detail: {
            // 右侧：总结内容
            SummaryDetailView(state: state, typeState: typeState)
        }
        .navigationTitle("AI 总结")
        .task {
            await state.checkOllama()
            await state.loadSessions()
        }
    }
}

final class SummaryTypeState: ObservableObject {
    @Published var selectedType: SummaryType = .minutes
    @Published var selectedSessionId: UUID? = nil
}

// MARK: - 会话列表（左侧）

struct SessionListView: View {
    @ObservedObject var state: AISummaryState
    @ObservedObject var typeState: SummaryTypeState

    var body: some View {
        VStack(spacing: 0) {
            // Ollama 状态横幅
            HStack(spacing: 6) {
                Circle().fill(state.ollamaAvailable ? Color.green : Color.orange).frame(width: 7, height: 7)
                Text(state.ollamaAvailable ? "Ollama 已连接" : "Ollama 未运行")
                    .font(.caption2)
                    .foregroundColor(state.ollamaAvailable ? .green : .orange)
                Spacer()
                Button("刷新") { Task { await state.loadSessions() } }
                    .font(.caption2).buttonStyle(.plain).foregroundColor(.accentColor)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.secondary.opacity(0.06))

            Divider()

            if state.isLoadingSessions {
                VStack { ProgressView("加载会话…") }.frame(maxHeight: .infinity)
            } else if state.sessions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "waveform").font(.largeTitle).foregroundColor(.secondary)
                    Text("暂无会话记录").foregroundColor(.secondary)
                    Text("录音结束后会出现在这里").font(.caption).foregroundColor(.secondary)
                }
                .frame(maxHeight: .infinity)
            } else {
                List(state.sessions, selection: $typeState.selectedSessionId) { session in
                    SessionRowView(session: session, state: state)
                        .tag(session.id)
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("会话记录 (\(state.sessions.count))")
    }
}

struct SessionRowView: View {
    let session: SessionRecord
    @ObservedObject var state: AISummaryState

    var isSaved: Bool { state.savedNoteIds[session.id] != nil }
    var isGenerating: Bool { state.generatingId == session.id }
    var hasResult: Bool { state.generatedResults[session.id] != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.title).font(.headline).lineLimit(1)
            HStack(spacing: 6) {
                Text(session.date, style: .date).font(.caption2).foregroundColor(.secondary)
                if session.durationSeconds > 0 {
                    Text("·").foregroundColor(.secondary)
                    Text(session.displayDuration).font(.caption2).foregroundColor(.secondary)
                }
            }
            HStack(spacing: 4) {
                if isGenerating {
                    ProgressView().scaleEffect(0.5)
                    Text("生成中…").font(.caption2).foregroundColor(.orange)
                } else if isSaved {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.green).font(.caption2)
                    Text("已保存到会议纪要").font(.caption2).foregroundColor(.green)
                } else if hasResult {
                    Image(systemName: "doc.text.fill").foregroundColor(.accentColor).font(.caption2)
                    Text("已生成，待保存").font(.caption2).foregroundColor(.accentColor)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 总结详情（右侧）

struct SummaryDetailView: View {
    @ObservedObject var state: AISummaryState
    @ObservedObject var typeState: SummaryTypeState
    @EnvironmentObject var asrManager: ASREngineManager

    var selectedSession: SessionRecord? {
        state.sessions.first { $0.id == typeState.selectedSessionId }
    }

    var body: some View {
        if let session = selectedSession {
            SessionSummaryPanel(session: session, state: state, typeState: typeState)
        } else {
            // 空状态
            VStack(spacing: 16) {
                Image(systemName: "sparkles").font(.system(size: 48)).foregroundColor(.secondary)
                Text("选择左侧一条会话记录").font(.title3).foregroundColor(.secondary)
                Text("选择总结类型后点击「生成总结」")
                    .font(.body).foregroundColor(.secondary)
                if !state.ollamaAvailable {
                    Label("需要 Ollama 运行才能生成总结", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundColor(.orange)
                        .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct SessionSummaryPanel: View {
    let session: SessionRecord
    @ObservedObject var state: AISummaryState
    @ObservedObject var typeState: SummaryTypeState

    var isGenerating: Bool { state.generatingId == session.id }
    var result: String? { state.generatedResults[session.id] }
    var error: String? { state.errorMessages[session.id] }
    var isSaved: Bool { state.savedNoteIds[session.id] != nil }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部：会话信息 + 控制
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.title).font(.title2.bold())
                        HStack(spacing: 8) {
                            Label(session.date.formatted(date: .long, time: .shortened), systemImage: "calendar")
                            if session.durationSeconds > 0 {
                                Label(session.displayDuration, systemImage: "clock")
                            }
                            Label(session.languageMode, systemImage: "globe")
                        }
                        .font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                }

                // 总结类型选择
                HStack(spacing: 8) {
                    Text("总结类型：").font(.caption).foregroundColor(.secondary)
                    ForEach(SummaryType.allCases, id: \.self) { type in
                        Button(action: { typeState.selectedType = type }) {
                            Label(type.rawValue, systemImage: type.icon)
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .tint(typeState.selectedType == type ? .accentColor : .secondary)
                    }
                }

                // 生成按钮
                HStack(spacing: 12) {
                    Button(action: {
                        Task { await state.generateSummary(for: session, type: typeState.selectedType) }
                    }) {
                        if isGenerating {
                            Label("生成中…", systemImage: "arrow.clockwise")
                        } else {
                            Label("生成\(typeState.selectedType.rawValue)", systemImage: "sparkles")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!state.ollamaAvailable || isGenerating || session.transcriptMD == nil)

                    if !state.ollamaAvailable {
                        Text("需要 Ollama 运行").font(.caption).foregroundColor(.orange)
                    }

                    if isSaved {
                        Label("已保存到「会议纪要」", systemImage: "checkmark.circle.fill")
                            .font(.caption).foregroundColor(.green)
                    } else if result != nil {
                        Button("保存到「会议纪要」") {
                            Task { await state.saveToNotesPublic(session: session, type: typeState.selectedType) }
                        }
                        .buttonStyle(.bordered)
                    }

                    Spacer()
                    if let r = result {
                        Button("复制") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(r, forType: .string)
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            .padding(16)
            .background(Color.secondary.opacity(0.04))

            Divider()

            // 总结内容区
            ScrollView {
                if let error = error {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                        Text(error).foregroundColor(.secondary)
                    }
                    .padding()
                } else if let result = result {
                    Text(result)
                        .font(.body)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                } else if isGenerating {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在生成\(typeState.selectedType.rawValue)…").foregroundColor(.secondary)
                        Text("基于 \(OllamaSettingsManager.shared.selectedModel) 分析会议内容")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 60)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: typeState.selectedType.icon)
                            .font(.system(size: 36)).foregroundColor(.secondary)
                        Text("选择总结类型后点击「生成」").foregroundColor(.secondary)
                        if let md = session.transcriptMD {
                            Text("将分析 \(md.count) 字的转写内容")
                                .font(.caption).foregroundColor(.secondary)
                        } else {
                            Text("⚠️ 此会话没有转写内容").font(.caption).foregroundColor(.orange)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                }
            }
        }
    }
}

// 把 saveToNotes 暴露为 public 方法
extension AISummaryState {
    func saveToNotesPublic(session: SessionRecord, type: SummaryType) async {
        guard let summary = generatedResults[session.id] else { return }
        await saveToNotes(session: session, summary: summary, summaryType: type)
    }
}
