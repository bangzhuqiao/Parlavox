// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import WhisperKit
import AVFoundation
import Foundation

// MARK: - 热词纯函数（mirror 测试覆盖）

/// 客户词优先、大小写去重、保序、封顶。customer 为空时 = global 原序前 cap 个（零回归）。
func mergeHotwords(global: [String], customer: [String], cap: Int) -> [String] {
    if customer.isEmpty { return Array(global.prefix(cap)) }
    var seen = Set<String>()
    var result: [String] = []
    for w in customer + global {
        let key = w.lowercased()
        guard !key.isEmpty, seen.insert(key).inserted else { continue }
        result.append(w)
        if result.count >= cap { break }
    }
    return result
}

/// nil = 不设 promptTokens（零回归场景：不选客户且非英文）。
func buildWhisperPrimer(lang: String?, globalWords: [String], customerWords: [String]) -> String? {
    if lang == "en" {
        var primer = "Good morning, everyone. Welcome to today's meeting! Let's get started, shall we?"
        let words = mergeHotwords(global: globalWords, customer: customerWords, cap: 24)
        if !words.isEmpty { primer += " Today's topics include: " + words.joined(separator: ", ") + "." }
        return primer
    }
    guard !customerWords.isEmpty else { return nil }
    let words = mergeHotwords(global: globalWords, customer: customerWords, cap: 24)
    return "以下是一段会议录音，内容涉及：" + words.joined(separator: "，") + "。"
}

/// 逗号/顿号/换行分隔解析：trim、去空、去重保序。
func parseHotwordInput(_ raw: String) -> [String] {
    var seen = Set<String>()
    return raw.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
        .compactMap { w -> String? in
            let t = w.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, seen.insert(t).inserted else { return nil }
            return t
        }
}

/// WhisperKit-based ASR engine — VAD-triggered batch transcription.
/// Used as the "final" high-accuracy path; SpeechAnalyzerEngine handles "partial" display.
final class WhisperKitEngine: ASREngine, @unchecked Sendable {
    // MARK: - ASREngine conformance
    let engineName: String
    let channel: ChannelType
    var onError: ((String) -> Void)?
    private var resultHandler: (@Sendable (ASRResult) -> Void)?

    // MARK: - 热词（由 ASREngineManager 在 start 时注入）
    var sessionHotwords: [String] = []

    // MARK: - Config
    let modelName: String
    /// 语言提示（"" = 自动检测）。每次录音由 beginSession 更新，
    /// 否则预热时的语言会被写死（预热用英文 → 中文会议也按英文解码）。
    private var language: String

    // MARK: - State
    private var whisperKit: WhisperKit?
    private(set) var isRunning = false

    // MARK: - Audio buffer (Float32, 16 kHz mono)
    private let bufferLock = NSLock()
    private var audioBuffer: [Float] = []
    private let sampleRate: Double = 16_000

    // 时间戳：相对录音开始的毫秒 = sessionBaseMs + 采样数换算
    private var recordingStartMs: Int64 = 0
    private var sessionBaseMs: Int64 = -1      // 第一帧到达时确定（Whisper 可能在录音中途才加载完）
    private var totalSamplesReceived: Int = 0
    private var bufferStartSample: Int = 0

    // VAD
    private var silenceSampleCount = 0
    private var speechSampleCount = 0          // 当前缓冲里"有声"的采样数
    private var isTranscribing = false
    private var lastPartialTime: Date = Date()

