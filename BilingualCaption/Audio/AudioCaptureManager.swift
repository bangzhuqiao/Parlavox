import AVFoundation
import Foundation
import Combine

@MainActor
final class AudioCaptureManager: ObservableObject {
    @Published var isRecording = false
    @Published var recordingDuration: TimeInterval = 0

    private let engine = AVAudioEngine()
    private var recordingStartDate: Date?
    private var durationTimer: Timer?

    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    // Injected by AppDelegate / scene
    var asrManager: ASREngineManager?
    private let tapBufferSize: AVAudioFrameCount = 4096

    // Audio recorder for session files
    let recorder = AudioFileRecorder()

    var recordingStartMs: Int64 {
        guard let start = recordingStartDate else { return 0 }
        return Int64(start.timeIntervalSince1970 * 1000)
    }

    func requestMicrophonePermission() async -> Bool {
        await withCheckedContinuation { continuation in
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized:
                continuation.resume(returning: true)
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            default:
                continuation.resume(returning: false)
            }
        }
    }

    func startRecording() async throws {
        guard !isRecording else { return }
        guard await requestMicrophonePermission() else {
            throw NSError(domain: "AudioCapture", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Microphone access denied"])
        }

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "AudioCapture", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "没有可用的音频输入设备"])
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw NSError(domain: "AudioCapture", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Cannot create audio converter"])
        }

        // Start session recorder
        _ = recorder.startSession(title: "会议")

        recordingStartDate = Date()
        let startMs = recordingStartMs

        let meetingMode = asrManager?.currentMeetingMode ?? .english
        try await asrManager?.start(recordingStartMs: startMs, meetingMode: meetingMode)

        // 音频经 AsyncStream 交给唯一的消费任务，保证按采集顺序送进识别引擎和录音文件
        //（原来每个 buffer 各起一个 Task，顺序没有保证）
        let (stream, continuation) = AsyncStream<(AVAudioPCMBuffer, Int64)>.makeStream()
        feedContinuation = continuation
        feedTask = Task { @MainActor [weak self] in
            for await (buf, ms) in stream {
                guard let self else { return }
                await self.asrManager?.feedAudio(buffer: buf, absoluteStartMs: ms)
                self.recorder.appendRaw(buffer: buf)
            }
        }

        let targetFormat = self.targetFormat
        inputNode.installTap(onBus: 0, bufferSize: tapBufferSize, format: inputFormat) { buffer, _ in
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            guard let converted = AudioResampler.convert(buffer, using: converter, to: targetFormat) else { return }
            let absoluteStartMs = nowMs - Int64(Double(converted.frameLength) / targetFormat.sampleRate * 1000)
            continuation.yield((converted, absoluteStartMs))
        }

        do {
            try engine.start()
        } catch {
            // 启动失败要完整回滚，否则 tap 残留，下次 installTap 会直接崩溃
            inputNode.removeTap(onBus: 0)
            await finishFeeding()
            await asrManager?.stop()
            recorder.stopSession()
            recordingStartDate = nil
            throw error
        }
        isRecording = true

        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, let start = self.recordingStartDate else { return }
            Task { @MainActor in
                self.recordingDuration = Date().timeIntervalSince(start)
            }
        }
    }

    private var feedContinuation: AsyncStream<(AVAudioPCMBuffer, Int64)>.Continuation?
    private var feedTask: Task<Void, Never>?

    /// 关闭音频流并等已采集的 buffer 全部送完
    private func finishFeeding() async {
        feedContinuation?.finish()
        feedContinuation = nil
        await feedTask?.value
        feedTask = nil
    }

    func stopRecording() async {
        guard isRecording, !isStopping else { return }
        isStopping = true
        defer { isStopping = false }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        durationTimer?.invalidate()
        durationTimer = nil
        await finishFeeding()
        await asrManager?.stop()
        isRecording = false
        recordingStartDate = nil

        // Stop recorder
        recorder.stopSession()

        // Trigger pyannote diarization on the saved audio if available
        if PyannoteService.shared.isReady,
           let audioPath = recorder.sessionAudioURL()?.path {
            PyannoteService.shared.diarize(audioPath: audioPath, numSpeakers: 3)
        }
    }
    private var isStopping = false
}

/// 输入格式 → 16kHz 单声道 Float32
enum AudioResampler {
    static func convert(_ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter,
                        to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard buffer.frameLength > 0,
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        // 输入 buffer 只能给转换器一次。原来的写法每次回调都返回同一个 buffer，
        // 重采样器要多少就重复喂多少 → 音频里混进重复片段，识别率明显下降。
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, out.frameLength > 0 else { return nil }
        return out
    }
}
