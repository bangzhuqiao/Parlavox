// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI
import AppKit

// MARK: - Root Onboarding View

struct OnboardingView: View {
    @ObservedObject var manager = OnboardingManager.shared
    var onComplete: () -> Void

    var body: some View {
        ZStack {
            Color(.windowBackgroundColor).ignoresSafeArea()

            VStack(spacing: 0) {
                OnboardingStepIndicator(
                    current: manager.currentStep.index,
                    total: manager.currentStep.total
                )
                .padding(.top, 32)
                .padding(.horizontal, 60)

                Group {
                    switch manager.currentStep {
                    case .welcome:
                        OnboardingWelcomeStep(manager: manager)
                    case .permissions:
                        OnboardingPermissionsStep(manager: manager)
                    case .whisperDownload:
                        OnboardingWhisperStep(manager: manager)
                    case .ollamaSetup:
                        OnboardingOllamaStep(manager: manager)
                    case .complete:
                        OnboardingCompleteStep(manager: manager, onComplete: onComplete)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 680, height: 520)
    }
}

// MARK: - Step Indicator

struct OnboardingStepIndicator: View {
    let current: Int
    let total: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<total, id: \.self) { i in
                if i > 0 {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.2))
                        .frame(height: 1)
                        .frame(maxWidth: .infinity)
                }
                Circle()
                    .fill(i <= current ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: i == current ? 10 : 7, height: i == current ? 10 : 7)
                    .animation(.spring(), value: current)
            }
        }
    }
}

// MARK: - Step 1: Welcome

struct OnboardingWelcomeStep: View {
    @ObservedObject var manager: OnboardingManager

    var body: some View {
        VStack(spacing: 28) {
            Spacer()

            Image(systemName: "mic.circle.fill")
                .font(.system(size: 72))
                .foregroundColor(.accentColor)

            VStack(spacing: 10) {
                Text("欢迎使用 Parlavox").font(.largeTitle.bold())
                Text("Parlavox").font(.title2).foregroundColor(.secondary)
                Text("实时双语字幕 · AI 总结 · 本地隐私优先")
                    .font(.body).foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                OnboardingFeatureRow(icon: "waveform.and.mic", text: "实时语音识别，支持中文和英文")
                OnboardingFeatureRow(icon: "globe", text: "Ollama 本地翻译，数据不出设备")
                OnboardingFeatureRow(icon: "note.text", text: "录音自动生成双语笔记")
                OnboardingFeatureRow(icon: "sparkles", text: "AI 会议摘要和销售复盘")
            }
            .padding(.horizontal, 60)

            Spacer()

            Button("开始配置 →") { manager.nextStep() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.bottom, 32)
        }
    }
}

struct OnboardingFeatureRow: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundColor(.accentColor).frame(width: 20)
            Text(text).font(.body)
        }
    }
}

// MARK: - Step 2: Permissions

struct OnboardingPermissionsStep: View {
    @ObservedObject var manager: OnboardingManager

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            VStack(spacing: 6) {
                Text("授权系统权限").font(.title.bold())
                Text("Parlavox 需要以下权限才能正常工作").foregroundColor(.secondary)
            }

            VStack(spacing: 10) {
                OnboardingPermissionRow(
                    icon: "mic.fill", title: "麦克风",
                    detail: "录制您的声音用于语音识别",
                    status: manager.micPermission, required: true
                ) { Task { await manager.requestMicrophone() } }

                OnboardingPermissionRow(
                    icon: "waveform", title: "语音识别",
                    detail: "将语音转换为文字",
                    status: manager.speechPermission, required: true
                ) { Task { await manager.requestSpeech() } }

                OnboardingPermissionRow(
                    icon: "keyboard", title: "辅助功能",
                    detail: "听写完成后自动粘贴到光标位置（可选）",
                    status: manager.accessibilityPermission, required: false
                ) { manager.requestAccessibility() }
            }
            .padding(.horizontal, 60)

            Spacer()

