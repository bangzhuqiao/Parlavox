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
    private let language: String          // "en", "zh", etc.  nil = auto-detect
    private let recordingStartMs: Int64

    // MARK: - State
    private var whisperKit: WhisperKit?
    private(set) var isRunning = false

    // MARK: - Audio buffer (Float32, 16 kHz mono)
    private var audioBuffer: [Float] = []
    private let sampleRate: Double = 16_000
    // VAD: silence detection
    private var silenceFrameCount = 0
    private let silenceEnergyThreshold: Float = 0.0005
    // ~800 ms of 100-frame chunks (each chunk ≈ 32 ms at 16 kHz / 512 frames)
    private let silenceChunksNeeded = 25
    // Partial preview: run Whisper on the accumulated buffer every 2 s
    private var lastPartialTime: Date = Date()

    init(
        modelName: String = "openai_whisper-large-v3_turbo",
        language: String = "en",
        channel: ChannelType = .local,
        recordingStartMs: Int64 = 0
    ) {
        self.modelName = modelName
        self.language = language
        self.channel = channel
        self.recordingStartMs = recordingStartMs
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
            download: true          // download model if not cached
        )
        whisperKit = try await WhisperKit(config)
        isRunning = true
        audioBuffer = []
        silenceFrameCount = 0
        lastPartialTime = Date()
    }

    func stop() async {
        isRunning = false
        // Flush remaining buffer as final
        if audioBuffer.count > Int(sampleRate * 0.3) {
            await runTranscription(isPartial: false)
        }
        audioBuffer = []
    }

    /// Transcribe a raw Float32 16kHz mono audio array directly (for file transcription).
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
        audioBuffer.append(contentsOf: samples)

        // Energy-based silence detection (per incoming chunk)
        let energy = samples.map { $0 * $0 }.reduce(0, +) / Float(max(samples.count, 1))
        if energy < silenceEnergyThreshold {
            silenceFrameCount += 1
        } else {
            silenceFrameCount = 0
        }

        let bufferDurationSec = Double(audioBuffer.count) / sampleRate
        let isSilent = silenceFrameCount >= silenceChunksNeeded
        let isBufferFull = bufferDurationSec >= 25

        // Partial preview every 2 s
        if Date().timeIntervalSince(lastPartialTime) >= 2.0,
           audioBuffer.count > Int(sampleRate * 1.0) {
            await runTranscription(isPartial: true)
            lastPartialTime = Date()
        }

        // Final: flush on silence or buffer overflow
        if (isSilent || isBufferFull), audioBuffer.count > Int(sampleRate * 0.3) {
            await runTranscription(isPartial: false)
            audioBuffer = []
            silenceFrameCount = 0
            lastPartialTime = Date()
        }
    }

    // MARK: - Transcription

    private func runTranscription(isPartial: Bool) async {
        guard let wk = whisperKit, !audioBuffer.isEmpty else { return }
        let samples = audioBuffer   // snapshot; partial keeps the buffer alive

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
            let text = results
                .compactMap { $0.text }
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }

            let nowRelMs = Int64(Date().timeIntervalSince1970 * 1000) - recordingStartMs
            let durationMs = Int64(Double(samples.count) / sampleRate * 1000)
            let asr = ASRResult(
                text: text,
                startMs: max(0, nowRelMs - durationMs),
                endMs: max(0, nowRelMs),
                isPartial: isPartial,
                confidence: results.first?.segments.first.map { Float($0.avgLogprob) },
                detectedLanguage: results.first?.language ?? language,
                engine: engineName,
                channel: channel
            )
            resultHandler?(asr)
        } catch {
            onError?("WhisperKit error: \(error.localizedDescription)")
        }
    }
}
