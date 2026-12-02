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
    private let modelName: String
    private let language: String

    // MARK: - State
    private var whisperKit: WhisperKit?
    private(set) var isRunning = false

    // MARK: - Audio buffer (Float32, 16 kHz mono)
    // NSLock guards all audioBuffer / sample-counter mutations.
    // Multiple Task{}s from AudioCaptureManager tap can call feed() concurrently;
    // Array.append is NOT thread-safe — data race → EXC_BREAKPOINT/malloc fault.
    private let bufferLock = NSLock()
    private var audioBuffer: [Float] = []
    private let sampleRate: Double = 16_000

    // P1-1: Frame-driven timestamps
    private var totalSamplesReceived: Int = 0
    private var bufferStartSample: Int = 0

    // P1-7: VAD — reads from UserDefaults (settings sliders)
    private var silenceSampleCount = 0
    private var silenceEnergyThreshold: Float {
        let v = UserDefaults.standard.float(forKey: "vadThreshold")
        return v > 0 ? v : 0.0005
    }
    private var silenceSamplesNeeded: Int {
        let ms = UserDefaults.standard.double(forKey: "silenceMs")
        return Int(max(300, ms > 0 ? ms : 800) / 1000.0 * sampleRate)
    }

    // P1-2: Partial — sliding window, skip-if-running
    private var lastPartialTime: Date = Date()
    private var isTranscribing = false
    private let partialWindowSec: Double = 8.0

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
        let config = WhisperKitConfig(
            model: modelName,
            verbose: false,
            logLevel: .error,
            download: true
        )
        whisperKit = try await WhisperKit(config)
        isRunning = true
        beginSession()
    }

    /// Reset session state when reusing a prewarmed instance.
    /// Clears residual audio from previous recording and resets frame counters.
    func beginSession() {
        bufferLock.withLock {
            audioBuffer = []
            totalSamplesReceived = 0
            bufferStartSample = 0
            silenceSampleCount = 0
            isTranscribing = false
        }
        lastPartialTime = Date()
    }

    func stop() async {
        isRunning = false
        let shouldFlush = bufferLock.withLock {
            audioBuffer.count > Int(sampleRate * 0.3)
        }
        if shouldFlush {
            await runTranscription(isPartial: false)
        }
        bufferLock.withLock { audioBuffer = [] }
    }

    /// 停止录音前调用：把 buffer 中尚未触发静音切断的尾部语音转写为 final。
    /// 不清 isRunning（实例保持热备）；由 ASREngineManager.stop() 在创建笔记前调用，
    /// 否则录音结尾（未达静音阈值的最后一段话）会被直接丢弃。
    func flushFinal() async {
        guard isRunning else { return }
        let flushedEnd = await runTranscription(isPartial: false)
        bufferLock.withLock {
            audioBuffer = []
            if let flushedEnd { bufferStartSample = flushedEnd }
            silenceSampleCount = 0
            isTranscribing = false
        }
        lastPartialTime = Date()
    }

    func transcribeAudio(_ samples: [Float], language: String = "") async throws -> String {
        guard let wk = whisperKit else {
            throw NSError(domain: "WhisperKit", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "WhisperKit 未加载"])
        }
        let lang: String? = language.isEmpty ? nil : language
        let options = DecodingOptions(task: .transcribe, language: lang, temperatureFallbackCount: 1)
        let results = try await wk.transcribe(audioArray: samples, decodeOptions: options)
        return results.map { $0.text }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Audio feed

    func feed(audioBuffer buf: AVAudioPCMBuffer, absoluteStartMs: Int64) async {
        guard isRunning, let channelData = buf.floatChannelData?[0] else { return }
        let samples = Array(UnsafeBufferPointer(start: channelData, count: Int(buf.frameLength)))

        // All buffer mutations + condition checks under lock to prevent data races
        struct Decision { var runPartial = false; var runFinal = false }
        let decision: Decision = bufferLock.withLock {
            audioBuffer.append(contentsOf: samples)
            totalSamplesReceived += samples.count

            let energy = samples.map { $0 * $0 }.reduce(0, +) / Float(max(samples.count, 1))
            if energy < silenceEnergyThreshold { silenceSampleCount += samples.count }
            else { silenceSampleCount = 0 }

            var d = Decision()
            d.runFinal = (silenceSampleCount >= silenceSamplesNeeded
                          || Double(audioBuffer.count) / sampleRate >= 25)
                         && audioBuffer.count > Int(sampleRate * 0.3)
            d.runPartial = !isTranscribing
                           && Date().timeIntervalSince(lastPartialTime) >= 2.0
                           && audioBuffer.count > Int(sampleRate * 1.0)
                           && !d.runFinal
            if d.runPartial || d.runFinal { isTranscribing = true }
            return d
        }

        if decision.runFinal {
            let flushedEnd = await runTranscription(isPartial: false)
            bufferLock.withLock {
                if let flushedEnd {
                    // 只移除已转写的前缀，保留转写期间新进入的样本（防丢音）
                    let flushedCount = flushedEnd - bufferStartSample
                    if flushedCount >= audioBuffer.count {
                        audioBuffer = []
                    } else if flushedCount > 0 {
                        audioBuffer = Array(audioBuffer.suffix(audioBuffer.count - flushedCount))
                    }
                    bufferStartSample = max(bufferStartSample, flushedEnd)
                } else {
                    audioBuffer = []
                }
                silenceSampleCount = 0
                isTranscribing = false
            }
            lastPartialTime = Date()
        } else if decision.runPartial {
            await runTranscription(isPartial: true)
            bufferLock.withLock { isTranscribing = false }
            lastPartialTime = Date()
        }
    }

    // MARK: - Transcription

    /// 转写 buffer（final=全部，partial=最近滑动窗口）。
    /// 返回已转写样本的终点（累计帧号），供调用方精确移除已转写前缀，防止
    /// 转写期间新进入的音频被一并清空；snapshot 为空时返回 nil。
    @discardableResult
    private func runTranscription(isPartial: Bool) async -> Int? {
        // Snapshot buffer under lock — transcription itself runs without holding lock
        let snapshot: ([Float], Int, Int)? = bufferLock.withLock {
            guard !audioBuffer.isEmpty else { return nil }
            if isPartial {
                let windowCount = min(audioBuffer.count, Int(sampleRate * partialWindowSec))
                return (Array(audioBuffer.suffix(windowCount)),
                        totalSamplesReceived - windowCount,
                        totalSamplesReceived)
            } else {
                return (audioBuffer, bufferStartSample, totalSamplesReceived)
            }
        }
        guard let (samples, segmentStartSample, currentTotal) = snapshot,
              let wk = whisperKit else { return nil }

        let options = DecodingOptions(
            task: .transcribe,
            language: language.isEmpty ? nil : language,
            temperature: 0.0,
            temperatureFallbackCount: 1,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: false,
            chunkingStrategy: samples.count > Int(sampleRate * 30) ? .vad : nil
        )

        do {
            let results = try await wk.transcribe(audioArray: samples, decodeOptions: options)
            let text = results.compactMap { $0.text }.joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // 无文本也返回终点：这段音频已处理（多为纯静音/噪声），调用方照常移除前缀
            guard !text.isEmpty else { return currentTotal }

            // P1-1: Frame-driven timestamps
            let startMs = Int64(segmentStartSample) * 1000 / Int64(sampleRate)
            let endMs   = Int64(currentTotal) * 1000 / Int64(sampleRate)

            let asr = ASRResult(
                text: text,
                startMs: startMs,
                endMs: endMs,
                isPartial: isPartial,
                confidence: results.first?.segments.first.map { Float($0.avgLogprob) },
                detectedLanguage: results.first?.language ?? language,
                engine: engineName,
                channel: channel
            )
            resultHandler?(asr)
            return currentTotal
        } catch {
            onError?("WhisperKit error: \(error.localizedDescription)")
            // 转写失败同样返回终点，避免失败段无限滞留导致 buffer 膨胀
            return currentTotal
        }
    }
}
