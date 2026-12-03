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
                        // 笔记由 stop() 自动创建，这里只提供导出和清空
                        // 不再有"保存笔记"按钮，防止一场会议创建多篇笔记
                        ExportMenuButton(segments: asrManager.segments)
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
            // 停止录音后等 ASR 建完笔记再显示 Toast
            // 记录停止前的笔记数量，只有新增了才弹出
            if !isRecording {
                let countBefore = NotesManager.shared.notes.count
                Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if NotesManager.shared.notes.count > countBefore {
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
        VStack(spacing: 0) {
            RecordingControlBar(captureManager: captureManager, asrManager: asrManager)

            SubtitleScrollView(segments: asrManager.segments)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 底部状态栏：三层模型进度（始终可见，不遮字幕）
            ModelStatusBar()
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        .animation(.easeInOut(duration: 0.3), value: asrManager.whisperLoaded)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

// MARK: - 三层模型底部状态栏

struct ModelStatusBar: View {
    @EnvironmentObject var asrManager: ASREngineManager
    @StateObject private var upgrade = ModelAutoUpgrade.shared
    @StateObject private var monitor = WhisperDownloadMonitor.shared
    @ObservedObject private var ollamaSettings = OllamaSettingsManager.shared
    @AppStorage("whisperModelId") private var whisperModelId: String = "openai_whisper-large-v3-v20240930_turbo_632MB"

    private let whisperModels: [(id: String, label: String)] = [
        ("openai_whisper-small",                           "Whisper Small"),
        ("openai_whisper-large-v3-v20240930_turbo_632MB",  "Whisper Turbo 精简 ★"),
        ("openai_whisper-large-v3_turbo",                  "Whisper Turbo 完整"),
        ("openai_whisper-large-v3-v20240930_626MB",        "Whisper Large-v3 精简"),
        ("openai_whisper-large-v3",                        "Whisper Large-v3"),
    ]

    private var whisperLabel: String {
        whisperModels.first { $0.id == whisperModelId }?.label
            ?? whisperModelId.components(separatedBy: "_").last ?? whisperModelId
    }

    // 翻译可用：从最近的 debugLog 条目推断
    private var translationReady: Bool {
        asrManager.debugLog.reversed().first { $0.contains("Ollama") }?.contains("✅") == true
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                // ── 语音识别模型选择器 ──
                Menu {
                    ForEach(whisperModels, id: \.id) { m in
                        Button {
                            whisperModelId = m.id
                            UserDefaults.standard.set(m.id, forKey: "whisperModelId")
                            Task { await asrManager.reloadWhisperForCurrentSettings() }
                        } label: {
                            Label(m.label, systemImage: m.id == whisperModelId ? "checkmark" : "")
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform").font(.caption2).foregroundStyle(.secondary)
                        if asrManager.whisperLoaded {
                            Text(whisperLabel).font(.caption2)
                            Image(systemName: "chevron.down").font(.system(size: 8)).foregroundStyle(.secondary)
                        } else if monitor.isDownloading {
                            Text("下载 \(Int(monitor.downloadProgress * 100))%").font(.caption2).foregroundStyle(.secondary)
                            ProgressView(value: monitor.downloadProgress).frame(width: 50).scaleEffect(y: 0.6)
                        } else {
                            ProgressView().scaleEffect(0.5).frame(width: 10, height: 10)
                            Text("编译中…").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Divider().frame(height: 12).padding(.horizontal, 4)

                // ── 翻译模型选择器 ──
                Menu {
                    ForEach(["qwen3:4b", "qwen3:8b", "qwen2.5:3b", "qwen2.5:7b",
                             "llama3.2:3b", "mistral:7b"], id: \.self) { m in
                        Button {
                            ollamaSettings.selectedModel = m
                        } label: {
                            Label(m, systemImage: m == ollamaSettings.selectedModel ? "checkmark" : "")
                        }
                    }
                    Divider()
                    Text("在设置页配置更多模型").font(.caption2)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "globe").font(.caption2).foregroundStyle(.secondary)
                        Text(ollamaSettings.selectedModel).font(.caption2)
                        Circle()
                            .fill(translationReady ? Color.green : Color.orange)
                            .frame(width: 5, height: 5)
                        Image(systemName: "chevron.down").font(.system(size: 8)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Spacer()

                // 如果 Whisper 还在下载，右侧显示进度文字
                if !asrManager.whisperLoaded && monitor.isDownloading {
                    Text(monitor.downloadedText).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        .padding(.trailing, 8)
                }
            }
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(Color(NSColor.windowBackgroundColor))
        }
        .onAppear { monitor.startMonitoring() }
        .onDisappear { monitor.stopMonitoring() }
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
