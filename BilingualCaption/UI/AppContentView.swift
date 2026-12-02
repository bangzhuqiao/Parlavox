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
                ToolbarItemGroup(placement: .primaryAction) {
                    let hasFinals = !asrManager.segments.filter({ $0.type == .final }).isEmpty
                    if hasFinals && !captureManager.isRecording {
                        ExportMenuButton(segments: asrManager.segments)
                        Button(action: saveNote) {
                            Label("保存笔记", systemImage: "note.text.badge.plus")
                        }
                        .disabled(floatingState.isSaving)
                        Button(action: { asrManager.segments.removeAll() }) {
                            Label("清空", systemImage: "trash")
                        }
                    }
                    Toggle(isOn: $floatingState.isShowing) {
                        Label("悬浮字幕", systemImage: "rectangle.on.rectangle")
                    }
                    .toggleStyle(.button)
                }
            }
        }
        .frame(minWidth: 800, minHeight: 500)
        .overlay(alignment: .top) { DiagnosticsBannerView() }
        .overlay(alignment: .bottom) {
            if floatingState.showNoteSavedToast {
                NoteSavedToast { navState.selected = .notes }
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: floatingState.showNoteSavedToast)
        .onAppear { Task { await StartupDiagnostics.shared.runAll() } }
        .onChange(of: captureManager.isRecording) { _, isRecording in
            // 停止录音后，延迟 1s（等笔记创建完成）显示 toast
            if !isRecording {
                Task {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    if !NotesManager.shared.notes.isEmpty {
                        floatingState.showNoteSavedToast = true
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        floatingState.showNoteSavedToast = false
                    }
                }
            }
        }
    }

    private func saveNote() {
        let segs = asrManager.segments.filter { $0.type == .final && !$0.originalText.isEmpty }
        guard !segs.isEmpty, !floatingState.isSaving else { return }
        floatingState.isSaving = true
        NotesManager.shared.createNoteFromRecording(
            segments: segs,
            durationSeconds: Int(captureManager.recordingDuration),
            languageMode: asrManager.currentMeetingMode.displayName
        )
        Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            floatingState.isSaving = false
        }
    }
}

// MARK: - Subtitle Content View

struct SubtitleContentView: View {
    @EnvironmentObject var captureManager: AudioCaptureManager
    @EnvironmentObject var asrManager: ASREngineManager

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 0) {
                RecordingControlBar(captureManager: captureManager, asrManager: asrManager)
                SubtitleScrollView(segments: asrManager.segments)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Whisper 加载中：右上角小浮标，不遮挡字幕
            if captureManager.isRecording && !asrManager.whisperLoaded {
                WhisperLoadingChip()
                    .padding(.top, 8).padding(.trailing, 12)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .topTrailing)))
            }
        }
    }
}

// MARK: - 录制控制栏

struct RecordingControlBar: View {
    @ObservedObject var captureManager: AudioCaptureManager
    @ObservedObject var asrManager: ASREngineManager

    var body: some View {
        Group {
            if captureManager.isRecording {
                // 录制中：状态栏
                HStack(spacing: 12) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 8, height: 8)

                    Text(captureManager.recordingDuration.durationString)
                        .font(.system(.body, design: .monospaced))
                        .foregroundColor(.red)

                    Text(asrManager.currentMeetingMode.displayName)
                        .font(.caption)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                        .foregroundColor(.accentColor)

                    if !asrManager.whisperLoaded {
                        Label("Whisper 加载中…", systemImage: "arrow.down.circle")
                            .font(.caption).foregroundColor(.orange)
                    }

                    Spacer()

                    Button(action: { Task { await captureManager.stopRecording() } }) {
                        Label("停止", systemImage: "stop.circle.fill")
                            .foregroundColor(.red)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red.opacity(0.15))
                    .keyboardShortcut(".", modifiers: .command)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.04))
                .overlay(Rectangle().frame(height: 1).foregroundColor(.red.opacity(0.15)), alignment: .bottom)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))

            } else {
                // 空闲：3 个模式按钮
                HStack(spacing: 12) {
                    Text("选择会议类型开始录制：")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    ForEach(MeetingMode.allCases) { mode in
                        Button(action: { startRecording(mode: mode) }) {
                            Label(mode.displayName, systemImage: mode.icon)
                                .frame(minWidth: 90)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .tint(modeTint(mode))
                        .help(modeHelp(mode))
                    }

                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(NSColor.windowBackgroundColor))
                .overlay(Rectangle().frame(height: 1).foregroundColor(Color(NSColor.separatorColor)), alignment: .bottom)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: captureManager.isRecording)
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

    private func modeTint(_ mode: MeetingMode) -> Color {
        switch mode {
        case .chinese:   return .blue
        case .bilingual: return .purple
        case .english:   return .orange
        }
    }

    private func modeHelp(_ mode: MeetingMode) -> String {
        switch mode {
        case .chinese:   return "中文会议：纯中文识别转写，不调翻译模型"
        case .bilingual: return "中英会议：中英混合识别，原文展示，不调翻译模型"
        case .english:   return "英文会议：英文识别 + 中文翻译（需要 Ollama）"
        }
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
    @Published var isSaving = false
    @Published var showNoteSavedToast = false
}

// MARK: - 笔记保存成功 Toast
struct NoteSavedToast: View {
    let onViewTapped: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.body)
            VStack(alignment: .leading, spacing: 1) {
                Text("笔记已保存").font(.subheadline.bold())
                Text("自动保存到会议录音文件夹").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("查看") { onViewTapped() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
        .padding(.horizontal, 20)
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
