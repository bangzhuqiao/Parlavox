import SwiftUI

// MARK: - Root App Content View

struct AppContentView: View {
    @StateObject private var navState = AppNavigationState()
    @EnvironmentObject var captureManager: AudioCaptureManager
    @EnvironmentObject var asrManager: ASREngineManager
    @StateObject private var floatingState = FloatingPanelState()

    var body: some View {
        NavigationSplitView {
            SidebarView(navState: navState)
                .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            Group {
                switch navState.selected {
                case .subtitle:  SubtitleContentView()
                case .summary:   AISummaryView()
                case .notes:     NotesListView()
                case .transcribe: FileTranscriptionView()
                case .backup:    BackupView()
                case .statistics: StatisticsView()
                case .settings:  SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            if navState.selected == .subtitle {
                ToolbarItemGroup(placement: .navigation) {
                    if captureManager.isRecording {
                        // 录制中：停止按钮 + 计时 + 当前模式
                        Button(action: stopRecording) {
                            Label("停止录制", systemImage: "stop.circle.fill")
                                .foregroundColor(.red)
                        }
                        .keyboardShortcut(".", modifiers: .command)

                        Text(formatDuration(captureManager.recordingDuration))
                            .font(.system(.body, design: .monospaced))
                            .foregroundColor(.red)

                        Text(asrManager.currentMeetingMode.displayName)
                            .font(.caption)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                            .foregroundColor(.accentColor)

                        // Whisper 加载状态（仅录制中显示）
                        if !asrManager.whisperLoaded {
                            Label("Whisper 加载中", systemImage: "arrow.down.circle")
                                .font(.caption).foregroundColor(.orange)
                        } else {
                            Label("Whisper ✅", systemImage: "checkmark.circle.fill")
                                .font(.caption).foregroundColor(.green)
                        }
                    } else {
                        // 未录制：3 个模式按钮
                        ForEach(MeetingMode.allCases) { mode in
                            Button(action: { startRecording(mode: mode) }) {
                                Label(mode.displayName, systemImage: mode.icon)
                            }
                            .help(modeHelp(mode))
                        }
                    }
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    if !captureManager.isRecording {
                        if !asrManager.segments.filter({ $0.type == .final }).isEmpty {
                            ExportMenuButton(segments: asrManager.segments)
                            Button(action: saveNote) {
                                Label("保存笔记", systemImage: "note.text.badge.plus")
                            }
                            .help("将当前字幕保存为笔记")
                        }
                    }

                    Toggle(isOn: $floatingState.isShowing) {
                        Label("悬浮字幕", systemImage: "rectangle.on.rectangle")
                    }
                    .toggleStyle(.button)
                    .help("显示/隐藏悬浮字幕窗")
                }
            }
        }
        .frame(minWidth: 800, minHeight: 500)
        .overlay(alignment: .top) { DiagnosticsBannerView() }
        .onAppear { Task { await StartupDiagnostics.shared.runAll() } }
    }

    private func startRecording(mode: MeetingMode) {
        asrManager.currentMeetingMode = mode
        Task {
            do {
                try await captureManager.startRecording()
            } catch {
                await MainActor.run {
                    let alert = NSAlert()
                    alert.messageText = "录制启动失败"
                    alert.informativeText = error.localizedDescription +
                        "\n\n请检查：\n• 麦克风权限（系统设置→隐私→麦克风）\n• 语音识别权限"
                    alert.alertStyle = .warning
                    alert.addButton(withTitle: "确定")
                    alert.runModal()
                }
            }
        }
    }

    private func stopRecording() {
        Task { await captureManager.stopRecording() }
    }

    private func modeHelp(_ mode: MeetingMode) -> String {
        switch mode {
        case .chinese:   return "中文会议：纯中文识别转写，不调翻译模型 (⌘1)"
        case .bilingual: return "中英会议：中英混合识别，原文展示，不调翻译模型 (⌘2)"
        case .english:   return "英文会议：英文识别 + 中文翻译，需要 Ollama (⌘3)"
        }
    }

    private func saveNote() {
        let segs = asrManager.segments.filter { $0.type == .final && !$0.originalText.isEmpty }
        guard !segs.isEmpty else { return }
        NotesManager.shared.createNoteFromRecording(
            segments: segs,
            durationSeconds: Int(captureManager.recordingDuration),
            languageMode: asrManager.currentMeetingMode.displayName
        )
    }

    private func formatDuration(_ t: TimeInterval) -> String {
        let h = Int(t) / 3600; let m = (Int(t) % 3600) / 60; let s = Int(t) % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - Subtitle Content View (替代原来的 MainWindowView)

struct SubtitleContentView: View {
    @EnvironmentObject var asrManager: ASREngineManager

    var body: some View {
        VStack(spacing: 0) {
            // 只在录制中且 Whisper 仍在加载时显示 banner，空闲时不打扰
            if asrManager.isRecording && !asrManager.whisperLoaded {
                WhisperLoadingBanner()
            }
            SubtitleScrollView(segments: asrManager.segments)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Floating Panel State

final class FloatingPanelState: ObservableObject {
    @Published var isShowing = false {
        didSet {
            if isShowing { FloatingSubtitlePanel.shared.show() }
            else { FloatingSubtitlePanel.shared.hide() }
        }
    }
}

// MARK: - Export Menu

struct ExportMenuButton: View {
    let segments: [TranscriptSegment]

    var body: some View {
        Menu {
            Button("导出 Markdown (.md)") { doExport("md") }
            Button("导出字幕 (.srt)") { doExport("srt") }
            Button("导出表格 (.csv)") { doExport("csv") }
        } label: {
            Label("导出", systemImage: "square.and.arrow.up")
        }
        .help("导出当前字幕")
    }

    private func doExport(_ ext: String) {
        let content: String
        switch ext {
        case "md":  content = ExportManager.exportMarkdown(segments: segments, sessionTitle: "会议记录")
        case "srt": content = ExportManager.exportSRT(segments: segments)
        default:    content = ExportManager.exportCSV(segments: segments)
        }
        if let url = ExportManager.saveToTemp(content, name: "会议记录.\(ext)") {
            NSWorkspace.shared.open(url)
        }
    }
}
