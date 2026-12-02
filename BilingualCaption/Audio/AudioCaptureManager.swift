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

    let asrManager: ASREngineManager
    private let tapBufferSize: AVAudioFrameCount = 4096

    init(asrManager: ASREngineManager) {
        self.asrManager = asrManager
    }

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

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw NSError(domain: "AudioCapture", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Cannot create audio converter"])
        }

        // Start session recorder
        _ = recorder.startSession(title: "会议")

        recordingStartDate = Date()
        let startMs = recordingStartMs

        let meetingMode = asrManager.currentMeetingMode
        try await asrManager.start(recordingStartMs: startMs, meetingMode: meetingMode)

        inputNode.installTap(onBus: 0, bufferSize: tapBufferSize, format: inputFormat) { [weak self] buffer, time in
            guard let self else { return }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

            // Convert to 16kHz Float32
            let frameCount = AVAudioFrameCount(
                Double(buffer.frameLength) * self.targetFormat.sampleRate / inputFormat.sampleRate
            )
            guard frameCount > 0,
                  let converted = AVAudioPCMBuffer(pcmFormat: self.targetFormat, frameCapacity: frameCount) else { return }

            var error: NSError?
            converter.convert(to: converted, error: &error) { _, outStatus in
                outStatus.pointee = .haveData
                return buffer
            }
            if error == nil, converted.frameLength > 0 {
                let absoluteStartMs = nowMs - Int64(Double(converted.frameLength) / self.targetFormat.sampleRate * 1000)

                // Feed to ASR
                Task { @MainActor in
                    await self.asrManager.feedAudio(buffer: converted, absoluteStartMs: absoluteStartMs)
                }

                // Record denoised audio
                Task { @MainActor in
                    self.recorder.appendRaw(buffer: converted)
                }
            }
        }

        try engine.start()
        isRecording = true

        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, let start = self.recordingStartDate else { return }
            Task { @MainActor in
                self.recordingDuration = Date().timeIntervalSince(start)
            }
        }
    }

    func stopRecording() async {
        guard isRecording else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        await asrManager.stop()
        durationTimer?.invalidate()
        durationTimer = nil
        isRecording = false
        recordingStartDate = nil

        // Stop recorder
        recorder.stopSession()

        // Trigger pyannote diarization on the saved audio if available
        if PyannoteService.shared.isReady,
           let audioPath = recorder.sessionAudioURL()?.path {
            // 先注册期望路径（防旧会话结果写入新会话），再触发 diarize
            // numSpeakers: nil = 由 pyannote 自动检测人数，不再硬编码 3 人
            asrManager.expectDiarization(for: audioPath)
            PyannoteService.shared.diarize(audioPath: audioPath, numSpeakers: nil)
        }
    }
}
