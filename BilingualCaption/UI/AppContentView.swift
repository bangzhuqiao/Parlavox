import SwiftUI

// MARK: - Root App Content View

struct AppContentView: View {
    @StateObject private var navState = AppNavigationState()
    @EnvironmentObject var captureManager: AudioCaptureManager
    @EnvironmentObject var asrManager: ASREngineManager
    @StateObject private var floatingState = FloatingPanelState()
    @StateObject private var langState = LanguageModeMenuState()

    var body: some View {
        NavigationSplitView {
            SidebarView(navState: navState)
                .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            Group {
                switch navState.selected {
                case .subtitle:
                    SubtitleContentView()
                case .summary:
                    AISummaryView()
                case .notes:
                    NotesListView()
                case .transcribe:
                    FileTranscriptionView()
                case .backup:
                    BackupView()
                case .statistics:
                    StatisticsView()
                case .settings:
                    SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            // 录制按钮组：只在"会议字幕"页显示
            if navState.selected == .subtitle {
                ToolbarItemGroup(placement: .navigation) {
                    Button(action: toggleRecording) {
                        Label(
                            captureManager.isRecording ? "停止录制" : "开始录制",
                            systemImage: captureManager.isRecording ? "stop.circle.fill" : "record.circle"
                        )
                        .foregroundColor(captureManager.isRecording ? .red : .primary)
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .help(captureManager.isRecording ? "停止录制 (⌘.)" : "开始录制 (⌘R)")

                    if captureManager.isRecording {
                        Text(formatDuration(captureManager.recordingDuration))
                            .font(.system(.body, design: .monospaced))
                            .foregroundColor(.red)
                    }
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    if !asrManager.segments.filter({ $0.type == .final }).isEmpty {
                        ExportMenuButton(segments: asrManager.segments)
                    }

                    Picker("语言", selection: $langState.selectedMode) {
                        ForEach(LanguageMode.allCases.filter { $0 != .fast && $0 != .fallback }, id: \.self) {
                            Text($0.displayName).tag($0)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 110)
                    .onChange(of: langState.selectedMode) { _, mode in
                        asrManager.switchLanguageMode(mode)
                    }

                    if asrManager.isRecording {
                        if asrManager.whisperLoaded {
                            Label("Whisper ✅", systemImage: "checkmark.circle.fill")
                                .font(.caption).foregroundColor(.green)
                        } else {
                            Label("Whisper 加载中", systemImage: "arrow.down.circle")
                                .font(.caption).foregroundColor(.orange)
                        }
                    }

                    Toggle(isOn: $floatingState.isShowing) {
                        Label("悬浮字幕", systemImage: "rectangle.on.rectangle")
                    }
                    .toggleStyle(.button)
                    .help("显示/隐藏悬浮字幕窗")

                    if !asrManager.segments.filter({ $0.type == .final }).isEmpty && !captureManager.isRecording {
                        Button(action: saveNote) {
                            Label("保存笔记", systemImage: "note.text.badge.plus")
                        }
                        .help("将当前字幕保存为笔记")
                    }
                }
            }
        }
        .frame(minWidth: 800, minHeight: 500)
        .overlay(alignment: .top) {
            DiagnosticsBannerView()
        }
        .onAppear {
            Task { await StartupDiagnostics.shared.runAll() }
        }
    }

    private func toggleRecording() {
        Task {
            if captureManager.isRecording {
                await captureManager.stopRecording()
            } else {
                do {
                    try await captureManager.startRecording()
                } catch {
                    // 显示错误弹窗，让用户知道为什么录制失败
                    await MainActor.run {
                        let alert = NSAlert()
                        alert.messageText = "录制启动失败"
                        alert.informativeText = error.localizedDescription + "\n\n请检查：\n• 麦克风权限是否已授权（系统设置→隐私→麦克风）\n• 语音识别权限是否已授权"
                        alert.alertStyle = .warning
                        alert.addButton(withTitle: "确定")
                        alert.runModal()
                    }
                }
            }
        }
    }

    private func saveNote() {
        let finalSegs = asrManager.segments.filter { $0.type == .final && !$0.originalText.isEmpty }
        guard !finalSegs.isEmpty else { return }
        NotesManager.shared.createNoteFromRecording(
            segments: finalSegs,
            durationSeconds: Int(captureManager.recordingDuration),
            languageMode: asrManager.currentLanguageMode == .chinesePrimary ? "zh→en" : "en→zh"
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
            if !asrManager.whisperLoaded {
                WhisperLoadingBanner()
            }
            SubtitleScrollView(segments: asrManager.segments)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Language Mode State

final class LanguageModeMenuState: ObservableObject {
    @Published var selectedMode: LanguageMode = .auto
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
