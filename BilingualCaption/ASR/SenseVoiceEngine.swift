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

    // VAD & 触发参数
    private var silenceSampleCount = 0
    private var speechSampleCount = 0
    private let silenceSamplesNeeded: Int = 48_000       // 3s：silence 触发
    private let minSpeechSamples: Int = 4_800            // 0.3s：已无守卫用途，留作 VAD 校准参考
    private let maxBufferSamples: Int = 480_000          // 30s：maxBuf 兜底触发
    private let overlapSamples: Int = 0                  // C3: rolling advance 无重叠（消除前缀重复）
    // silenceEnergyThreshold（maxAbs 语义）：maxAbs >= 0.001 → speech；C6：初值，heartbeat 能量分布验收后调整
    private let silenceEnergyThreshold: Float = 0.001
    // energyFloor（maxAbs 语义）：maxAbs < 0.0001 → skip-silence + 低能量幻觉过滤；C6：同上
    private let energyFloor: Float = 0.0001

    // 节流 & 周期触发（C1: stop-flush 豁免—直调 transcribeBuffer；C2: periodic 15s 兜底）
    private var lastDecodeCompletedDate: Date = .distantPast
    private var samplesAtLastDecodeComplete: Int = 0
    private let minDecodeIntervalMs: Int = 3_000     // 节流最短间隔
    private let minNewSamplesForDecode: Int = 16_000 // 节流最少新音频（1s）
    private let periodicSpeechSamplesThreshold: Int = 240_000  // 15s speech → periodic 触发
    private var speechSamplesSinceLastDecode: Int = 0

    // 录音起点（由 ASREngineManager 注入）
    var recordingStartMs: Int64 = 0

    private var isTranscribing = false
    // accumulatedText/mergeOverlap 已删（必改三：全量 emit 替代 diff-emit）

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
        silenceSampleCount = 0
        speechSampleCount = 0
        speechSamplesSinceLastDecode = 0
        totalSamplesReceived = 0
        sessionBaseMs = -1
        lastEmitDate = nil
        feedCallCount = 0
        lastDecodeCompletedDate = .distantPast
        samplesAtLastDecodeComplete = 0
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
        // C1：stop-flush 豁免节流（直调 transcribeBuffer，不经 feed()）
        recognizer = nil
        audioBuffer = []
    }

    func feed(audioBuffer buf: AVAudioPCMBuffer, absoluteStartMs: Int64) async {
        feedCallCount += 1
        guard recognizer != nil,
              let channelData = buf.floatChannelData?[0], buf.frameLength > 0 else { return }

        let samples = Array(UnsafeBufferPointer(start: channelData, count: Int(buf.frameLength)))
        // 必改一：换用 maxAbs（最大绝对值），比 MSE 对低幅音频更有区分度
        let maxAbs = svMaxAbs(samples)
        lastFeedEnergy = maxAbs

        // heartbeat：speech/silence/energy（maxAbs 语义，C6 验收分布用）
        if feedCallCount % 40 == 0 {
            svLog("[SV-LOOP] heartbeat feed#\(feedCallCount) bufSamples=\(audioBuffer.count) isTranscribing=\(isTranscribing ? 1 : 0) speech=\(speechSamplesSinceLastDecode) silence=\(silenceSampleCount) energy=\(String(format: "%.6f", lastFeedEnergy))")
        }

        if sessionBaseMs < 0 { sessionBaseMs = max(0, absoluteStartMs - recordingStartMs) }
        audioBuffer.append(contentsOf: samples)
        totalSamplesReceived += samples.count

        // VAD（maxAbs 指标）
        if maxAbs < silenceEnergyThreshold {
            silenceSampleCount += samples.count
        } else {
            silenceSampleCount = 0
            speechSampleCount += samples.count
            speechSamplesSinceLastDecode += samples.count  // C2: periodic 计数
        }

        guard !isTranscribing else {
            svLog("[SV-LOOP] feed-skip isTranscribing=1 bufSamples=\(audioBuffer.count)")
            return
        }

        guard let reason = svShouldTrigger(
            silenceSampleCount: silenceSampleCount,
            audioBufferCount: audioBuffer.count,
            speechSamplesSinceLastDecode: speechSamplesSinceLastDecode,
            silenceSamplesNeeded: silenceSamplesNeeded,
            maxBufferSamples: maxBufferSamples,
            periodicSpeechSamples: periodicSpeechSamplesThreshold)
        else { return }

        // C5: skip-silence 先于节流（skip 是丢弃操作，不受节流）
        if svShouldSkipDecode(speechSamplesSinceLastDecode: speechSamplesSinceLastDecode,
                               windowMaxAbs: maxAbs, energyFloor: energyFloor) {
            svLog("[SV-ERR] skip-silence maxAbs=\(String(format: "%.6f", maxAbs)) reason=\(reason) bufSamples=\(audioBuffer.count)")
            // C5: rolling advance 丢弃静音 buffer，保留 overlap 上下文（overlap=0）
            audioBuffer = Array(audioBuffer.suffix(overlapSamples))
            silenceSampleCount = 0   // C3: 所有触发类型后均重置
            speechSamplesSinceLastDecode = 0
            samplesAtLastDecodeComplete = totalSamplesReceived
            lastDecodeCompletedDate = Date()
            return
        }

        // C1: 节流（maxBuf 豁免；stop-flush 通过 stop() 直调 transcribeBuffer 自然豁免）
        let msSinceLast = -lastDecodeCompletedDate.timeIntervalSinceNow * 1000
        let newSamples = totalSamplesReceived - samplesAtLastDecodeComplete
        if reason != "maxBuf" && svIsThrottled(msSinceLastDecode: msSinceLast,
                                                newSamplesAdded: newSamples,
                                                minDecodeIntervalMs: minDecodeIntervalMs,
                                                minNewSamples: minNewSamplesForDecode) {
            svLog("[SV-LOOP] throttled reason=\(reason) ms=\(Int(msSinceLast)) newSamples=\(newSamples)")
            return
        }

        // C3: 任意触发类型后重置 silence 计数
        silenceSampleCount = 0
        svLog("[SV-LOOP] trigger reason=\(reason) bufSamples=\(audioBuffer.count) speech=\(speechSamplesSinceLastDecode) energy=\(String(format: "%.6f", lastFeedEnergy))")
        await transcribeBuffer(isFinal: false)
    }

    func setResultHandler(_ handler: @escaping @Sendable (ASRResult) -> Void) {
        resultHandler = handler
    }

    // M-ACT：复用预热实例时重置录音会话状态（不重新加载 recognizer）
    func resetSession(recordingStartMs: Int64) {
        self.recordingStartMs = recordingStartMs
        audioBuffer = []
        silenceSampleCount = 0
        speechSampleCount = 0
        speechSamplesSinceLastDecode = 0
        totalSamplesReceived = 0
        sessionBaseMs = -1
        lastEmitDate = nil
        feedCallCount = 0
        lastDecodeCompletedDate = .distantPast
        samplesAtLastDecodeComplete = 0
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
            svLog("[SV-LOOP] exit totalMs=\(Int(Date().timeIntervalSince(enterDate) * 1000))")
            isTranscribing = false
            // C1 & 必改二：所有路径（含 isFinal）均更新节流状态
            lastDecodeCompletedDate = Date()
            samplesAtLastDecodeComplete = totalSamplesReceived
            speechSamplesSinceLastDecode = 0
        }

        let samples = audioBuffer
        let startSample = totalSamplesReceived - samples.count
        // C3: overlap=0，全量消费已解码音频，不保留前缀上下文（消除重复 emit）
        audioBuffer = Array(samples.suffix(overlapSamples))   // overlapSamples=0 → []
        speechSampleCount = 0

        svLog("[SV-LOOP] decode-start samples=\(samples.count)")
        decodeStartDate = Date()
        let result = await Task.detached(priority: .userInitiated) {
            rec.decode(samples: samples, sampleRate: 16000)
        }.value
        let decodeMs = Int(-(decodeStartDate?.timeIntervalSinceNow ?? 0) * 1000)
        decodeStartDate = nil

        let rawPreview = String(result.text.prefix(60))
        let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimPreview = String(trimmed.prefix(60))
        svLog("[SV-LOOP] decode-end ms=\(decodeMs) rawChars=\(result.text.count) trimChars=\(trimmed.count) raw60=『\(rawPreview)』 trim60=『\(trimPreview)』")

        guard !trimmed.isEmpty else {
            svLog("[SV-ERR] empty-decode swallowed rawChars=\(result.text.count) raw60=『\(rawPreview)』")
            return
        }

        // C4: 幻觉闸（能量感知）——纯标点常开，低能量 token 过滤
        if svIsHallucination(trimmed, windowMaxAbs: lastFeedEnergy, energyFloor: energyFloor) {
            svLog("[SV-ERR] hallucination-filtered text60=『\(trimPreview)』 energy=\(String(format: "%.6f", lastFeedEnergy))")
            return
        }

        // 必改三：全量 emit（无 diff，无 accumulatedText）
        let text = trimmed
        let baseMs = max(0, sessionBaseMs)
        let startMs = baseMs + Int64(startSample) * 1000 / Int64(sampleRate)
        let endMs   = baseMs + Int64(totalSamplesReceived) * 1000 / Int64(sampleRate)

        let asr = ASRResult(
            text: text,
            startMs: startMs,
            endMs:   endMs,
            isPartial: false,
            confidence: nil,
            detectedLanguage: "zh",   // C-8 修复目标（mix preset 语言检测），当前维持 zh 兼容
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
/// 触发条件纯函数（C2 加 periodic 路径）
/// isTranscribing 由调用方 guard 处理，此函数仅做 buffer 状态判断
func svShouldTrigger(silenceSampleCount: Int,
                     audioBufferCount: Int,
                     speechSamplesSinceLastDecode: Int = 0,
                     isTranscribing: Bool = false,
                     silenceSamplesNeeded: Int = 48_000,
                     maxBufferSamples: Int = 480_000,
                     periodicSpeechSamples: Int = 240_000) -> String? {
    guard !isTranscribing else { return nil }
    if audioBufferCount >= maxBufferSamples { return "maxBuf" }
    if silenceSampleCount >= silenceSamplesNeeded { return "silence" }
    if speechSamplesSinceLastDecode >= periodicSpeechSamples { return "periodic" }  // C2
    return nil
}

/// 节流检查（C1: maxBuf 豁免由调用方处理；stop-flush 通过 stop() 直调 transcribeBuffer 自然豁免）
func svIsThrottled(msSinceLastDecode: Double,
                   newSamplesAdded: Int,
                   minDecodeIntervalMs: Int = 3_000,
                   minNewSamples: Int = 16_000) -> Bool {
    msSinceLastDecode < Double(minDecodeIntervalMs) || newSamplesAdded < minNewSamples
}

/// Skip-silence 检查（C5）：无语音计数 + 当前窗口低能量 → 跳过 decode（丢弃静音 buffer）
func svShouldSkipDecode(speechSamplesSinceLastDecode: Int,
                        windowMaxAbs: Float,
                        energyFloor: Float = 0.0001) -> Bool {
    speechSamplesSinceLastDecode == 0 && windowMaxAbs < energyFloor
}

/// maxAbs 能量（必改一指标替换 MSE）
func svMaxAbs(_ samples: [Float]) -> Float {
    samples.reduce(Float(0)) { max($0, abs($1)) }
}

/// 幻觉过滤（C4：能量感知）
/// 纯标点：CharacterSet 判定，全能量段安全；低能量 token 仅低能量窗过滤（避免误杀 mix preset 英文）
func svIsHallucination(_ text: String, windowMaxAbs: Float, energyFloor: Float = 0.0001) -> Bool {
    let t = text.trimmingCharacters(in: .whitespaces)
    if t.isEmpty { return true }
    // 纯标点（CharacterSet.punctuationCharacters）：常开
    if t.unicodeScalars.allSatisfy({ CharacterSet.punctuationCharacters.union(.whitespaces).contains($0) }) {
        return true
    }
    // 低能量窗特定幻觉 token（C4：高能量时 "I" 是合法英文，不过滤）
    if windowMaxAbs < energyFloor {
        let tokens: Set<String> = ["I.", "The.", "I"]
        if tokens.contains(t) { return true }
    }
    return false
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
