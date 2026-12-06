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

    // Step 0 诊断（confirm 后 revert）
    private var lastEmitDate: Date? = nil
    private var feedCallCount = 0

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
        audioBuffer = []
        accumulatedText = ""
        silenceSampleCount = 0
        speechSampleCount = 0
        totalSamplesReceived = 0
        sessionBaseMs = -1
        lastEmitDate = nil   // 跨会话 gap 污染防护（可选项）
        feedCallCount = 0
        NSLog("[SV-LOOP] started model=%@ recognizer=%@", mPath, recognizer != nil ? "ok" : "NIL")
    }

    func stop() async {
        NSLog("[SV-LOOP] stop-flush bufSamples=%d", audioBuffer.count)
        if !audioBuffer.isEmpty { await transcribeBuffer(isFinal: true) }
        recognizer = nil
        audioBuffer = []
        accumulatedText = ""
    }

    func feed(audioBuffer buf: AVAudioPCMBuffer, absoluteStartMs: Int64) async {
        // 心跳（必改 2）：每 40 次 feed ≈ 10s，死窗期间采集链路是否还活
        feedCallCount += 1
        if feedCallCount % 40 == 0 {
            NSLog("[SV-LOOP] heartbeat feed#%d bufSamples=%d isTranscribing=%d",
                  feedCallCount, audioBuffer.count, isTranscribing ? 1 : 0)
        }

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

        guard speechSampleCount >= minSpeechSamples else { return }
        // 必改 2：!isTranscribing 拆出单独 guard，让 feed-skip 可见
        guard !isTranscribing else {
            NSLog("[SV-LOOP] feed-skip isTranscribing=1 bufSamples=%d", audioBuffer.count)
            return
        }
        if silenceSampleCount >= silenceSamplesNeeded || audioBuffer.count >= maxBufferSamples {
            let reason = audioBuffer.count >= maxBufferSamples ? "maxBuf" : "silence"
            NSLog("[SV-LOOP] trigger reason=%@ bufSamples=%d", reason, audioBuffer.count)
            await transcribeBuffer(isFinal: false)
        }
    }

    func setResultHandler(_ handler: @escaping @Sendable (ASRResult) -> Void) {
        resultHandler = handler
    }

    // MARK: - 转写

    private func transcribeBuffer(isFinal: Bool) async {
        guard let rec = recognizer, !audioBuffer.isEmpty else { return }

        // [SV-LOOP] enter + [SV-WD] gap check（必改 1 & 可选项）
        let enterDate = Date()
        if let last = lastEmitDate {
            let gapMs = Int(enterDate.timeIntervalSince(last) * 1000)
            if gapMs >= 10000 {
                NSLog("[SV-WD] gap=%dms 录音中无 emit（诊断日志，Step 0）", gapMs)
            }
        }
        NSLog("[SV-LOOP] enter bufSamples=%d isFinal=%d", audioBuffer.count, isFinal ? 1 : 0)

        isTranscribing = true
        defer {
            let exitMs = Int(Date().timeIntervalSince(enterDate) * 1000)
            NSLog("[SV-LOOP] exit totalMs=%d", exitMs)
            isTranscribing = false
        }

        let samples = audioBuffer
        let startSample = totalSamplesReceived - samples.count
        // R7: 5s 重叠——保留尾部 overlapSamples 进下轮 buffer，mergeOverlap 才有内容可去重
        audioBuffer = Array(samples.suffix(overlapSamples))
        speechSampleCount = 0

        // 必改 3：decode 是 sherpa ONNX C++ binding，Swift 层无 throwing 声明；
        // C++ 内部异常会变成 fatal error，Swift 无 catch 路径——已声明。
        // 可见性依赖 decode-start/decode-end 两条日志夹断：若 decode 挂起，
        // 只会见到 decode-start 而不见 decode-end，且 heartbeat 继续——即冻结指纹。
        NSLog("[SV-LOOP] decode-start samples=%d", samples.count)
        let decodeStart = Date()
        let result = await Task.detached(priority: .userInitiated) {
            rec.decode(samples: samples, sampleRate: 16000)
        }.value
        let decodeMs = Int(Date().timeIntervalSince(decodeStart) * 1000)

        // 必改 1：decode-end 带原文内容（60 字截断），区分「真空串」vs「标签未剥离」
        let rawPreview  = String(result.text.prefix(60))
        let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimPreview = String(trimmed.prefix(60))
        NSLog("[SV-LOOP] decode-end ms=%d rawChars=%d trimChars=%d raw60=『%@』 trim60=『%@』",
              decodeMs, result.text.count, trimmed.count, rawPreview, trimPreview)

        var text = trimmed
        guard !text.isEmpty else {
            // 必改 1：empty 分支带原文内容，明确是真空串
            NSLog("[SV-ERR] empty-decode swallowed rawChars=%d raw60=『%@』",
                  result.text.count, rawPreview)
            return
        }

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
            isPartial: false,   // SenseVoice 只产出 final（可选项：已标注 isFinal=false）
            confidence: nil,
            detectedLanguage: "zh",
            engine: engineName,
            channel: channel)

        // 必改 1：[SV-EMIT] 带文字内容 + 距上次 emit 间隔
        let gapSinceEmit = lastEmitDate.map { Int(Date().timeIntervalSince($0) * 1000) } ?? -1
        NSLog("[SV-EMIT] final chars=%d gapMs=%d text60=『%@』",
              text.count, gapSinceEmit, String(text.prefix(60)))
        lastEmitDate = Date()

        await MainActor.run { [asr] in
            self.resultHandler?(asr)
        }
    }
}