            HStack(spacing: 16) {
                Button("← 返回") { manager.prevStep() }.buttonStyle(.bordered)
                Button("下一步 →") { manager.nextStep() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!manager.canProceedFromPermissions)
            }
            .padding(.bottom, 32)
        }
        .onAppear { manager.refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            manager.refreshPermissions()
        }
    }
}

struct OnboardingPermissionRow: View {
    let icon: String
    let title: String
    let detail: String
    let status: OnboardingManager.PermissionState
    let required: Bool
    let onRequest: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(circleBg).frame(width: 44, height: 44)
                Image(systemName: icon).foregroundColor(circleFg).font(.body)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).fontWeight(.semibold)
                    if !required {
                        Text("可选")
                            .font(.caption2)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.15)))
                            .foregroundColor(.secondary)
                    }
                }
                Text(detail).font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            switch status {
            case .granted:
                Label("已授权", systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green).font(.caption)
            case .denied:
                Button("系统设置") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:")!)
                }
                .buttonStyle(.bordered).controlSize(.small)
            case .unknown:
                Button("授权") { onRequest() }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.06)))
    }

    var circleBg: Color {
        switch status {
        case .granted: return .green.opacity(0.12)
        case .denied:  return .red.opacity(0.12)
        default:       return .accentColor.opacity(0.1)
        }
    }
    var circleFg: Color {
        switch status {
        case .granted: return .green
        case .denied:  return .red
        default:       return .accentColor
        }
    }
}

// MARK: - Step 3: Whisper Download

struct OnboardingWhisperStep: View {
    @ObservedObject var manager: OnboardingManager

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 56)).foregroundColor(.accentColor)
            VStack(spacing: 8) {
                Text("下载识别模型").font(.title.bold())
                Text("Whisper Large-v3_turbo · ~1 GB · 仅需一次").foregroundColor(.secondary)
                Text("下载完成后，中文和英文识别精度大幅提升")
                    .font(.caption).foregroundColor(.secondary)
            }

            VStack(spacing: 12) {
                switch manager.whisperDownloadState {
                case .notStarted:
                    // 下载源选择（国内用户）
                    MirrorPickerView()
                        .padding(.horizontal, 20)

                    Button("开始下载") { manager.startWhisperDownload() }
                        .buttonStyle(.borderedProminent).controlSize(.large)

                case .downloading:
                    VStack(spacing: 8) {
                        ProgressView(value: manager.whisperProgress)
                            .progressViewStyle(.linear).tint(.accentColor)
                        HStack {
                            Text("下载中…").font(.caption).foregroundColor(.secondary)
                            Spacer()
                            Text("\(Int(manager.whisperProgress * 100))%")
                                .font(.caption.monospaced()).foregroundColor(.secondary)
                        }
                        let rem = max(0, Int((1.0 - manager.whisperProgress) * 5.0))
                        Text("预计剩余：约 \(rem) 分钟").font(.caption2).foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 60)

                case .completed:
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green).font(.title2)
                        Text("模型下载完成！").font(.headline).foregroundColor(.green)
                    }

                case .failed(let err):
                    VStack(spacing: 8) {
                        HStack {
                            Image(systemName: "xmark.circle.fill").foregroundColor(.red)
                            Text("下载失败").foregroundColor(.red)
                        }
                        Text(err).font(.caption).foregroundColor(.secondary)
                        Button("重试") { manager.startWhisperDownload() }.buttonStyle(.bordered)
                    }

                case .skipped:
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                        Text("已跳过 — 仅使用基础识别（准确率较低）")
                            .font(.caption).foregroundColor(.orange)
                    }
                }
            }

            Spacer()

            HStack(spacing: 16) {
                Button("← 返回") { manager.prevStep() }.buttonStyle(.bordered)
                if !manager.whisperDownloadState.isComplete {
                    Button("跳过（基础模式）") { manager.skipWhisperDownload() }
                        .buttonStyle(.bordered).foregroundColor(.secondary)
                }
                Button("下一步 →") { manager.nextStep() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!manager.canProceedFromWhisper)
            }
            .padding(.bottom, 32)
        }
    }
}

// MARK: - Step 4: Ollama Setup

