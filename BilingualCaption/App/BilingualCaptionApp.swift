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
    @StateObject private var sessionStore = SessionStore.shared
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
                        .environmentObject(sessionStore)
                        .onAppear {
                            FloatingSubtitlePanel.shared.configure(asrManager: asrManager)
                            DictationController.shared.setup()
                            let opts = [kAXTrustedCheckOptionPrompt.takeRetainedValue() as String: true] as CFDictionary
                            AXIsProcessTrustedWithOptions(opts)
                            MeetingDetector.shared.captureManager = captureManager
                            MeetingDetector.shared.startMonitoring()
                            Task { await StartupDiagnostics.shared.runAll() }
                            Task { await asrManager.preloadWhisper() }
                            // 后台静默下载 Small 模型（若未下载）
                            Task { ModelAutoUpgrade.shared.startIfNeeded() }
                            // 检测崩溃后遗留的 checkpoint，提示用户恢复
                            if let recovery = RecordingCheckpoint.shared.pendingRecovery {
                                let alert = NSAlert()
                                alert.messageText = "发现未完成的会议记录"
                                let saved = DateFormatter.localizedString(from: recovery.savedAt,
                                    dateStyle: .short, timeStyle: .short)
                                alert.informativeText = "上次会议（\(recovery.meetingMode)）于 \(saved) 自动保存了 \(recovery.segments.count) 段转写内容，是否恢复到笔记中？"
                                alert.addButton(withTitle: "恢复笔记")
                                alert.addButton(withTitle: "丢弃")
                                alert.alertStyle = .informational
                                if alert.runModal() == .alertFirstButtonReturn {
                                    let dur = max(0, Int((Int64(Date().timeIntervalSince1970 * 1000) - recovery.recordingStartMs) / 1000))
                                    NotesManager.shared.createNoteFromRecording(
                                        segments: recovery.segments,
                                        durationSeconds: dur,
                                        languageMode: recovery.meetingMode + "（恢复）"
                                    )
                                }
                                RecordingCheckpoint.shared.clear()
                            }
                            // 说话人分离后端初始化（默认 speakerkit，pyannote 需用户明确选择才启动）
                            let backend = UserDefaults.standard.string(forKey: "diarizationBackend") ?? "speakerkit"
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