    /// 设置页的 vadThreshold 滑块是 0.3–0.7 的"灵敏度"，换算成均方能量阈值。
    /// 原来直接把 0.5 当能量阈值用 → 所有音频都被判成静音，句子被切成 0.8s 碎片。
    private var silenceEnergyThreshold: Float {
        let v = UserDefaults.standard.double(forKey: SettingsKey.vadThreshold.rawValue)
        let rms: Double
        if v >= 0.05 { rms = 0.012 * pow(2.0, (min(v, 1.0) - 0.5) / 0.2) }  // 0.3→0.006, 0.5→0.012, 0.7→0.024
        else if v > 0 { return Float(v) }   // 旧版直接存的能量值
        else { rms = 0.012 }
        return Float(rms * rms)
    }
    private var silenceSamplesNeeded: Int {
        let ms = UserDefaults.standard.double(forKey: SettingsKey.silenceMs.rawValue)
        let base = max(300, ms > 0 ? ms : 800)
        // 英文会话强制更长静音窗：英文从句间停顿短，窗口太短 tiny/small 没有足够
        // 上下文，输出会丢标点（"英文标点很少"的主因之一）
        let effective = (language == "en") ? max(base, 1200) : base
        return Int(effective / 1000.0 * sampleRate)
    }
    /// 低于此数量的"有声"采样不送 Whisper，防止静音段幻听（"谢谢观看"等）
    /// 英文提高到 0.4s：过短的英文片段同样会导致标点缺失
    private var minSpeechSamples: Int {
        Int(sampleRate * (language == "en" ? 0.4 : 0.15))
    }
    private var maxBufferSamples: Int { Int(sampleRate * 25) }

    /// SF 健康时 Whisper partial 是无用功（算完即丢弃），由管理器在 SF 超时时开启
    var partialsEnabled = false

    init(
        modelName: String = "openai_whisper-large-v3_turbo",
        language: String = "en",
        channel: ChannelType = .local
    ) {
        self.modelName = modelName
        self.language = language
        self.channel = channel
        self.engineName = "WhisperKit[\(modelName)]"
    }

    func setResultHandler(_ handler: @escaping @Sendable (ASRResult) -> Void) {
        resultHandler = handler
    }

    // MARK: - Lifecycle

    /// 内置模型 id——必须与 ModelAutoUpgrade.bundledModelId 保持一致
    static let bundledModelId = "openai_whisper-tiny"

    /// App Bundle 中内置的 tiny 模型路径（开箱即用，断网可用）
    static var bundledModelPath: String? {
        Bundle.main.url(forResource: bundledModelId, withExtension: nil, subdirectory: "WhisperModels")?.path
    }

    /// 实际加载成功的模型 id（状态栏真态用）：内置分支=tiny，网络分支=modelName。
    /// 不能用 engine.modelName 代替——那只是"配置想要的名字"，不等于真在跑的模型
    private(set) var actuallyLoadedModelId: String?

    func start() async throws {
        // 1. 仅当目标模型就是内置 tiny 时才走 Bundle 加载（无需下载，~2s 本地加载）。
        //    之前这里不判 modelName：用户选了 small/turbo 也会被劫持成 tiny，
        //    状态栏却显示 small——"不确定是不是真在用当前模型"的根因
        if modelName == Self.bundledModelId, let bundled = Self.bundledModelPath, whisperKit == nil {
            let config = WhisperKitConfig(
                modelFolder: bundled,
                verbose: false,
                logLevel: .error,
                prewarm: false,
                load: true,
                download: false
            )
            whisperKit = try await WhisperKit(config)
            do {
                _ = try await whisperKit?.transcribe(
                    audioArray: [Float](repeating: 0, count: Int(sampleRate)),
                    decodeOptions: DecodingOptions(task: .transcribe, language: "en"))
            } catch { NSLog("[Parlavox] Whisper 内置预热失败: %@", error.localizedDescription) }
            actuallyLoadedModelId = Self.bundledModelId
            isRunning = true
            return
        }
        // 2. 两步加载网络模型：先试镜像，失败再试官方源
        let official = "https://huggingface.co"
        let preferred = DownloadMirrorManager.shared.selectedURL
        do {
            whisperKit = try await load(endpoint: preferred)
        } catch {
            guard preferred != official else { throw error }
            onError?("镜像 \(preferred) 加载失败，改用官方源重试")
            whisperKit = try await load(endpoint: official)
        }
        // CoreML 首次专门化很慢（实测 10-60s），先用 1s 静音预推理，
        // "加载完成"才是真的能用；这期间由 SF 兜底
        do {
            _ = try await whisperKit?.transcribe(
                audioArray: [Float](repeating: 0, count: Int(sampleRate)),
                decodeOptions: DecodingOptions(task: .transcribe, language: "en"))
        } catch { NSLog("[Parlavox] Whisper 网络模型预热失败: %@", error.localizedDescription) }
        actuallyLoadedModelId = modelName
        isRunning = true
    }