struct OnboardingOllamaStep: View {
    @ObservedObject var manager: OnboardingManager
    @ObservedObject var ollama = OllamaSettingsManager.shared

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "cpu.fill").font(.system(size: 48)).foregroundColor(.accentColor)
            VStack(spacing: 8) {
                Text("配置翻译服务").font(.title.bold())
                Text("需要 Ollama 才能实现实时翻译和 AI 总结（可选）")
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(manager.ollamaConnected ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(manager.ollamaConnected
                         ? "Ollama 已连接 (\(ollama.selectedModel))"
                         : "Ollama 未运行")
                    .font(.body)
                    .foregroundColor(manager.ollamaConnected ? .green : .orange)
                    Spacer()
                    Button("检测") { Task { await manager.checkOllama() } }
                        .buttonStyle(.bordered).controlSize(.small)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))

                if !manager.ollamaConnected {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("在终端运行以下命令：")
                            .font(.caption).foregroundColor(.secondary)
                        OllamaCopyRow(command: "ollama serve")
                        OllamaCopyRow(command: "ollama pull qwen3.5:9b")
                    }
                }
            }
            .padding(.horizontal, 60)

            Spacer()

            HStack(spacing: 16) {
                Button("← 返回") { manager.prevStep() }.buttonStyle(.bordered)
                Button("稍后配置") { manager.nextStep() }
                    .buttonStyle(.bordered).foregroundColor(.secondary)
                if manager.ollamaConnected {
                    Button("下一步 →") { manager.nextStep() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
            .padding(.bottom, 32)
        }
        .task { await manager.checkOllama() }
    }
}

final class OllamaCopyRowState: ObservableObject {
    @Published var copied = false
}

struct OllamaCopyRow: View {
    let command: String
    @StateObject private var rowState = OllamaCopyRowState()

    var body: some View {
        HStack {
            Text(command)
                .font(.system(.caption, design: .monospaced))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
            Spacer()
            Button(rowState.copied ? "已复制 ✓" : "复制") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                rowState.copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    self.rowState.copied = false
                }
            }
            .buttonStyle(.bordered).controlSize(.mini)
            .foregroundColor(rowState.copied ? .green : .primary)
        }
    }
}

// MARK: - Step 5: Complete

struct OnboardingCompleteStep: View {
    @ObservedObject var manager: OnboardingManager
    var onComplete: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 72)).foregroundColor(.green)
            Text("配置完成！").font(.largeTitle.bold())

            VStack(spacing: 10) {
                OnboardingSummaryRow(
                    icon: "mic.fill", title: "语音识别",
                    detail: manager.micPermission == .granted ? "已授权" : "未授权",
                    ok: manager.micPermission == .granted
                )
                OnboardingSummaryRow(
                    icon: "waveform.badge.magnifyingglass", title: "Whisper 模型",
                    detail: manager.whisperDownloadState == .completed
                        ? "已下载 ✓"
                        : (manager.whisperDownloadState == .skipped ? "跳过（基础模式）" : "未下载"),
                    ok: manager.whisperDownloadState == .completed
                )
                OnboardingSummaryRow(
                    icon: "globe", title: "翻译服务（Ollama）",
                    detail: manager.ollamaConnected ? "已连接" : "未配置（可在设置中随时配置）",
                    ok: manager.ollamaConnected
                )
                OnboardingSummaryRow(
                    icon: "keyboard", title: "辅助功能（听写粘贴）",
                    detail: manager.accessibilityPermission == .granted
                        ? "已授权" : "未授权（可在设置中配置）",
                    ok: manager.accessibilityPermission == .granted
                )
            }
            .padding(.horizontal, 60)

            Spacer()

            Button("开始使用 Parlavox 🎉") {
                manager.completeOnboarding()
                onComplete()
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .padding(.bottom, 32)
        }
    }
}

struct OnboardingSummaryRow: View {
    let icon: String; let title: String; let detail: String; let ok: Bool
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundColor(ok ? .green : .orange)
            Text(title).fontWeight(.medium)
            Spacer()
            Text(detail).font(.caption).foregroundColor(.secondary)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.05)))
    }
}
