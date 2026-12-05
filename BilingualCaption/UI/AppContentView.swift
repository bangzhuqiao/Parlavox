// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI

// MARK: - Root App Content View

struct AppContentView: View {
    @StateObject private var navState = AppNavigationState()
    @EnvironmentObject var captureManager: AudioCaptureManager
    @EnvironmentObject var asrManager: ASREngineManager
    @StateObject private var floatingState = FloatingPanelState()
    @AppStorage("app.mainNavCollapsed") private var mainNavCollapsed = false

    var body: some View {
        HStack(spacing: 0) {
            if mainNavCollapsed {
                MainNavRail(navState: navState)
            } else {
                SidebarView(navState: navState).frame(width: 200)
            }
            ColumnDivider(collapseHandle: (mainNavCollapsed, {
                withAnimation(.easeInOut(duration: 0.2)) { mainNavCollapsed.toggle() }
            }))
            Group {
                switch navState.selected {
                case .subtitle:   SubtitleContentView()
                case .notes:      MeetingLibraryView()
                case .transcribe: FileTranscriptionView()
                case .statistics: StatisticsView()
                case .settings:   SettingsView()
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
                        // 清空需确认：笔记虽已自动保存，但当前视图内容是用户的上下文，误点即丢
                        Button(action: { floatingState.showClearConfirm = true }) {
                            Label("清空", systemImage: "trash")
                        }
                    }
                    Toggle(isOn: $floatingState.isShowing) {
                        Label("悬浮字幕", systemImage: "rectangle.on.rectangle")
                    }
                    .toggleStyle(.button)
                    Toggle(isOn: Binding(
                        get: { SettingsManager.shared.subtitleDemoMode },
                        set: { SettingsManager.shared.subtitleDemoMode = $0 }
                    )) {
                        Label("演示", systemImage: "play.rectangle")
                    }
                    .toggleStyle(.button)
                    .help("演示模式 ⌘⇧D：悬浮字幕只显示大字译文，投屏给对方看")
                }
            }
        }
        .frame(minWidth: 800, minHeight: 500)
        .overlay(alignment: .top) { DiagnosticsBannerView() }
        .overlay(alignment: .bottom) {
            // 事件驱动：noteSavedToast 在会议真正落盘后由 ASREngineManager 设置，
            // 废弃旧的"数笔记数量 + sleep(1.5s)"轮询——stop() 的 flush 最长 10s，
            // 轮询经常数不到，toast 时有时无
            if let title = asrManager.noteSavedToast {
                NoteSavedToast(title: title) { navState.selected = .notes }
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: asrManager.noteSavedToast)
        .onAppear { Task { await StartupDiagnostics.shared.runAll() } }
        .confirmationDialog("清空当前字幕？", isPresented: $floatingState.showClearConfirm) {
            Button("清空", role: .destructive) { asrManager.segments.removeAll() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会议已自动保存到「会议库」，清空只影响当前视图。")
        }
        .background(
            Button("") { withAnimation(.easeInOut(duration: 0.2)) { mainNavCollapsed.toggle() } }
                .keyboardShortcut("s", modifiers: [.control, .command])
                .opacity(0)
        )
    }
}

// MARK: - 主导航图标轨（52pt，折叠态）

private struct MainNavRail: View {
    @ObservedObject var navState: AppNavigationState
    @EnvironmentObject var captureManager: AudioCaptureManager

    var body: some View {
        VStack(spacing: 4) {
            ForEach(NavDestination.allCases, id: \.self) { item in
                Button { navState.selected = item } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: item.icon)
                            .font(.system(size: 18))
                            .foregroundColor(navState.selected == item ? .white : .secondary)
                            .frame(width: 36, height: 36)
                        if item == .subtitle && captureManager.isRecording {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 7, height: 7)
                                .offset(x: 2, y: -2)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(navState.selected == item ? Color.accentColor : Color.clear)
                    )
                }
                .buttonStyle(.plain)
                .help(item.rawValue)
            }
            Spacer()
        }
        .padding(.horizontal, 4)
        .padding(.top, 8)
        .frame(width: 52)
        .frame(maxHeight: .infinity)
        .background(Color.secondary.opacity(0.04))
    }
}

// MARK: - Subtitle Content View

struct SubtitleContentView: View {
    @EnvironmentObject var captureManager: AudioCaptureManager
    @EnvironmentObject var asrManager: ASREngineManager

