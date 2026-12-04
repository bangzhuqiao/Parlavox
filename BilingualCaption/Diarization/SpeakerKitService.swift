// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation
import AVFoundation
import SpeakerKit

/// 基于 WhisperKit SpeakerKit 的原生 CoreML 说话人分离。
/// 不需要 Python 环境，模型完全运行在本机 ANE/GPU。
@MainActor
final class SpeakerKitService: ObservableObject {
    static let shared = SpeakerKitService()

    @Published var isReady = false
    @Published var statusMessage = "未启动"

    var onDiarizationResult: ((String, [SpeakerTurn]) -> Void)?
    /// 未就绪或推理失败时回调（audioPath），供调用方复位 UI 状态
    var onDiarizationError: ((String) -> Void)?

    private var kit: SpeakerKit?
    private var loadTask: Task<Void, Never>?
    /// 一次性分离回调（按路径）：离线校正等独立调用方用，
    /// 命中时优先于全局 onDiarizationResult——不进录音会话的路由校验
    private var oneShotCompletions: [String: ([SpeakerTurn]?) -> Void] = [:]

    private init() {}

    // MARK: - Lifecycle

    func prepare() {
        guard loadTask == nil, !isReady else { return }
        statusMessage = "SpeakerKit 加载中…"
        loadTask = Task {
            do {
                // 使用与 Whisper 相同的镜像配置，解决国内 HuggingFace 超时
                let mirror = DownloadMirrorManager.shared.selectedURL
                let config = PyannoteConfig(
                    download: true,
                    modelEndpoint: mirror,
                    load: false   // lazy load on first diarize call
                )
                self.statusMessage = "SpeakerKit 下载模型中（镜像: \(mirror.contains("hf-mirror") ? "hf-mirror" : "官方")）…"
                let sk = try await SpeakerKit(config)
                self.kit = sk
                self.isReady = true
                self.statusMessage = "SpeakerKit ✅ 就绪"
            } catch {
                self.statusMessage = "SpeakerKit ❌: \(error.localizedDescription)"
            }
            self.loadTask = nil
        }
    }

    func stop() {
        loadTask?.cancel()
        loadTask = nil
        Task { await kit?.unloadModels() }
        kit = nil
        isReady = false
        statusMessage = "已停止"
    }

    // MARK: - Diarize

    /// 读取录音文件 → Float 样本 → SpeakerKit 推理 → 转换为 [SpeakerTurn] 回调
    func diarize(audioPath: String, numSpeakers: Int? = nil,
                 oneShot completion: (([SpeakerTurn]?) -> Void)? = nil) {
        if let completion { oneShotCompletions[audioPath] = completion }
        guard isReady, let kit else {
            statusMessage = "SpeakerKit 未就绪，跳过说话人分离"
            if let cb = oneShotCompletions.removeValue(forKey: audioPath) { cb(nil) }
            onDiarizationError?(audioPath)
            return
        }
        Task {
            do {
                let samples = try Self.loadAudioSamples(from: audioPath)
                statusMessage = "SpeakerKit 推理中…"
                let result = try await kit.diarize(audioArray: samples)
                let turns = result.segments.compactMap { seg -> SpeakerTurn? in
                    guard let speakerId = seg.speaker.speakerId else { return nil }
                    return SpeakerTurn(
                        label: "SPEAKER_\(String(format: "%02d", speakerId))",
                        start: Double(seg.startTime),
                        end: Double(seg.endTime)
                    )
                }
                self.statusMessage = "SpeakerKit ✅ 识别到 \(Set(turns.map(\.label)).count) 个说话人"
                if let cb = self.oneShotCompletions.removeValue(forKey: audioPath) {
                    cb(turns)
                } else {
                    self.onDiarizationResult?(audioPath, turns)
                }
            } catch {
                self.statusMessage = "SpeakerKit 推理失败: \(error.localizedDescription)"
                if let cb = self.oneShotCompletions.removeValue(forKey: audioPath) { cb(nil) }
                self.onDiarizationError?(audioPath)
            }
        }
    }

    // MARK: - Audio Loading

    private static func loadAudioSamples(from path: String) throws -> [Float] {
        let url = URL(fileURLWithPath: path)
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                   channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target) else {
            throw NSError(domain: "SpeakerKit", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建音频转换器"])
        }
        var samples: [Float] = []
        let bufSize: AVAudioFrameCount = 4096
        let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: bufSize)!
        while file.framePosition < file.length {
            try file.read(into: buf, frameCount: bufSize)
            guard let conv = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: bufSize) else { continue }
            var supplied = false
            var err: NSError?
            converter.convert(to: conv, error: &err) { _, st in
                if supplied { st.pointee = .noDataNow; return nil }
                supplied = true; st.pointee = .haveData; return buf
            }
            if err == nil, conv.frameLength > 0,
               let ch = conv.floatChannelData?[0] {
                samples.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(conv.frameLength)))
            }
        }
        return samples
    }
}
