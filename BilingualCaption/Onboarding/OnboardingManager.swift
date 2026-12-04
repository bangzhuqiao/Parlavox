// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation
import AVFoundation
import Speech
import AppKit

@MainActor
final class OnboardingManager: ObservableObject {
    static let shared = OnboardingManager()

    static let completedKey = "onboardingCompleted"

    @Published var currentStep: OnboardingStep = .welcome
    @Published var micPermission: PermissionState = .unknown
    @Published var speechPermission: PermissionState = .unknown
    @Published var accessibilityPermission: PermissionState = .unknown
    @Published var whisperDownloadState: WhisperDownloadState = .notStarted
    @Published var whisperProgress: Double = 0
    @Published var ollamaConnected: Bool = false

    enum OnboardingStep: Int, CaseIterable {
        case welcome = 0
        case permissions = 1
        case whisperDownload = 2
        case ollamaSetup = 3
        case complete = 4

        var title: String {
            switch self {
            case .welcome:         return "欢迎使用 Parlavox"
            case .permissions:     return "授权系统权限"
            case .whisperDownload: return "下载识别模型"
            case .ollamaSetup:     return "配置翻译服务"
            case .complete:        return "配置完成！"
            }
        }

        var index: Int { rawValue }
        var total: Int { OnboardingStep.allCases.count }
    }

    enum PermissionState { case unknown, granted, denied }

    enum WhisperDownloadState: Equatable {
        case notStarted
        case downloading
        case completed
        case failed(String)
        case skipped

        var isComplete: Bool {
            switch self {
            case .completed, .skipped: return true
            default: return false
            }
        }

        static func == (lhs: WhisperDownloadState, rhs: WhisperDownloadState) -> Bool {
            switch (lhs, rhs) {
            case (.notStarted, .notStarted), (.downloading, .downloading),
                 (.completed, .completed), (.skipped, .skipped): return true
            case (.failed(let a), .failed(let b)): return a == b
            default: return false
            }
        }
    }

    var canProceedFromPermissions: Bool {
        micPermission == .granted && speechPermission == .granted
    }

    var canProceedFromWhisper: Bool {
        whisperDownloadState.isComplete
    }

    private init() {
        refreshPermissions()
    }

    // MARK: - Permissions

    func refreshPermissions() {
        micPermission = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? .granted : .unknown
        speechPermission = SFSpeechRecognizer.authorizationStatus() == .authorized ? .granted : .unknown
        accessibilityPermission = AXIsProcessTrusted() ? .granted : .unknown
    }

    func requestMicrophone() async {
        let granted = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            AVCaptureDevice.requestAccess(for: .audio) { cont.resume(returning: $0) }
        }
        micPermission = granted ? .granted : .denied
    }

    func requestSpeech() async {
        let status = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        speechPermission = status == .authorized ? .granted : .denied
    }

    func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeRetainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(opts)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.accessibilityPermission = AXIsProcessTrusted() ? .granted : .unknown
        }
    }

    // MARK: - Whisper Download

    func startWhisperDownload() {
        whisperDownloadState = .downloading
        whisperProgress = 0
        Task {
            await downloadWhisperModel()
        }
    }

    private func downloadWhisperModel() async {
        let engine = WhisperKitEngine(
            modelName: "openai_whisper-large-v3_turbo",
            language: "auto", channel: .local
        )

        let estimatedSeconds = 300.0
        let startTime = Date()

        // Progress animation task
        let progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self else { return }
                let elapsed = Date().timeIntervalSince(startTime)
                let estimated = min(0.9, elapsed / estimatedSeconds)
                await MainActor.run { self.whisperProgress = estimated }
            }
        }

        // Real download
        do {
            try await engine.start()
            progressTask.cancel()
            whisperProgress = 1.0
            whisperDownloadState = .completed
            ASREngineManager.isWhisperActive = true
        } catch {
            progressTask.cancel()
            whisperDownloadState = .failed(error.localizedDescription)
        }
    }

    func skipWhisperDownload() {
        whisperDownloadState = .skipped
    }

    // MARK: - Ollama Check

    func checkOllama() async {
        await OllamaSettingsManager.shared.testAndRefresh()
        ollamaConnected = OllamaSettingsManager.shared.connectionStatus.isConnected
    }

    // MARK: - Navigation

    func nextStep() {
        guard let next = OnboardingStep(rawValue: currentStep.rawValue + 1) else { return }
        currentStep = next
    }

    func prevStep() {
        guard let prev = OnboardingStep(rawValue: currentStep.rawValue - 1) else { return }
        currentStep = prev
    }

    // MARK: - Completion

    func completeOnboarding() {
        UserDefaults.standard.set(true, forKey: Self.completedKey)
    }

    // nonisolated so it can be called from AppState init (before actor starts)
    nonisolated static var isCompleted: Bool {
        UserDefaults.standard.bool(forKey: completedKey)
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: completedKey)
    }
}
