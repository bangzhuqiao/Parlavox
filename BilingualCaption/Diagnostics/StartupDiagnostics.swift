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
        checks = [
            DiagnosticCheck(name: "麦克风权限",    detail: "录制语音",              status: .checking),
            DiagnosticCheck(name: "语音识别权限",  detail: "SFSpeechRecognizer",   status: .checking),
            DiagnosticCheck(name: "Ollama 翻译",  detail: "http://localhost:11434", status: .checking,
                            actionLabel: "复制命令",
                            action: {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString("ollama serve", forType: .string)
                            }),
            DiagnosticCheck(name: "Whisper 模型", detail: "高精度识别",             status: .checking),
        ]

        // 1. Microphone
        updateCheck(0, status: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? .ok : .error,
                    detail: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                        ? "已授权" : "未授权 → 请在系统设置 › 隐私 › 麦克风中授权")

        // 2. Speech recognition
        updateCheck(1, status: SFSpeechRecognizer.authorizationStatus() == .authorized ? .ok : .error,
                    detail: SFSpeechRecognizer.authorizationStatus() == .authorized
                        ? "已授权" : "未授权 → 请允许语音识别权限")

        // 3. Ollama
        let ollamaOK = await checkOllama()
        updateCheck(2, status: ollamaOK ? .ok : .warning,
                    detail: ollamaOK
                        ? "qwen3.5:9b 可用 ✅"
                        : "未运行 → 翻译和AI总结不可用。点「复制命令」后在终端粘贴执行")

        // 4. Whisper (always warning until loaded; ASREngineManager sets whisperLoaded when done)
        updateCheck(3, status: .warning,
                    detail: "后台下载中（首次约 3-5 分钟，1.5 GB）。加载完成前中文识别质量受限")

        allReady  = checks.filter { $0.status == .error   }.isEmpty
        showBanner = checks.filter { $0.status != .ok }.count > 0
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