    private func load(endpoint: String) async throws -> WhisperKit {
        try await WhisperKit(WhisperKitConfig(
            model: modelName,
            modelEndpoint: endpoint,
            verbose: false,
            logLevel: .error,
            download: true
        ))
    }

    /// 开始一次新的录音会话：清空残留音频，更新语言和时间基准。
    func beginSession(language: String, recordingStartMs: Int64) {
        bufferLock.withLock {
            self.language = language
            self.recordingStartMs = recordingStartMs
            sessionBaseMs = -1
            audioBuffer = []
            totalSamplesReceived = 0
            bufferStartSample = 0
            silenceSampleCount = 0
            speechSampleCount = 0
            isTranscribing = false
        }
        lastPartialTime = Date()
    }

    func stop() async {
        isRunning = false
        bufferLock.withLock { audioBuffer = []; speechSampleCount = 0; silenceSampleCount = 0 }
    }

    /// 录音结束：等在途的转写跑完，再把缓冲里剩下的最后一句转成 final。
    func flush() async {
        for _ in 0..<200 {  // 最多等 10s
            if bufferLock.withLock({ !isTranscribing }) { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let job: Job? = bufferLock.withLock {
            guard !isTranscribing, speechSampleCount >= minSpeechSamples else {
                audioBuffer = []; speechSampleCount = 0; silenceSampleCount = 0
                return nil
            }
            return takeFinalJobLocked()
        }
        if let job { await runTranscription(job) }
    }

    func transcribeAudio(_ samples: [Float], language: String = "") async throws -> String {
        guard let wk = whisperKit else {
            throw NSError(domain: "WhisperKit", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "WhisperKit 未加载"])
        }
        let lang: String? = language.isEmpty ? nil : language
        let options = DecodingOptions(task: .transcribe, language: lang, temperatureFallbackCount: 1,
                                      detectLanguage: lang == nil)
        let results = try await wk.transcribe(audioArray: samples, decodeOptions: options)
        let text = results.map { $0.text }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.normalizeChinese(text, language: results.first?.language ?? language)
    }

    // MARK: - Audio feed

    private struct Job {
        let samples: [Float]
        let startSample: Int
        let endSample: Int
        let isPartial: Bool
        let language: String
        let baseMs: Int64
    }

    /// 持有 bufferLock 时调用：把整段缓冲取走作为 final 任务。
    /// 取走而不是事后清空——转写要跑 1~2s，期间进来的新音频必须留在缓冲里。
    private func takeFinalJobLocked() -> Job {
        let job = Job(samples: audioBuffer, startSample: bufferStartSample,
                      endSample: totalSamplesReceived, isPartial: false,
                      language: language, baseMs: max(0, sessionBaseMs))
        audioBuffer = []
        bufferStartSample = totalSamplesReceived
        speechSampleCount = 0
        silenceSampleCount = 0
        isTranscribing = true
        return job
    }

    func feed(audioBuffer buf: AVAudioPCMBuffer, absoluteStartMs: Int64) async {
        guard isRunning, let channelData = buf.floatChannelData?[0], buf.frameLength > 0 else { return }
        let samples = Array(UnsafeBufferPointer(start: channelData, count: Int(buf.frameLength)))
        let energy = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
        let threshold = silenceEnergyThreshold
        let silenceNeeded = silenceSamplesNeeded

        let job: Job? = bufferLock.withLock {
            if sessionBaseMs < 0 { sessionBaseMs = max(0, absoluteStartMs - recordingStartMs) }
            audioBuffer.append(contentsOf: samples)
            totalSamplesReceived += samples.count

            if energy < threshold {
                silenceSampleCount += samples.count
            } else {
                silenceSampleCount = 0
                speechSampleCount += samples.count
            }

            // 缓冲里没有说话：只保留 0.5s 前导，不送 Whisper
            // 纯静音送进去会幻听（"谢谢观看 / Thank you." 等假字幕）
            if speechSampleCount < minSpeechSamples {
                let keep = Int(sampleRate * 0.5)
                if silenceSampleCount >= silenceNeeded && audioBuffer.count > keep {
                    let drop = audioBuffer.count - keep
                    audioBuffer.removeFirst(drop)
                    bufferStartSample += drop
                    speechSampleCount = 0
                }
                return nil
            }

            guard !isTranscribing else { return nil }   // 同一时间只跑一个转写

            if silenceSampleCount >= silenceNeeded || audioBuffer.count >= maxBufferSamples {
                return takeFinalJobLocked()
            }
            // partial 门控：SF 健康时跳过（SF 出预览，Whisper 专注 final），
            // 仅当 SF 超 3s 无响应（管理器设 partialsEnabled=true）时才算
            if partialsEnabled,
               Date().timeIntervalSince(lastPartialTime) >= 2.0,
               audioBuffer.count > Int(sampleRate) {
                isTranscribing = true
                return Job(samples: audioBuffer, startSample: bufferStartSample,
                           endSample: totalSamplesReceived, isPartial: true,
                           language: language, baseMs: max(0, sessionBaseMs))
            }
            return nil
        }

        if let job {
            Task.detached(priority: .userInitiated) { [weak self] in
                await self?.runTranscription(job)
            }
        }
    }

    // MARK: - Transcription

    private func runTranscription(_ job: Job) async {
        defer {
            bufferLock.withLock {
                isTranscribing = false
                lastPartialTime = Date()
            }
        }
        guard !job.samples.isEmpty, let wk = whisperKit else { return }

        // P0-B：按预设显式配置，全部参数显式禁止依赖默认值。
        // detectLanguage 永久废弃：A/B 实证证明在 whisper-small 上锁定英文，输出英文翻译（RTF 0.056，无用）。
        let lang = job.language   // 预设已保证非空（ScenarioProfile.whisperLanguage）
        var options = DecodingOptions(
            task: .transcribe,
            language: lang,
            temperature: 0.0,
            temperatureFallbackCount: 2,
            usePrefillPrompt: true,
            detectLanguage: false,        // 永久 false：A/B 对决证伪，不受 lang 是否为空影响
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: false,
            suppressBlank: true,
            compressionRatioThreshold: 2.4,
            logProbThreshold: -1.0
        )
        // primer 按预设策略：en→英文引子；zh/mix/zh2en→中文引子；无热词→nil
        // 热词幻觉风险已知：英文引子热词会顶替声学事实（Anthropic→Ansible 教训），仅用词典命中词
        if let primer = buildWhisperPrimer(
            lang: lang,
            globalWords: DictionaryManager.shared.allWords,
            customerWords: sessionHotwords
        ), let tokenizer = wk.tokenizer {
            options.promptTokens = tokenizer.encode(text: primer)
        }

        do {
            let results = try await wk.transcribe(audioArray: job.samples, decodeOptions: options)
            let detected = results.first?.language ?? job.language
            let text = Self.normalizeChinese(
                results.compactMap { $0.text }.joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                language: detected)
            guard !text.isEmpty, !Self.isNonSpeechTag(text) else { return }

            let asr = ASRResult(
                text: text,
                startMs: job.baseMs + Int64(job.startSample) * 1000 / Int64(sampleRate),
                endMs:   job.baseMs + Int64(job.endSample)   * 1000 / Int64(sampleRate),
                isPartial: job.isPartial,
                confidence: results.first?.segments.first.map { Float($0.avgLogprob) },
                detectedLanguage: detected,
                engine: engineName,
                channel: channel
            )
            resultHandler?(asr)
        } catch {
            onError?("WhisperKit error: \(error.localizedDescription)")
        }
    }

    // MARK: - Text normalization

    /// Whisper 识别普通话经常吐繁体字（"我們開會"），统一转成简体。
    static func normalizeChinese(_ text: String, language: String) -> String {
        guard language.hasPrefix("zh") || language.isEmpty,
              !UserDefaults.standard.bool(forKey: SettingsKey.keepTraditionalChinese.rawValue) else { return text }
        return text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
    }

    /// "[BLANK_AUDIO]"、"(music)"、"（音乐）" 等整段都是非语音标记——不上屏
    static func isNonSpeechTag(_ text: String) -> Bool {
        guard let f = text.first, let l = text.last else { return true }
        let pairs: [Character: Character] = ["[": "]", "(": ")", "（": "）", "【": "】", "*": "*"]
        return pairs[f] == l && text.count < 40
    }
}
