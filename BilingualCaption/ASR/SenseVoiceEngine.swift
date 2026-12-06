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

    // Step 1：看门狗 & 路径缓存（watchdog 重建 recognizer 时用，不再访问 @MainActor modelManager）
    private var watchdogTask: Task<Void, Never>?
    private var cachedModelPath = ""
    private var cachedTokensPath = ""
    private var decodeStartDate: Date? = nil   // 必改三：看门狗按 decode 开始时间判定 wedge

    // Step 0 诊断（confirm 后 revert）
    private var lastEmitDate: Date? = nil
    private var feedCallCount = 0
    private var lastFeedEnergy: Float = 0   // 必改二：heartbeat 附能量诊断
    // Step 0 诊断日志——写到 meetings 目录（与 meeting.json 同路径，绝对可写）
    static let svLogPath: String = {
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("BilingualCaption/meetings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("sv_debug.txt")
        // 每次启动清空
        try? "".write(to: url, atomically: false, encoding: .utf8)
        NSLog("[SV-PATH] svLogPath=%@", url.path)
        return url.path
    }()
    private func svLog(_ msg: String) {
        NSLog("%@", msg)
        guard let data = (msg + "\n").data(using: .utf8) else { return }
        let url = URL(fileURLWithPath: Self.svLogPath)
        // FileHandle forUpdating：既读又写，seekToEnd 后 append
        if let fh = try? FileHandle(forUpdating: url) {
            fh.seekToEndOfFile()
            fh.write(data)
            try? fh.close()
        } else {
            // 文件不存在时新建
            try? data.write(to: url, options: [])
        }
    }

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
        cachedModelPath = mPath    // Step 1: 看门狗重建 recognizer 时复用，不再访问 @MainActor
        cachedTokensPath = tPath
        audioBuffer = []
        accumulatedText = ""
        silenceSampleCount = 0
        speechSampleCount = 0
        totalSamplesReceived = 0
        sessionBaseMs = -1
        lastEmitDate = nil
        feedCallCount = 0
        svLog("[SV-LOOP] started model=\(mPath) recognizer=\(recognizer != nil ? "ok" : "NIL")")
        // Step 1：启动看门狗——10s 无 emit 且 isTranscribing=true → 丢弃旧 recognizer 并重建
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)   // 10s
                guard let self, self.recognizer != nil else { break }
                // 必改三：按 decode 持续时间判定 wedge，不再用 Int.max 哨兵
                // （Int.max 在 lastEmitDate=nil 时总命中，误杀健康首次 decode）
                if svDecodeIsStuck(decodeStartDate: self.decodeStartDate, isTranscribing: self.isTranscribing) {
                    self.svLog("[SV-WD] watchdog fired: decode stuck >10s—escalated: rebuild recognizer")
                    self.rebuildRecognizer()
                    self.isTranscribing = false
                    self.decodeStartDate = nil
                }
                // 仍打 gap 诊断日志（供分析，不再触发重建）
                let gapMs = self.lastEmitDate.map { Int(-$0.timeIntervalSinceNow * 1000) } ?? -1
                if gapMs > 10000 {
                    self.svLog("[SV-WD] gap=\(gapMs)ms 录音中无 emit（诊断）")
                }
            }
        }
    }

    // Step 1：看门狗重建——旧 recognizer 可能处于 C++ 层楔死状态，直接丢弃
    private func rebuildRecognizer() {
        guard !cachedModelPath.isEmpty, !cachedTokensPath.isEmpty else { return }
        let svConfig = sherpaOnnxOfflineSenseVoiceModelConfig(
            model: cachedModelPath, useInverseTextNormalization: true)
        let modelConfig = sherpaOnnxOfflineModelConfig(tokens: cachedTokensPath, senseVoice: svConfig)
        var config = sherpaOnnxOfflineRecognizerConfig(
            featConfig: sherpaOnnxFeatureConfig(sampleRate: 16000, featureDim: 80),
            modelConfig: modelConfig)
        recognizer = SherpaOnnxOfflineRecognizer(config: &config)   // 旧实例随引用释放
        svLog("[SV-WD] escalated: recognizer recreated (old instance discarded, 239MB briefly double-resident)")
    }

    func stop() async {
        watchdogTask?.cancel()
        watchdogTask = nil
        svLog("[SV-LOOP] stop-flush bufSamples=\(audioBuffer.count) isTranscribing=\(isTranscribing ? 1 : 0)")
        // Step 1 修复一：等待会话内 decode 结束再 flush，防止并发共用同一 recognizer 实例
        // 注：30s = 60 × 0.5s（原计划注释「最多60s」有误，实际 30s，已声明）
        var waited = 0
        while isTranscribing && waited < 60 {
            try? await Task.sleep(nanoseconds: 500_000_000)   // 0.5s
            waited += 1
        }
        if isTranscribing {
            svLog("[SV-ERR] stop waited 30s, isTranscribing still true—forcing flush anyway")
        }
        if !audioBuffer.isEmpty { await transcribeBuffer(isFinal: true) }
        recognizer = nil
        audioBuffer = []
        accumulatedText = ""
    }

    func feed(audioBuffer buf: AVAudioPCMBuffer, absoluteStartMs: Int64) async {
        feedCallCount += 1
        guard recognizer != nil,
              let channelData = buf.floatChannelData?[0], buf.frameLength > 0 else { return }

        let samples = Array(UnsafeBufferPointer(start: channelData, count: Int(buf.frameLength)))
        let energy = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
        lastFeedEnergy = energy   // 必改二：heartbeat 附能量诊断

        // 必改二：heartbeat 加 speech/silence/energy，佐证"能量低于阈值"推断
        if feedCallCount % 40 == 0 {
            svLog("[SV-LOOP] heartbeat feed#\(feedCallCount) bufSamples=\(audioBuffer.count) isTranscribing=\(isTranscribing ? 1 : 0) speech=\(speechSampleCount) silence=\(silenceSampleCount) energy=\(String(format: "%.6f", lastFeedEnergy))")
        }

        if sessionBaseMs < 0 { sessionBaseMs = max(0, absoluteStartMs - recordingStartMs) }
        audioBuffer.append(contentsOf: samples)
        totalSamplesReceived += samples.count

        if energy < silenceEnergyThreshold {
            silenceSampleCount += samples.count
        } else {
            silenceSampleCount = 0
            speechSampleCount += samples.count
        }

        // 触发（VAD 守卫已删——speechSampleCount 守卫曾把 maxBuf/silence 两条路全堵死）
        // VAD 只影响切分节奏，不充当点火闸门；buffer 状态直接驱动调度
        guard !isTranscribing else {
            svLog("[SV-LOOP] feed-skip isTranscribing=1 bufSamples=\(audioBuffer.count)")
            return
        }
        if let reason = svShouldTrigger(
            silenceSampleCount: silenceSampleCount,
            audioBufferCount: audioBuffer.count,
            silenceSamplesNeeded: silenceSamplesNeeded,
            maxBufferSamples: maxBufferSamples) {
            svLog("[SV-LOOP] trigger reason=\(reason) bufSamples=\(audioBuffer.count) speech=\(speechSampleCount) energy=\(String(format: "%.6f", lastFeedEnergy))")
            await transcribeBuffer(isFinal: false)
        }
    }

    func setResultHandler(_ handler: @escaping @Sendable (ASRResult) -> Void) {
        resultHandler = handler
    }

    // M-ACT：复用预热实例时重置录音会话状态（不重新加载 recognizer）
    func resetSession(recordingStartMs: Int64) {
        self.recordingStartMs = recordingStartMs
        audioBuffer = []
        accumulatedText = ""
        silenceSampleCount = 0
        speechSampleCount = 0
        totalSamplesReceived = 0
        sessionBaseMs = -1
        lastEmitDate = nil
        feedCallCount = 0
        svLog("[SV-LOOP] session-reset recordingStartMs=\(recordingStartMs) (prewarmed reuse)")
    }

    // MARK: - 转写

    private func transcribeBuffer(isFinal: Bool) async {
        guard let rec = recognizer, !audioBuffer.isEmpty else { return }

        // [SV-LOOP] enter + [SV-WD] gap check（必改 1 & 可选项）
        let enterDate = Date()
        if let last = lastEmitDate {
            let gapMs = Int(enterDate.timeIntervalSince(last) * 1000)
            if gapMs >= 10000 {
                svLog("[SV-WD] gap=\(gapMs)ms 录音中无 emit（诊断日志，Step 0）")
            }
        }
        svLog("[SV-LOOP] enter bufSamples=\(audioBuffer.count) isFinal=\(isFinal ? 1 : 0)")

        isTranscribing = true
        defer {
            let exitMs = Int(Date().timeIntervalSince(enterDate) * 1000)
            svLog("[SV-LOOP] exit totalMs=\(exitMs)")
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
        svLog("[SV-LOOP] decode-start samples=\(samples.count)")
        decodeStartDate = Date()   // 必改三：看门狗按此时间戳判定 wedge（now-start>10s）
        let result = await Task.detached(priority: .userInitiated) {
            rec.decode(samples: samples, sampleRate: 16000)
        }.value
        let decodeMs = Int(-(decodeStartDate?.timeIntervalSinceNow ?? 0) * 1000)
        decodeStartDate = nil   // 正常完成，清除时间戳

        // 必改 1：decode-end 带原文内容（60 字截断），区分「真空串」vs「标签未剥离」
        let rawPreview  = String(result.text.prefix(60))
        let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimPreview = String(trimmed.prefix(60))
        svLog("[SV-LOOP] decode-end ms=\(decodeMs) rawChars=\(result.text.count) trimChars=\(trimmed.count) raw60=『\(rawPreview)』 trim60=『\(trimPreview)』")

        var text = trimmed
        guard !text.isEmpty else {
            // 必改 1：empty 分支带原文内容，明确是真空串
            svLog("[SV-ERR] empty-decode swallowed rawChars=\(result.text.count) raw60=『\(rawPreview)』")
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
        svLog("[SV-EMIT] final chars=\(text.count) gapMs=\(gapSinceEmit) text60=『\(String(text.prefix(60)))』")
        lastEmitDate = Date()

        await MainActor.run { [asr] in
            self.resultHandler?(asr)
        }
    }
}

// MARK: - Step 1 纯函数（internal，供单测访问）

/// 看门狗触发条件判断：isTranscribing=true 且距上次 emit 超过阈值
/// thresholdMs 默认 10000（10s），测试可注入其他值
func svWatchdogShouldFire(gapMs: Int, isTranscribing: Bool, thresholdMs: Int = 10_000) -> Bool {
    isTranscribing && gapMs >= thresholdMs
}

/// 麦克风权限状态预检（纯函数，不直接调系统 API，便于注入测试）
/// TCC 残余风险声明：当 responsibleProc 为无麦克风权限的终端（如未授权 Tabby）时，
/// 预检通过（App bundle 自身有权）但 AVAudioEngine.inputNode 仍可能被 TCC 以 SIGABRT 终止。
/// 修复四使这种情况变为「优雅 throws」而非「TCC 在引擎内部杀进程」，但不能完全消除 TCC 机制本身。
/// 开发环境硬要求：从终端启动时须给该终端（如 Tabby）麦克风权限，或通过 open/访达启动。
/// 触发条件纯函数（必改四）：VAD 守卫已删，buffer 状态直接驱动
/// isTranscribing 由调用方先用 guard 过滤，此函数不含该检查——分离关注点，测试更清晰
func svShouldTrigger(silenceSampleCount: Int,
                     audioBufferCount: Int,
                     isTranscribing: Bool = false,  // 供测试注入，生产代码调用时已被 guard 过滤
                     silenceSamplesNeeded: Int = 48_000,
                     maxBufferSamples: Int = 480_000) -> String? {
    guard !isTranscribing else { return nil }
    if audioBufferCount >= maxBufferSamples { return "maxBuf" }
    if silenceSampleCount >= silenceSamplesNeeded { return "silence" }
    return nil
}

/// 看门狗 wedge 判定（必改三）：按 decode 持续时间，替代 Int.max 哨兵
/// decodeStartDate=nil = 未在 decode，返回 false
func svDecodeIsStuck(decodeStartDate: Date?,
                     isTranscribing: Bool,
                     thresholdSeconds: Double = 10.0) -> Bool {
    guard isTranscribing, let start = decodeStartDate else { return false }
    return -start.timeIntervalSinceNow > thresholdSeconds
}

func svValidateMicStatus(_ status: AVAuthorizationStatus) throws {
    guard status != .denied && status != .restricted else {
        throw NSError(domain: "AudioCapture", code: 4,
            userInfo: [NSLocalizedDescriptionKey:
                "麦克风权限被拒绝。请在系统设置 → 隐私与安全性 → 麦克风中开启，" +
                "或授予启动终端（如 Tabby）麦克风权限。"])
    }
}
