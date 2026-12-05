// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
//
// SenseVoice 模型管理：下载、字节校验、状态。
// 模型授权：FunASR License v1.1，可商用须署名 Alibaba/FunAudioLLM（About 页已注）。
// 字节常量来源：P0-A 对决实测（model.int8.onnx 239,233,841 / tokens.txt 315,894）。

import Foundation

// R10: shared 单例豁免说明——管理磁盘级全局资源（模型文件），进程内唯一实例，
// 与 CustomerLibrary.shared / InsightSettings.shared 同等地位，不新增业务单例。
@MainActor
final class SenseVoiceModelManager: ObservableObject {

    static let shared = SenseVoiceModelManager()

    // MARK: - 路径与字节校验常量

    static let modelDirName = "sensevoice"
    static let modelFileName = "model.int8.onnx"
    static let tokensFileName = "tokens.txt"
    static let expectedModelBytes: Int64 = 239_233_841   // 截断 stub 教训：必须校验
    static let expectedTokensBytes: Int64 = 315_894

    private var modelDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BilingualCaption/models/\(Self.modelDirName)", isDirectory: true)
    }

    var modelPath: String { modelDir.appendingPathComponent(Self.modelFileName).path }
    var tokensPath: String { modelDir.appendingPathComponent(Self.tokensFileName).path }

    // MARK: - 状态

    @Published private(set) var isAvailable = false
    @Published private(set) var downloadProgress: Double = 0
    @Published private(set) var isDownloading = false

    private init() { checkAvailability() }

    // MARK: - 可用性检查（字节校验）

    func checkAvailability() {
        let fm = FileManager.default
        let modelOK = (try? fm.attributesOfItem(atPath: modelPath)[.size] as? Int64)
                       .map { $0 == Self.expectedModelBytes } ?? false
        let tokensOK = (try? fm.attributesOfItem(atPath: tokensPath)[.size] as? Int64)
                       .map { $0 == Self.expectedTokensBytes } ?? false
        isAvailable = modelOK && tokensOK
    }

    // MARK: - 下载（hf-mirror）

    func download() async {
        guard !isDownloading else { return }
        isDownloading = true
        defer { isDownloading = false; checkAvailability() }

        let mirror = UserDefaults.standard.string(forKey: SettingsKey.hfMirrorURL.rawValue)
            ?? "https://hf-mirror.com"
        let base = "\(mirror)/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main"

        try? FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)

        for (file, expectedBytes) in [
            (Self.modelFileName, Self.expectedModelBytes),
            (Self.tokensFileName, Self.expectedTokensBytes)
        ] {
            let dest = modelDir.appendingPathComponent(file)
            guard let url = URL(string: "\(base)/\(file)") else { continue }
            do {
                let (tmpURL, _) = try await URLSession.shared.download(from: url)
                // 字节校验——截断 stub 毒化缓存教训
                let size = (try? FileManager.default.attributesOfItem(atPath: tmpURL.path)[.size] as? Int64) ?? 0
                guard size == expectedBytes else {
                    NSLog("[SenseVoice] 字节校验失败 %@ (%lld != %lld)，删除截断文件", file, size, expectedBytes)
                    try? FileManager.default.removeItem(at: tmpURL)
                    return
                }
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmpURL, to: dest)
                NSLog("[SenseVoice] 下载完成: %@ (%lld bytes)", file, size)
            } catch {
                NSLog("[SenseVoice] 下载失败 %@: %@", file, error.localizedDescription)
                return
            }
        }
    }
}
