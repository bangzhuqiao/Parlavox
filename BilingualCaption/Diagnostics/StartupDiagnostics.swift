// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation
import AVFoundation
import Speech
import AppKit

@MainActor
final class StartupDiagnostics: ObservableObject {
    static let shared = StartupDiagnostics()

    @Published var checks: [DiagnosticCheck] = []
    @Published var allReady: Bool = false
    @Published var showBanner: Bool = false

    struct DiagnosticCheck: Identifiable {
        let id = UUID()
        let name: String
        var detail: String
        var status: Status
        var actionLabel: String?
        var action: (() -> Void)?

        enum Status { case checking, ok, warning, error }

        var icon: String {
            switch status {
            case .checking: return "arrow.clockwise"
            case .ok:       return "checkmark.circle.fill"
            case .warning:  return "exclamationmark.triangle.fill"
            case .error:    return "xmark.circle.fill"
            }
        }
    }

    private init() {}

    func runAll() async {
        // 只检查两项核心权限：麦克风 + 语音识别
        // Ollama/Whisper 状态由底部状态栏实时显示，不在启动横幅里重复
        checks = [
            DiagnosticCheck(name: "麦克风权限",   detail: "检查中…", status: .checking),
            DiagnosticCheck(name: "语音识别权限", detail: "检查中…", status: .checking),
        ]

        // 1. Microphone
        let micOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        updateCheck(0,
            status: micOK ? .ok : .error,
            detail: micOK ? "已授权 ✅" : "未授权 → 系统设置 › 隐私与安全性 › 麦克风")

        // 2. Speech recognition
        let speechOK = SFSpeechRecognizer.authorizationStatus() == .authorized
        updateCheck(1,
            status: speechOK ? .ok : .error,
            detail: speechOK ? "已授权 ✅" : "未授权 → 系统设置 › 隐私与安全性 › 语音识别")

        allReady   = checks.allSatisfy { $0.status == .ok }
        // 只有权限报错时才显示横幅（不再因 Ollama/Whisper 未就绪而弹出）
        showBanner = checks.contains { $0.status == .error }
    }

    func markWhisperReady() {
        updateCheck(3, status: .ok, detail: "已加载 ✅")
        showBanner = checks.filter { $0.status != .ok }.count > 0
    }

    private func checkOllama() async -> Bool {
        guard let url = URL(string: "http://localhost:11434/api/tags") else { return false }
        var req = URLRequest(url: url, timeoutInterval: 2)
        req.timeoutInterval = 2
        return (try? await URLSession.shared.data(for: req)) != nil
    }

    private func updateCheck(_ index: Int, status: DiagnosticCheck.Status, detail: String) {
        guard index < checks.count else { return }
        checks[index].status = status
        checks[index].detail = detail
    }
}
