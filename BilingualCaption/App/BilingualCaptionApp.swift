// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI
import Carbon

final class AppState: ObservableObject {
    @Published var onboardingComplete: Bool = OnboardingManager.isCompleted
}

@main
struct BilingualCaptionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    @StateObject private var asrManager: ASREngineManager
    @StateObject private var captureManager: AudioCaptureManager
    @StateObject private var appState = AppState()

    init() {
        // 在初始化阶段一次性建立强类型注入，消除 asrManager 可选链
        let asr = ASREngineManager()
        _asrManager = StateObject(wrappedValue: asr)
        _captureManager = StateObject(wrappedValue: AudioCaptureManager(asrManager: asr))
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if appState.onboardingComplete {
                    AppContentView()
                        .environmentObject(captureManager)
                        .environmentObject(asrManager)
                        .onAppear {
                            FloatingSubtitlePanel.shared.configure(asrManager: asrManager)
                            DictationController.shared.setup()
                            // 打点快捷键 ⌘⇧M（C2：只调 ASREngineManager 的共享方法，不复制逻辑）
                            GlobalHotkeyManager.shared.onMark = { [weak asrManager] in
                                Task { @MainActor in asrManager?.addMarkAtCurrentPosition() }
                            }
                            GlobalHotkeyManager.shared.onDemoMode = {
                                Task { @MainActor in SettingsManager.shared.subtitleDemoMode.toggle() }
                            }
                            // 不再要求 Accessibility 权限——仅需麦克风和语音识别，不需要监控其他 App
                            // MeetingDetector（Zoom/Teams 自动录制）默认关闭，用户可在设置页手动开启
                            Task { await StartupDiagnostics.shared.runAll() }
                            Task { await asrManager.preloadWhisper() }
                            // 后台静默下载 Small 模型（若未下载），仅在 tiny 已就绪后才启动
                            Task { ModelAutoUpgrade.shared.startIfNeeded() }
                            // 旧笔记/录音 → 会议聚合根 bundle 的一次性迁移（幂等，原件保留）
                            Task { MeetingLibrary.shared.migrateLegacyIfNeeded() }
                            // 检测崩溃后遗留的 checkpoint，提示用户恢复
                            if let recovery = RecordingCheckpoint.shared.pendingRecovery {
                                let alert = NSAlert()
                                alert.messageText = "发现未完成的会议记录"
                                let saved = DateFormatter.localizedString(from: recovery.savedAt,
                                    dateStyle: .short, timeStyle: .short)
                                alert.informativeText = "上次会议（\(recovery.meetingMode)）于 \(saved) 自动保存了 \(recovery.segments.count) 段转写内容，是否恢复到会议库中？"
                                alert.addButton(withTitle: "恢复会议")
                                alert.addButton(withTitle: "丢弃")
                                alert.alertStyle = .informational
                                if alert.runModal() == .alertFirstButtonReturn {
                                    let dur = max(0, Int((Int64(Date().timeIntervalSince1970 * 1000) - recovery.recordingStartMs) / 1000))
                                    MeetingLibrary.shared.createMeetingFromRecording(
                                        segments: recovery.segments,
                                        durationSeconds: dur,
                                        languageMode: recovery.meetingMode + "（恢复）",
                                        source: MeetingSource.recovery,
                                        date: recovery.savedAt
                                    )
                                }
                                RecordingCheckpoint.shared.clear()
                            }
                            // 说话人分离后端初始化（默认 speakerkit，pyannote 需用户明确选择才启动）
                            let backend = UserDefaults.standard.string(forKey: SettingsKey.diarizationBackend.rawValue) ?? "speakerkit"
                            if backend == "speakerkit" {
                                SpeakerKitService.shared.prepare()
                            } else {
                                PyannoteService.shared.start()
                            }
                        }
                } else {
                    OnboardingView {
                        appState.onboardingComplete = true
                        FloatingSubtitlePanel.shared.configure(asrManager: asrManager)
                        DictationController.shared.setup()
                        MeetingDetector.shared.captureManager = captureManager
                        MeetingDetector.shared.startMonitoring()
                        Task { await StartupDiagnostics.shared.runAll() }
                    }
                }
            }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("停止录制") {
                    Task { await captureManager.stopRecording() }
                }
                .keyboardShortcut(".", modifiers: .command)
            }
            CommandGroup(after: .help) {
                Divider()
                Button("重置首次引导（调试）") {
                    OnboardingManager.reset()
                    appState.onboardingComplete = false
                }
            }
        }

        // Menu Bar Extra
        MenuBarExtra {
            MenuBarView(dictation: DictationController.shared)
                .environmentObject(captureManager)
                .environmentObject(asrManager)
        } label: {
            Label("Parlavox",
                  systemImage: captureManager.isRecording ? "waveform.circle.fill" : "mic.circle")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
        }
    }
}
