// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
//
// SenseVoice 模型管理：下载、字节校验、激活、预热。
// 模型授权：FunASR License v1.1，可商用须署名 Alibaba/FunAudioLLM（About 页已注）。
// 字节常量来源：P0-A 对决实测（model.int8.onnx 239,233,841 / tokens.txt 315,894）。

import Foundation
import AVFoundation

// MARK: - 状态机（M-ACT）

enum SVModelState: Equatable {
    case notDownloaded
    case downloading(progress: Double)
    case downloaded    // 字节校验通过，未预热
    case activating    // 预热中（SenseVoiceEngine.start() 运行中）
    case activated     // recognizer 已加载，录音首击零加载
}

// MARK: - 下载函数类型（M-DL 测试注入，closure 比 protocol 附加更简洁）

typealias SVDownloadFn = @Sendable (URL) async throws -> (URL, URLResponse)

// MARK: - SenseVoiceModelManager

// R10: shared 单例豁免说明——管理磁盘级全局资源（模型文件），进程内唯一实例。
@MainActor
final class SenseVoiceModelManager: ObservableObject {

    static let shared = SenseVoiceModelManager()

    // MARK: - 路径与字节校验常量

    static let modelDirName = "sensevoice"
    static let modelFileName = "model.int8.onnx"
    static let tokensFileName = "tokens.txt"
    static let expectedModelBytes: Int64 = 239_233_841
    static let expectedTokensBytes: Int64 = 315_894

