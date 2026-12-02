import WhisperKit
import AVFoundation
import Foundation

/// WhisperKit-based ASR engine — VAD-triggered batch transcription.
/// Used as the "final" high-accuracy path; SpeechAnalyzerEngine handles "partial" display.
final class WhisperKitEngine: ASREngine, @unchecked Sendable {
    // MARK: - ASREngine conformance
    let engineName: String
    let channel: ChannelType
    var onError: ((String) -> Void)?
    private var resultHandler: (@Sendable (ASRResult) -> Void)?

    // MARK: - Config
    let modelName: String
    /// Whisper 语言提示（"" = 自动检测）。每次录音由 beginSession 更新，
    /// 否则预热时的语言会被永久写死（预热用英文 → 中文会议也按英文识别）。
    private var language: String

    // MARK: - State
    private var whisperKit: WhisperKit?
    private(set) var isRunning = false

    // MARK: - Audio buffer (Float32, 16 kHz mono)
    // bufferLock 保护下面所有可变状态。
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

    /// 设置页的 vadThreshold 滑块是 0.3–0.7 的"灵敏度"，这里换算成均方能量阈值。
    /// （原来直接把 0.5 当能量阈值用 → 所有音频都被判成静音，句子被切成 0.8s 碎片。）
    private var silenceEnergyThreshold: Float {
        let v = UserDefaults.standard.double(forKey: "vadThreshold")
        let rms: Double
        if v >= 0.05 { rms = 0.012 * pow(2.0, (min(v, 1.0) - 0.5) / 0.2) }   // 0.3→0.006, 0.5→0.012, 0.7→0.024
        else if v > 0 { return Float(v) }                                      // 旧版直接存的能量值
        else { rms = 0.012 }
        return Float(rms * rms)
    }
    private var silenceSamplesNeeded: Int {
        let ms = UserDefaults.standard.double(forKey: "silenceMs")
        return Int(max(300, ms > 0 ? ms : 800) / 1000.0 * sampleRate)
    }
    private var minSpeechSamples: Int { Int(sampleRate * 0.15) }
    private var maxBufferSamples: Int { Int(sampleRate * 25) }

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

    func start() async throws {
        // WhisperKit 会显式传 endpoint，HF_ENDPOINT 环境变量不生效 → 镜像必须在这里传。
        // 镜像不通时（比如 hf-mirror 对境外网络只做 308 跳转，Hub 库不认）回退官方源再试一次。
        let official = "https://huggingface.co"
        let preferred = DownloadMirrorManager.shared.selectedURL
        do {
            whisperKit = try await load(endpoint: preferred)
        } catch {
            guard preferred != official else { throw error }
            onError?("镜像 \(preferred) 加载失败（\(error.localizedDescription)），改用官方源重试")
            whisperKit = try await load(endpoint: official)
        }
        // 加载后的第一次推理很慢（CoreML 首次专门化，实测十几秒到几十秒）。
        // 先用 1 秒静音跑一遍，"加载完成"才是真的能用；这期间由 SF 兜底。
        _ = try? await whisperKit?.transcribe(
            audioArray: [Float](repeating: 0, count: Int(sampleRate)),
            decodeOptions: DecodingOptions(task: .transcribe, language: "en"))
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
            lastPartialTime = Date()
        }
    }

    /// 录音结束：等在途的转写跑完，再把缓冲里剩下的最后一句转成 final。
    func flush() async {
        for _ in 0..<200 {   // 最多等 10s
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

    func stop() async {
        isRunning = false
        bufferLock.withLock { audioBuffer = []; speechSampleCount = 0; silenceSampleCount = 0 }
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

    /// 必须在持有 bufferLock 时调用：把整段缓冲取走作为 final 任务。
    /// 取走而不是事后清空 —— 转写要跑 1~2 秒，期间进来的新音频必须留在缓冲里。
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

            // 缓冲里一直没人说话：只保留 0.5s 前导，不送 Whisper
            //（纯静音送进去会幻听出"谢谢观看 / Thank you."之类的字幕）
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

            guard !isTranscribing else { return nil }   // 同一时间只跑一个转写，避免重复 final

            if silenceSampleCount >= silenceNeeded || audioBuffer.count >= maxBufferSamples {
                return takeFinalJobLocked()
            }
            if Date().timeIntervalSince(lastPartialTime) >= 2.0 && audioBuffer.count > Int(sampleRate) {
                isTranscribing = true
                return Job(samples: audioBuffer, startSample: bufferStartSample,
                           endSample: totalSamplesReceived, isPartial: true,
                           language: language, baseMs: max(0, sessionBaseMs))
            }
            return nil
        }

        // 转写放到独立任务里跑，feed 立刻返回，不阻塞后续音频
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

        let lang: String? = job.language.isEmpty ? nil : job.language
        let options = DecodingOptions(
            task: .transcribe,
            language: lang,
            temperature: 0.0,
            temperatureFallbackCount: 1,
            // language 为 nil 时必须显式开 detectLanguage，否则 WhisperKit 默认按英文解码
            detectLanguage: lang == nil,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: false
        )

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
                endMs: job.baseMs + Int64(job.endSample) * 1000 / Int64(sampleRate),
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

    /// Whisper 识别普通话经常吐繁体字（"我們開會"），统一转成简体。
    /// 需要保留繁体的话：defaults write … keepTraditionalChinese -bool true
    static func normalizeChinese(_ text: String, language: String) -> String {
        guard language.hasPrefix("zh") || language.isEmpty,
              !UserDefaults.standard.bool(forKey: "keepTraditionalChinese") else { return text }
        return text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
    }

    /// "[BLANK_AUDIO]"、"(music)"、"（音乐）" 这类整段都是非语音标记的结果不上屏
    private static func isNonSpeechTag(_ text: String) -> Bool {
        guard let f = text.first, let l = text.last else { return true }
        let pairs: [Character: Character] = ["[": "]", "(": ")", "（": "）", "【": "】", "*": "*"]
        return pairs[f] == l && text.count < 40
    }
}
