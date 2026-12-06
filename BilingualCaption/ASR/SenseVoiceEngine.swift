// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
//
// SenseVoice final ASR 引擎（主链路，非流式）。
// 模型：SenseVoice-Small int8，FunASR License v1.1，署名 Alibaba/FunAudioLLM。
// 实证依据：P0-A 对决 RTF 0.043 / 标点 0.077 / 无结巴，优于 WhisperKit small（RTF 0.092）。
//
// 架构：只产出 final 段（不做流式 partial），与 WhisperKitEngine 同层。
// Partial 仍由 SpeechAnalyzerEngine 承担。
// 触发机制：缓冲音频到静音门限 → 一次性解码 → 回调 resultHandler。
//
// 重叠去重：30s 窗 + 5s overlap，mergeOverlap（P0-A.3 标点容错版）。
// Known limitation：同音异字边界重复（欧松版/欧松板），spike 阶段已记录。

import Foundation
import AVFoundation
import SherpaOnnx

final class SenseVoiceEngine: ASREngine, @unchecked Sendable {

    // MARK: - ASREngine 合约

    let engineName = "SenseVoice"
    let channel: ChannelType
    var onError: ((String) -> Void)?

    // MARK: - 内部状态

    private var resultHandler: (@Sendable (ASRResult) -> Void)?
    private let modelManager = SenseVoiceModelManager.shared
    private var recognizer: SherpaOnnxOfflineRecognizer?
    private var audioBuffer: [Float] = []
    private var sessionBaseMs: Int64 = -1
    private var totalSamplesReceived: Int = 0
    private let sampleRate: Int = 16000

    // 静音检测参数（与 WhisperKitEngine 一致）
    private var silenceSampleCount = 0
    private var speechSampleCount = 0
    private let silenceSamplesNeeded: Int = 48000   // 3s
    private let minSpeechSamples: Int = 4800        // 0.3s
    private let maxBufferSamples: Int = 480000       // 30s
    private let overlapSamples: Int = 80000          // R7: 5s 重叠，flush 后保留尾部入下轮 buffer
    private let silenceEnergyThreshold: Float = 0.001

    // 录音起点（由 ASREngineManager 注入）
    var recordingStartMs: Int64 = 0

    private var isTranscribing = false
    private var accumulatedText = ""   // 跨段累积，mergeOverlap 去重

    init(channel: ChannelType) {
        self.channel = channel
    }

    // MARK: - ASREngine 生命周期

    func start() async throws {
        // 访问 @MainActor 属性需要切到主 actor
        let (available, mPath, tPath) = await MainActor.run {
            (modelManager.isAvailable, modelManager.modelPath, modelManager.tokensPath)
        }
        guard available else {
            throw NSError(domain: "SenseVoice", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "模型文件不存在或字节校验失败"])
        }
        NSLog("[SenseVoice] 加载模型: %@", mPath)
        let svConfig = sherpaOnnxOfflineSenseVoiceModelConfig(
            model: mPath,
            useInverseTextNormalization: true)
        let modelConfig = sherpaOnnxOfflineModelConfig(tokens: tPath, senseVoice: svConfig)
        var config = sherpaOnnxOfflineRecognizerConfig(
            featConfig: sherpaOnnxFeatureConfig(sampleRate: 16000, featureDim: 80),
            modelConfig: modelConfig)
        recognizer = SherpaOnnxOfflineRecognizer(config: &config)
        NSLog("[SenseVoice] 引擎就绪 (useITN=true)")
        audioBuffer = []
        accumulatedText = ""
        silenceSampleCount = 0
        speechSampleCount = 0
        totalSamplesReceived = 0
        sessionBaseMs = -1
    }

    func stop() async {
        if !audioBuffer.isEmpty { await transcribeBuffer(isFinal: true) }
        recognizer = nil
        audioBuffer = []
        accumulatedText = ""
    }

    func feed(audioBuffer buf: AVAudioPCMBuffer, absoluteStartMs: Int64) async {
        guard recognizer != nil,
              let channelData = buf.floatChannelData?[0], buf.frameLength > 0 else { return }

        let samples = Array(UnsafeBufferPointer(start: channelData, count: Int(buf.frameLength)))
        let energy = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)

        if sessionBaseMs < 0 { sessionBaseMs = max(0, absoluteStartMs - recordingStartMs) }
        audioBuffer.append(contentsOf: samples)
        totalSamplesReceived += samples.count

        if energy < silenceEnergyThreshold {
            silenceSampleCount += samples.count
        } else {
            silenceSampleCount = 0
            speechSampleCount += samples.count
        }

        guard speechSampleCount >= minSpeechSamples, !isTranscribing else { return }
        if silenceSampleCount >= silenceSamplesNeeded || audioBuffer.count >= maxBufferSamples {
            await transcribeBuffer(isFinal: false)
        }
    }

    func setResultHandler(_ handler: @escaping @Sendable (ASRResult) -> Void) {
        resultHandler = handler
    }

    // MARK: - 转写

    private func transcribeBuffer(isFinal: Bool) async {
        guard let rec = recognizer, !audioBuffer.isEmpty else { return }
        isTranscribing = true
        defer { isTranscribing = false }

        let samples = audioBuffer
        let startSample = totalSamplesReceived - samples.count
        // R7: 5s 重叠——保留尾部 overlapSamples 进下轮 buffer，mergeOverlap 才有内容可去重
        audioBuffer = Array(samples.suffix(overlapSamples))
        speechSampleCount = 0

        // 在 Task.detached 里做 CPU 密集转写，不阻塞 main actor
        let result = await Task.detached(priority: .userInitiated) {
            rec.decode(samples: samples, sampleRate: 16000)
        }.value

        var text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        NSLog("[SV-C8] decode raw=『%@』 trimmed=『%@』 len=%d", result.text, text, text.count)  // C-8 探针，确认后 revert
        guard !text.isEmpty else { return }

        // mergeOverlap 去重（P0-A.3 标点容错版）
        if !accumulatedText.isEmpty {
            text = mergeOverlap(accumulatedText, text)
        }
        accumulatedText += text

        let baseMs = max(0, sessionBaseMs)
        let startMs = baseMs + Int64(startSample) * 1000 / Int64(sampleRate)
        let endMs   = baseMs + Int64(totalSamplesReceived) * 1000 / Int64(sampleRate)

        let asr = ASRResult(
            text: text,
            startMs: startMs,
            endMs:   endMs,
            isPartial: false,
            confidence: nil,
            detectedLanguage: "zh",
            engine: engineName,
            channel: channel)

        await MainActor.run { [asr] in
            self.resultHandler?(asr)
        }
    }
}
