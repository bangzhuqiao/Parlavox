// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import AVFoundation
import Foundation
import Combine
import CoreAudio

@MainActor
final class AudioCaptureManager: ObservableObject {
    @Published var isRecording = false
    @Published var recordingDuration: TimeInterval = 0
    // C-3: 录音开始时快照当前输入设备名（macOS CoreAudio API，拔插后下次录音生效）
    @Published private(set) var currentInputDeviceName: String = "未知"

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
    private var isStopping = false

    init(asrManager: ASREngineManager) {
        self.asrManager = asrManager
    }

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

    func startRecording(customer: Customer? = nil) async throws {
        guard !isRecording else { return }
        // Step 1 修复四：在任何 AVAudioEngine 访问前做权限预检，avoided TCC SIGABRT
        // TCC 残余风险已在 svValidateMicStatus 注释中声明（build 后需 Tabby 冒烟验证）
        try svValidateMicStatus(AVCaptureDevice.authorizationStatus(for: .audio))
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

        currentInputDeviceName = Self.defaultInputDeviceName()  // C-3 快照
        _ = recorder.startSession(title: "会议")
        recordingStartDate = Date()
        let startMs = recordingStartMs
        let preset = asrManager.currentPreset
        try await asrManager.start(recordingStartMs: startMs, preset: preset, customer: customer)

        // 音频经 AsyncStream 交给唯一的消费任务，保证按采集顺序送进识别引擎和录音文件
        // 原来每个 buffer 各起一个 Task，顺序没有保证，重采样后的 buffer 可能乱序到达
        let (stream, continuation) = AsyncStream<(AVAudioPCMBuffer, Int64)>.makeStream()
        feedContinuation = continuation
        feedTask = Task { @MainActor [weak self] in
            for await (buf, ms) in stream {
                guard let self else { return }
                await self.asrManager.feedAudio(buffer: buf, absoluteStartMs: ms)
                self.recorder.appendRaw(buffer: buf)
            }
        }

        let targetFmt = self.targetFormat
        inputNode.installTap(onBus: 0, bufferSize: tapBufferSize, format: inputFormat) { buffer, _ in
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            guard let converted = AudioResampler.convert(buffer, using: converter, to: targetFmt) else { return }
            let absoluteStartMs = nowMs - Int64(Double(converted.frameLength) / targetFmt.sampleRate * 1000)
            continuation.yield((converted, absoluteStartMs))
        }

        do {
            try engine.start()
        } catch {
            // 启动失败要完整回滚，否则 tap 残留，下次 installTap 会崩溃
            inputNode.removeTap(onBus: 0)
            await finishFeeding()
            await asrManager.stop()
            recorder.stopSession()
            recordingStartDate = nil
            throw error
        }
        isRecording = true

        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, let start = self.recordingStartDate else { return }
            Task { @MainActor in self.recordingDuration = Date().timeIntervalSince(start) }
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

        // 立即关闭采集、更新 UI——不等 ASR 清理完成
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        durationTimer?.invalidate()
        durationTimer = nil
        isRecording = false        // ← UI 即时更新，录制按钮立刻变回来
        recordingStartDate = nil

        // 丢弃 pending buffer（停录后不再需要），直接进 ASR stop
        // 原来 await feedTask?.value 会等所有 buffer 处理完才放行，
        // buffer 堆积时可能阻塞数秒，UI 一直显示"转写中"
        feedContinuation?.finish()
        feedContinuation = nil
        feedTask?.cancel()
        feedTask = nil

        // ASR 停止（内部等待最后一句落地，然后自动创建笔记）
        await asrManager.stop()
        recorder.stopSession()

        if let audioPath = recorder.sessionAudioURL()?.path {
            // AUD-1: scheduleAudioArchive 是唯一归档入口，含指数退避重试 + 失败非静默。
            // 返回 bundle 路径（成功）或 session 路径兜底（首次失败，重试中），声纹分离两者均可用。
            // ③ 此处替换旧 attachAudioToCurrentMeeting，确认无重复归档调用。
            let diarPath = asrManager.scheduleAudioArchive(from: audioPath)
            // 默认后端必须与 App 入口预热、设置页保持一致（speakerkit）。
            // 之前这里回退 "pyannote"：用户若从未打开设置页，启动预热的是 SpeakerKit，
            // 这里却去查 pyannote.isReady=false → 声纹分离静默不跑，说话人永远是启发式标签
            let backend = UserDefaults.standard.string(forKey: SettingsKey.diarizationBackend.rawValue) ?? "speakerkit"
            if backend == "speakerkit" && SpeakerKitService.shared.isReady {
                asrManager.expectDiarization(for: diarPath)
                SpeakerKitService.shared.diarize(audioPath: diarPath)
            } else if PyannoteService.shared.isReady {
                asrManager.expectDiarization(for: diarPath)
                PyannoteService.shared.diarize(audioPath: diarPath, numSpeakers: nil)
            }
        }
    }

    // C-3: CoreAudio 读默认输入设备名（macOS 专用，非 AVAudioSession）
    // 录音启动时调用一次做快照；拔插后下次录音生效
    private static func defaultInputDeviceName() -> String {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var hwAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &hwAddr, 0, nil, &size, &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else { return "未知设备" }

        var buf = [UInt8](repeating: 0, count: 256)
        var nameSize = UInt32(buf.count)
        var nameAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = buf.withUnsafeMutableBufferPointer { ptr in
            AudioObjectGetPropertyData(deviceID, &nameAddr, 0, nil, &nameSize, ptr.baseAddress!)
        }
        guard status == noErr else { return "未知设备" }
        return String(bytes: buf.prefix(Int(nameSize)).filter { $0 != 0 }, encoding: .utf8) ?? "未知设备"
    }
}

// MARK: - AudioResampler

/// 输入格式 → 16kHz 单声道 Float32。
/// 关键：输入 buffer 只能给转换器一次——旧实现每次回调都返回同一个 buffer，
/// 重采样器要多少就重复喂多少 → 音频里混进重复片段，识别率明显下降。
enum AudioResampler {
    static func convert(_ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter,
                        to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard buffer.frameLength > 0,
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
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
