import SwiftUI
import Carbon

final class AppState: ObservableObject {
    @Published var onboardingComplete: Bool = OnboardingManager.isCompleted
}

@main
struct BilingualCaptionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    @StateObject private var captureManager = AudioCaptureManager()
    @StateObject private var asrManager = ASREngineManager()
    @StateObject private var sessionStore = SessionStore.shared
    @StateObject private var appState = AppState()

    // Bug #5 修复：在 body 求值时就建立连接，不等 onAppear
    // init() 中 @StateObject 还未创建，但 body 首次求值时就赋值
    private func wireManagers() {
        if captureManager.asrManager == nil {
            captureManager.asrManager = asrManager
        }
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
                            wireManagers()  // 确保连接（onAppear 是第二道保险）
                            FloatingSubtitlePanel.shared.configure(asrManager: asrManager)
                            DictationController.shared.setup()
                            let opts = [kAXTrustedCheckOptionPrompt.takeRetainedValue() as String: true] as CFDictionary
                            AXIsProcessTrustedWithOptions(opts)
                            MeetingDetector.shared.captureManager = captureManager
                            MeetingDetector.shared.startMonitoring()
                            Task { await StartupDiagnostics.shared.runAll() }
                            // 预热 WhisperKit（通过 ASREngineManager，避免孤儿实例）
                            Task { await asrManager.preloadWhisper() }
                        }
                } else {
                    OnboardingView {
                        appState.onboardingComplete = true
                        // Wire up after onboarding
                        captureManager.asrManager = asrManager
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