    private var modelDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BilingualCaption/models/\(Self.modelDirName)", isDirectory: true)
    }

    var modelPath: String { modelDir.appendingPathComponent(Self.modelFileName).path }
    var tokensPath: String { modelDir.appendingPathComponent(Self.tokensFileName).path }

    // MARK: - 状态（M-DL + M-ACT）

    @Published private(set) var isAvailable = false
    @Published private(set) var modelState: SVModelState = .notDownloaded
    @Published private(set) var downloadError: String?    // 失败时显式红色 UI

    // M-ACT：预热实例（必答：retained，录音首击直接复用）
    private(set) var prewarmedEngine: SenseVoiceEngine?

    // M-DL 测试注入点（closure 注入，默认走 URLSession.shared.download）
    var downloadFn: SVDownloadFn = { url in try await URLSession.shared.download(from: url) }

    private init() { checkAvailability() }

    // MARK: - 可用性检查（字节校验）

    func checkAvailability() {
        let fm = FileManager.default
        let modelOK = (try? fm.attributesOfItem(atPath: modelPath)[.size] as? Int64)
                       .map { $0 == Self.expectedModelBytes } ?? false
        let tokensOK = (try? fm.attributesOfItem(atPath: tokensPath)[.size] as? Int64)
                       .map { $0 == Self.expectedTokensBytes } ?? false
        isAvailable = modelOK && tokensOK
        if case .downloading = modelState { } else {
            if case .activating = modelState { } else {
                if case .activated = modelState { } else {
                    modelState = isAvailable ? .downloaded : .notDownloaded
                }
            }
        }
    }

    // MARK: - 下载（M-DL：真实进度 + 显式失败 + hf-mirror fallback）

    func download() async {
        guard case .notDownloaded = modelState else { return }
        downloadError = nil
        modelState = .downloading(progress: 0)
        defer {
            checkAvailability()
            if !isAvailable && downloadError == nil {
                downloadError = "下载完成但字节校验失败，请重试"
                modelState = .notDownloaded
            }
        }

        let mirror = UserDefaults.standard.string(forKey: SettingsKey.hfMirrorURL.rawValue)
            ?? "https://hf-mirror.com"
        let officialBase = "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main"
        let mirrorBase = "\(mirror)/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main"

        try? FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)

        let files: [(String, Int64)] = [
            (Self.modelFileName, Self.expectedModelBytes),
            (Self.tokensFileName, Self.expectedTokensBytes)
        ]

        for (idx, (file, expectedBytes)) in files.enumerated() {
            let dest = modelDir.appendingPathComponent(file)
            let baseProgress = Double(idx) / Double(files.count)
            let slotProgress = 1.0 / Double(files.count)

            var succeeded = false
            for (attempt, base) in [(0, mirrorBase), (1, officialBase)] {
                guard let url = URL(string: "\(base)/\(file)") else { continue }
                if attempt == 1 {
                    NSLog("[SenseVoice] hf-mirror 失败，切换官方 HuggingFace 源: %@", url.absoluteString)
                    modelState = .downloading(progress: baseProgress)   // 重置本文件进度
                }
                do {
                    let (tmpURL, _) = try await downloadFn(url)
                    // 字节校验
                    let size = (try? FileManager.default.attributesOfItem(atPath: tmpURL.path)[.size] as? Int64) ?? 0
                    guard svCheckDownloadValid(fileSize: size, expectedBytes: expectedBytes) else {
                        NSLog("[SenseVoice] 字节校验失败 %@ (%lld != %lld)", file, size, expectedBytes)
                        try? FileManager.default.removeItem(at: tmpURL)
                        downloadError = "\(file) 字节校验失败（\(size) != \(expectedBytes)），请重试"
                        modelState = .notDownloaded
                        return
                    }
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: tmpURL, to: dest)
                    NSLog("[SenseVoice] 下载完成: %@ (%lld bytes, 源=%@)", file, size, attempt == 0 ? "mirror" : "official")
                    modelState = .downloading(progress: baseProgress + slotProgress)
                    succeeded = true
                    break
                } catch {
                    NSLog("[SenseVoice] 下载失败 %@ (尝试 %d): %@", file, attempt, error.localizedDescription)
                    if attempt == 1 {
                        downloadError = "\(file) 下载失败（已尝试 mirror 和官方源）：\(error.localizedDescription)"
                        modelState = .notDownloaded
                        return
                    }
                    // attempt==0 失败 → 继续循环走 attempt==1（官方源）
                }
            }
            if !succeeded {
                modelState = .notDownloaded
                return
            }
        }
    }

    func retryDownload() async {
        downloadError = nil
        modelState = .notDownloaded
        await download()
    }

    // MARK: - 激活/预热（M-ACT：retained 实例，首击零加载）

    func activate() async {
        guard isAvailable, case .downloaded = modelState else { return }
        modelState = .activating
        let engine = SenseVoiceEngine(channel: .local)
        do {
            try await engine.start()
            prewarmedEngine = engine   // 保留预热实例，不丢弃
            modelState = .activated
            svWriteActiveModel(Self.modelDirName)   // 纯函数，可单独测试
            NSLog("[SenseVoice] 预热完成，实例已就绪（录音首击零加载）")
        } catch {
            prewarmedEngine = nil
            modelState = .downloaded   // 退回 downloaded，不阻塞后续重试
            NSLog("[SenseVoice] 预热失败: %@", error.localizedDescription)
        }
    }

    /// 录音启动时调用：转移预热实例所有权给录音会话
    func takePrewarmedEngine() -> SenseVoiceEngine? {
        let engine = prewarmedEngine
        prewarmedEngine = nil
        return engine
    }

    /// 录音结束后可选择重新预热（后台非阻塞）
    func rewarmInBackground() {
        guard isAvailable else { return }
        modelState = .downloaded   // 允许 activate() 执行
        Task { await activate() }
    }
}

// MARK: - M-DL / M-ACT 纯函数（internal，供单测访问）

/// 下载完成字节校验——纯函数，可注入 fileSize 测试
func svCheckDownloadValid(fileSize: Int64, expectedBytes: Int64) -> Bool {
    fileSize == expectedBytes
}

/// M-ACT 激活写入——纯函数，activate() 调用；测试可传 key 参数隔离 UserDefaults
func svWriteActiveModel(_ modelDirName: String,
                        to key: String = SettingsKey.svActiveModelId.rawValue) {
    UserDefaults.standard.set(modelDirName, forKey: key)
}