    var body: some View {
        VStack(spacing: 0) {
            RecordingControlBar(captureManager: captureManager, asrManager: asrManager)

            SubtitleScrollView(segments: asrManager.segments,
                               calibrated: asrManager.speakerCalibrated,
                               isRecording: captureManager.isRecording)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 底部状态栏：语音/翻译模型选择器（始终可见，不遮字幕）
            ModelStatusBar()
                .environmentObject(asrManager)
        }
        .animation(.easeInOut(duration: 0.3), value: asrManager.whisperLoaded)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 录制控制栏

struct RecordingControlBar: View {
    @ObservedObject var captureManager: AudioCaptureManager
    @ObservedObject var asrManager: ASREngineManager
    @ObservedObject private var customerLibrary = CustomerLibrary.shared
    @AppStorage("recording.customerId") private var selectedCustomerId: String = ""

    private var selectedCustomer: Customer? {
        customerLibrary.customers.first { $0.id.uuidString == selectedCustomerId }
    }

    var body: some View {
        Group {
            if captureManager.isRecording {
                // 录制中：状态栏
                let recColor = Color(red: 0.68, green: 0.14, blue: 0.26) // 茜红 Alizarin
                HStack(spacing: 12) {
                    Circle()
                        .fill(recColor)
                        .frame(width: 8, height: 8)

                    Text(captureManager.recordingDuration.durationString)
                        .font(.system(.body, design: .monospaced))
                        .foregroundColor(recColor)

                    Text(asrManager.currentMeetingMode.displayName)
                        .font(.caption)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                        .foregroundColor(.accentColor)

                    // C2: 读录音启动时的快照（asrManager.sessionCustomer），非 @AppStorage 当前值
                    if let c = asrManager.sessionCustomer {
                        Text(c.name)
                            .font(.caption)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color(red: 0.15, green: 0.50, blue: 0.38).opacity(0.15)))
                            .foregroundColor(Color(red: 0.15, green: 0.50, blue: 0.38))
                    }

                    Spacer()

                    // C2：直接调 ASREngineManager 共享方法，与 ⌘⇧M 热键共用同一入口
                    let amber = Color(red: 0.78, green: 0.52, blue: 0.12)
                    Button(action: { asrManager.addMarkAtCurrentPosition() }) {
                        Label("打点", systemImage: "flag.fill")
                            .foregroundColor(amber)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(amber.opacity(0.14))
                    .help("打点 ⌘⇧M")

                    Button(action: { Task { await captureManager.stopRecording() } }) {
                        Label("停止", systemImage: "stop.circle.fill")
                            .foregroundColor(recColor)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(recColor.opacity(0.14))
                    .keyboardShortcut(".", modifiers: .command)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(recColor.opacity(0.04))
                .overlay(Rectangle().frame(height: 1).foregroundColor(recColor.opacity(0.14)), alignment: .bottom)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))

            } else {
                // 空闲：3 个模式按钮
                HStack(spacing: 16) {
                    Text("选择会议类型开始录制：")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    ForEach(MeetingMode.allCases) { mode in
                        Button(action: { startRecording(mode: mode) }) {
                            Label(mode.displayName, systemImage: mode.icon)
                                .fontWeight(.medium)
                                .frame(minWidth: 96)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .tint(modeTint(mode))
                        .help(modeHelp(mode))
                    }

                    if !customerLibrary.customers.isEmpty {
                        Picker("本场客户", selection: $selectedCustomerId) {
                            Text("无").tag("")
                            ForEach(customerLibrary.customers.sorted { $0.name < $1.name }) { c in
                                Text(c.name).tag(c.id.uuidString)
                            }
                        }
                        .frame(width: 130)
                        .help("选择客户后录音时自动注入热词并关联到客户分组")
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
        let customer = selectedCustomer
        Task {
            do {
                try await captureManager.startRecording(customer: customer)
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
        case .chinese:   return Color(red: 0.22, green: 0.33, blue: 0.75)  // 钴蓝 Cobalt
        case .bilingual: return Color(red: 0.78, green: 0.52, blue: 0.12)  // 琥珀 Amber
        case .english:   return Color(red: 0.15, green: 0.50, blue: 0.38)  // 翡翠 Viridian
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
    @Published var showClearConfirm = false   // 清空字幕确认
}

// MARK: - 笔记保存成功 Toast
struct NoteSavedToast: View {
    let title: String
    let onViewTapped: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.body)
            VStack(alignment: .leading, spacing: 1) {
                Text("会议已保存").font(.subheadline.bold())
                Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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

    private let whisperModels: [(id: String, label: String)] = [
        ("openai_whisper-tiny",                          "Tiny（内置·保底）"),
        ("openai_whisper-small",                         "Small（推荐）"),
        ("openai_whisper-large-v3-v20240930_turbo_632MB", "Turbo 精简"),
        ("openai_whisper-large-v3_turbo",                "Turbo 完整"),
        ("openai_whisper-large-v3-v20240930_626MB",      "Large-v3 精简"),
        ("openai_whisper-large-v3",                      "Large-v3 完整"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                whisperSection
                Divider().frame(height: 12).padding(.horizontal, 4)
                translationSection
                Spacer()
                // 下载中右侧显示进度文字
                if monitor.isDownloading {
                    Text(monitor.downloadedText).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        .padding(.trailing, 8)
                }
            }
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(Color(NSColor.windowBackgroundColor))
        }
        .onAppear {
            monitor.startMonitoring()
            // 刷新 Ollama 已安装模型列表，翻译下拉只列真实存在的模型
            Task { await ollamaSettings.testAndRefresh() }
        }
        .onDisappear { monitor.stopMonitoring() }
    }

    // MARK: - 语音识别（显示实际加载的模型，不是设置里的目标值）

    @ViewBuilder
    private var whisperSection: some View {
        if asrManager.whisperLoadFailed {
            // 失败态：整组就是一个重试按钮（Menu 标签里的子按钮接不到点击）
            Button { asrManager.retryWhisperLoad() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption2)
                    Text("识别不可用·点我重试").font(.caption2).foregroundStyle(.orange)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Whisper 加载失败（已重试 3 次），当前由系统识别工作。点击重新加载")
        } else {
        Menu {
            ForEach(whisperModels, id: \.id) { m in
                let available = upgrade.isModelAvailable(m.id)
                Button {
                    if available {
                        UserDefaults.standard.set(m.id, forKey: SettingsKey.whisperModelId.rawValue)
                        asrManager.reloadWhisperForCurrentSettings()
                    } else {
                        // 未下载：先下载再切换，避免静默拉一个近 1GB 的下载却假装已切换
                        upgrade.downloadAndSwitch(m.id)
                    }
                } label: {
                    Label {
                        HStack {
                            Text(m.label)
                            if !available { Text("未下载").font(.caption2).foregroundStyle(.secondary) }
                        }
                    } icon: {
                        // 勾打在"实际加载"的模型上——这是唯一可信的选中态
                        Image(systemName: m.id == asrManager.loadedModelName ? "checkmark" : "")
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "waveform").font(.caption2).foregroundStyle(.secondary)
                whisperStatusContent
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(whisperTooltip)
        }
    }

    @ViewBuilder
    private var whisperStatusContent: some View {
        if let pending = asrManager.pendingModelId {
            // 主动切换中：告知用户目标模型还没就位
            ProgressView().scaleEffect(0.5).frame(width: 10, height: 10)
            Text("切换到 \(whisperDisplayName(pending)) 中…").font(.caption2).foregroundStyle(.secondary)
        } else if asrManager.whisperLoaded {
            // 已加载：显示实际模型名（loadedModelName 有值用真名，否则用配置值兜底）
            let name = asrManager.loadedModelName ?? UserDefaults.standard.string(forKey: SettingsKey.whisperModelId.rawValue) ?? "openai_whisper-tiny"
            Text(whisperDisplayName(name)).font(.caption2)
            // Small 后台静默下载：显示为小括号附注，不抢主显示区
            if monitor.isDownloading {
                Text("(升级 \(Int(monitor.downloadProgress * 100))%)").font(.caption2).foregroundStyle(.tertiary)
            }
            Image(systemName: "chevron.down").font(.system(size: 8)).foregroundStyle(.secondary)
        } else if monitor.isDownloading {
            // 首次下载（tiny 还未加载）：显示进度
            Text("下载 \(Int(monitor.downloadProgress * 100))%").font(.caption2).foregroundStyle(.secondary)
            ProgressView(value: monitor.downloadProgress).frame(width: 50).scaleEffect(y: 0.6)
        } else {
            // 编译/加载中（CoreML 专门化）
            ProgressView().scaleEffect(0.5).frame(width: 10, height: 10)
            Text("首次编译…").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var whisperTooltip: String {
        if let pending = asrManager.pendingModelId {
            return "正在切换到 \(pending)（下载/编译中），当前实际使用：\(asrManager.loadedModelName ?? "系统识别")"
        }
        if let loaded = asrManager.loadedModelName { return "实际使用：\(loaded)" }
        return "Whisper 未加载，当前由系统识别（SFSpeechRecognizer）工作"
    }

    // MARK: - 翻译（只列 Ollama 里真实安装的模型；状态点反映探测结果）

    @ViewBuilder
    private var translationSection: some View {
        Menu {
            if ollamaSettings.availableModels.isEmpty {
                Text(ollamaSettings.connectionStatus.isConnected ? "已连接但无可用模型" : "Ollama 未连接")
                    .font(.caption2)
                Button("重新检测") { Task { await ollamaSettings.testAndRefresh() } }
            } else {
                ForEach(ollamaSettings.availableModels) { m in
                    Button {
                        ollamaSettings.selectedModel = m.name
                        // 切换后立即重探（真实测试翻译），状态点跟着变
                        asrManager.refreshTranslationAvailability()
                    } label: {
                        Label(m.name,
                              systemImage: m.name == ollamaSettings.selectedModel ? "checkmark" : "")
                    }
                }
            }
            Divider()
            Text("在设置页配置更多模型").font(.caption2)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "globe").font(.caption2).foregroundStyle(.secondary)
                Text(ollamaSettings.selectedModel).font(.caption2)
                Circle()
                    .fill(asrManager.translationActive ? Color.green : Color.orange)
                    .frame(width: 5, height: 5)
                Image(systemName: "chevron.down").font(.system(size: 8)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        // 探测状态的原文（"就绪：qwen3:4b" / "模型未安装" / "Ollama 未运行"…）
        .help(asrManager.translationStatus)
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
