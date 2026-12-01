import SwiftUI

final class DiagnosticsBannerState: ObservableObject {
    @Published var dismissed = false
}

struct DiagnosticsBannerView: View {
    @ObservedObject var diag = StartupDiagnostics.shared
    @StateObject private var state = DiagnosticsBannerState()

    private var problemChecks: [StartupDiagnostics.DiagnosticCheck] {
        diag.checks.filter { $0.status == .warning || $0.status == .error }
    }

    var body: some View {
        if !state.dismissed && !problemChecks.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text("部分功能不可用").font(.caption.bold())
                    Spacer()
                    Button("关闭") { state.dismissed = true }
                        .font(.caption2).buttonStyle(.plain).foregroundColor(.secondary)
                }
                ForEach(problemChecks) { check in
                    HStack(spacing: 6) {
                        Image(systemName: check.icon)
                            .foregroundColor(check.status == .error ? .red : .orange)
                            .font(.caption2)
                        Text("\(check.name): \(check.detail)")
                            .font(.caption2)
                            .lineLimit(2)
                        if let label = check.actionLabel {
                            Button(label) { check.action?() }
                                .font(.caption2).buttonStyle(.bordered).controlSize(.mini)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Material.bar)
            .overlay(Rectangle().frame(height: 1).foregroundColor(.orange), alignment: .bottom)
        }
    }
}

// WhisperKit 加载横幅（嵌入字幕视图顶部）——含真实下载进度
struct WhisperLoadingBanner: View {
    @StateObject private var monitor = WhisperDownloadMonitor.shared

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                if monitor.isDownloading {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundColor(.white).font(.caption)
                } else {
                    ProgressView().scaleEffect(0.6).tint(.white)
                }
                Text(monitor.isDownloading ? "正在下载 Whisper 模型" : "Whisper 模型加载中")
                    .font(.caption.bold()).foregroundColor(.white)
                Spacer()
                Text(monitor.statusText)
                    .font(.caption2.monospaced()).foregroundColor(.white.opacity(0.9))
            }

            if monitor.isDownloading {
                // 真实下载进度条
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white.opacity(0.3))
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white)
                            .frame(width: geo.size.width * monitor.downloadProgress)
                    }
                }
                .frame(height: 4)

                HStack {
                    Text(monitor.downloadedText)
                    Spacer()
                    Text(monitor.etaText)
                }
                .font(.caption2).foregroundColor(.white.opacity(0.8))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.orange.opacity(0.9))
        .onAppear { monitor.startMonitoring() }
        .onDisappear { monitor.stopMonitoring() }
    }
}

// MARK: - WhisperKit 下载进度监控器（通过监控 HuggingFace 缓存文件大小）

@MainActor
final class WhisperDownloadMonitor: ObservableObject {
    static let shared = WhisperDownloadMonitor()

    @Published var downloadProgress: Double = 0    // 0.0 - 1.0
    @Published var downloadedBytes: Int64 = 0
    @Published var isDownloading: Bool = false
    @Published var downloadSpeed: Double = 0        // bytes/sec

    // 各模型的预期大小（字节）
    private let modelSizes: [String: Int64] = [
        "openai_whisper-small":                           220_000_000,
        "openai_whisper-large-v3-v20240930_turbo_632MB": 632_000_000,
        "openai_whisper-large-v3_turbo":                 954_000_000,
        "openai_whisper-large-v3-v20240930_626MB":       626_000_000,
        "openai_whisper-large-v3":                       1_500_000_000,
    ]

    // 修正：WhisperKit 实际下载路径是 Documents/huggingface，不是 .cache
    private let hfCacheDir: URL = {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("huggingface")
    }()

    private var timer: Timer?
    private var lastBytes: Int64 = 0
    private var lastTime: Date = Date()
    private var baselineBytes: Int64 = 0   // 开始监控前的缓存大小
    private var expectedTotal: Int64 = 632_000_000  // 默认 632MB turbo

    var statusText: String {
        if isDownloading {
            return "\(Int(downloadProgress * 100))%"
        }
        return ""
    }

    var downloadedText: String {
        let mb = Double(downloadedBytes) / 1_048_576
        let totalMB = Double(expectedTotal) / 1_048_576
        return String(format: "%.0f MB / %.0f MB", mb, totalMB)
    }

    var etaText: String {
        guard downloadSpeed > 0 && downloadProgress < 0.99 else { return "" }
        let remaining = Double(expectedTotal) - Double(downloadedBytes)
        let etaSec = Int(remaining / downloadSpeed)
        if etaSec < 60 { return "约 \(etaSec) 秒" }
        return "约 \(etaSec / 60) 分 \(etaSec % 60) 秒"
    }

    private init() {}

    func startMonitoring() {
        // 读取当前选择的模型大小
        let modelId = UserDefaults.standard.string(forKey: "whisperModelId") ?? "openai_whisper-large-v3-v20240930_turbo_632MB"
        expectedTotal = modelSizes[modelId] ?? 632_000_000
        baselineBytes = cacheSize()
        lastBytes = baselineBytes
        lastTime = Date()

        timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.update()
            }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }

    private func update() {
        let current = cacheSize()
        let newBytes = current - baselineBytes   // 本次下载的字节数
        let now = Date()
        let elapsed = now.timeIntervalSince(lastTime)

        if elapsed > 0 {
            downloadSpeed = Double(current - lastBytes) / elapsed
        }
        lastBytes = current
        lastTime = now

        if newBytes > 1_000_000 {  // 超过 1MB 才算真实下载中
            isDownloading = true
            downloadedBytes = newBytes
            downloadProgress = min(0.99, Double(newBytes) / Double(expectedTotal))
        } else {
            isDownloading = false
        }
    }

    private func cacheSize() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: hfCacheDir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: .skipsHiddenFiles
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
