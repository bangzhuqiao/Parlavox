// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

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

// 底部状态栏：Whisper 下载/加载进度（贴窗口底部，不遮字幕）
struct WhisperStatusBar: View {
    @StateObject private var monitor = WhisperDownloadMonitor.shared

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                if monitor.isDownloading {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.blue).font(.caption)
                    Text("下载 Whisper 精确模型")
                        .font(.caption)
                    Spacer()
                    // 进度条
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.2))
                            RoundedRectangle(cornerRadius: 2).fill(Color.blue)
                                .frame(width: geo.size.width * monitor.downloadProgress)
                                .animation(.linear(duration: 0.5), value: monitor.downloadProgress)
                        }
                    }
                    .frame(width: 120, height: 4)
                    Text(monitor.statusText)
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    ProgressView().scaleEffect(0.6).frame(width: 14, height: 14)
                    Text("Whisper 精确模型编译中（首次约 1 分钟，仅需一次）")
                        .font(.caption)
                    Spacer()
                    Text("目前使用 SF 实时预览")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Color(NSColor.windowBackgroundColor))
        }
        .onAppear { monitor.startMonitoring() }
        .onDisappear { monitor.stopMonitoring() }
    }
}

// 右上角小浮标（备用，当前不用）
struct WhisperLoadingChip: View {
    @StateObject private var monitor = WhisperDownloadMonitor.shared

    var body: some View {
        HStack(spacing: 6) {
            if monitor.isDownloading {
                // 下载中：显示进度
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.circle")
                            .font(.caption2)
                        Text("下载 Whisper \(monitor.statusText)")
                            .font(.caption2.monospacedDigit())
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.3))
                            Capsule().fill(Color.accentColor)
                                .frame(width: geo.size.width * monitor.downloadProgress)
                        }
                    }
                    .frame(width: 120, height: 3)
                }
            } else {
                // 编译/加载中：简单转圈
                ProgressView().scaleEffect(0.55).frame(width: 14, height: 14)
                Text("精确模型加载中…")
                    .font(.caption2)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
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
        "openai_whisper-tiny":                             46_000_000,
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
    /// 当前监控的模型（自动升级下载 small、状态栏下载大模型时，下载目标≠设置里的当前模型，
    /// 必须从调用方传入，不能从设置回读）
    var monitoredModelId: String =
        UserDefaults.standard.string(forKey: SettingsKey.whisperModelId.rawValue) ?? ModelAutoUpgrade.bundledModelId
    /// 预期大小跟着 monitoredModelId 走
    private var expectedTotal: Int64 { modelSizes[monitoredModelId] ?? 632_000_000 }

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
        guard timer == nil else { return }   // 幂等：状态栏和自动升级可能同时调用
        // monitoredModelId 由调用方负责设置，这里不从设置回读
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
