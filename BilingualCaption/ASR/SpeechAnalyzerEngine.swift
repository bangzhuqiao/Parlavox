// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Speech
import AVFoundation
import Foundation

final class SpeechAnalyzerEngine: NSObject, ASREngine, @unchecked Sendable {
    let engineName: String
    let channel: ChannelType
    var onError: (@Sendable (String) -> Void)?
    private var resultHandler: (@Sendable (ASRResult) -> Void)?

    private let locale: Locale
    private var recognizer: SFSpeechRecognizer?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private let recordingStartMs: Int64
    private(set) var isRunning = false
    private var taskStartDate = Date()

    private var maxSpeechSec: Double { let v = UserDefaults.standard.double(forKey: SettingsKey.maxSpeechSec.rawValue); return v > 0 ? v : 30 }
    private var restartWorkItem: DispatchWorkItem?
    private var finalDeliveredAfterStop = false

    init(locale: Locale = Locale(identifier: "zh-CN"),
         channel: ChannelType = .local,
         recordingStartMs: Int64 = 0) {
        self.locale = locale
        self.channel = channel
        self.recordingStartMs = recordingStartMs
        self.engineName = "SFSpeechRecognizer[\(locale.identifier)]"
        super.init()
    }

    func setResultHandler(_ handler: @escaping @Sendable (ASRResult) -> Void) {
        resultHandler = handler
    }

    func start() async throws {
        let authorized = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
        guard authorized else {
            throw NSError(domain: "ASR", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "语音识别未授权"])
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: NSError(domain: "ASR", code: 2))
                    return
                }
                guard let rec = SFSpeechRecognizer(locale: self.locale), rec.isAvailable else {
                    cont.resume(throwing: NSError(domain: "ASR", code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "识别器不可用: \(self.locale.identifier)"]))
                    return
                }
                self.recognizer = rec
                self.isRunning = true
                self.finalDeliveredAfterStop = false
                self.startNewTask(with: rec)
                self.scheduleReset()
                cont.resume()
            }
        }
    }

    // MARK: - Task 管理（以下都必须在主线程调用）

    /// 每开一个新 task 就 +1。旧 task 的回调（尤其是 cancel 触发的 error 301）一律丢弃。
    /// 原来没有这层保护：定时重启 cancel 旧 task → 旧 task 报错 → 错误处理又重启 →
    /// 新 task 又被 cancel…… 每 0.1s 循环一次，识别器在录音约 20s 后完全停止出字。
    private var generation = 0
    private var lastPartialText = ""
    private var utteranceStartMs: Int64 = -1
    private var idleFinalizeItem: DispatchWorkItem?

    /// true = 由本引擎自己切句（停顿 1.5s 或到达 maxSpeechSec 时把 partial 作为 final 发出）。
    /// WhisperKit 接管 final 后由管理器设为 false，改由 Whisper 的 final 来触发 resetUtterance()。
    var selfSegmentation = true
    var extraContextualWords: [String] = []  // 由 ASREngineManager 在引擎创建后注入

    private func nowRelMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) - recordingStartMs }

    private func emit(text: String, isPartial: Bool) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let now = nowRelMs()
        if utteranceStartMs < 0 { utteranceStartMs = now }
        resultHandler?(ASRResult(
            text: t, startMs: utteranceStartMs, endMs: now, isPartial: isPartial,
            confidence: nil, detectedLanguage: locale.identifier,
            engine: engineName, channel: channel))
    }

    /// 结束当前这句话并开一个新 task。
    /// emitFinal=true 时把已识别的 partial 作为 final 发出；
    /// emitFinal=false 时直接丢弃（Whisper 已经给出了这句的 final）。
    func resetUtterance(emitFinal: Bool = false) {
        guard isRunning, let rec = recognizer, rec.isAvailable else { return }
        if emitFinal { emit(text: lastPartialText, isPartial: false) }
        startNewTask(with: rec)
    }

    private func startNewTask(with rec: SFSpeechRecognizer) {
        generation += 1
        let gen = generation
        idleFinalizeItem?.cancel()
        lastPartialText = ""
        utteranceStartMs = -1

        recognitionRequest?.endAudio()
        recognitionTask?.cancel()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(macOS 11.0, *) { request.addsPunctuation = true }
        // 不强制 on-device：Apple 的 on-device session 有严格内部超时（约 20-60s），
        // 超时后 task 静默死亡，导致长录音中途完全不出字。
        request.contextualStrings = extraContextualWords.isEmpty
            ? DictionaryManager.shared.allWords
            : mergeHotwords(global: DictionaryManager.shared.allWords, customer: extraContextualWords, cap: 100)
        recognitionRequest = request
        taskStartDate = Date()

        recognitionTask = rec.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errCode = (error as NSError?)?.code
            let errDesc = error?.localizedDescription
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }   // 丢弃旧 task 的回调
                if let text {
                    self.restartAttempt = 0   // 收到结果说明识别服务已恢复
                    if isFinal {
                        self.idleFinalizeItem?.cancel()
                        self.emit(text: text.isEmpty ? self.lastPartialText : text, isPartial: false)
                        self.lastPartialText = ""
                        if !self.isRunning { self.finalDeliveredAfterStop = true }
                        if self.isRunning, let rec = self.recognizer {
                            self.scheduleTaskRestart(gen: gen, rec: rec, delay: 0.1)
                        }
                    } else if !text.isEmpty {
                        self.lastPartialText = text
                        self.emit(text: text, isPartial: true)
                        self.scheduleIdleFinalize()
                    }
                } else if let errCode {
                    // 1110 = 没检测到语音，203 = Retry：都是静音时的正常情况，不报错
                    if errCode != 1110 && errCode != 203 {
                        self.onError?("SFSpeech error \(errCode): \(errDesc ?? "")")
                    }
                    guard self.isRunning, let rec = self.recognizer else { return }
                    if self.selfSegmentation { self.emit(text: self.lastPartialText, isPartial: false) }
                    self.lastPartialText = ""
                    self.utteranceStartMs = -1
                    self.scheduleTaskRestart(gen: gen, rec: rec, delay: 0.3)
                }
            }
        }
    }

    private var restartAttempt = 0

    /// 重启识别任务。识别服务暂时不可用（isAvailable=false）时指数退避重试最多 5 次，
    /// 不再静默放弃——静默放弃撞上服务抖动就永久停识别，表现为"录一段时间后不再出字"。
    private func scheduleTaskRestart(gen: Int, rec: SFSpeechRecognizer, delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, gen == self.generation, self.isRunning else { return }
            guard rec.isAvailable else {
                self.restartAttempt += 1
                guard self.restartAttempt <= 5 else {
                    self.onError?("SFSpeechRecognizer 持续不可用，请停止后重新开始录音")
                    return
                }
                let next = min(8.0, 0.5 * pow(2.0, Double(self.restartAttempt)))
                self.scheduleTaskRestart(gen: gen, rec: rec, delay: next)
                return
            }
            self.restartAttempt = 0
            self.startNewTask(with: rec)
        }
    }

    /// 自己切句模式：partial 连续 1.5s 没变化，认为这句说完了
    private func scheduleIdleFinalize() {
        idleFinalizeItem?.cancel()
        guard selfSegmentation else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning, self.selfSegmentation, !self.lastPartialText.isEmpty else { return }
            self.resetUtterance(emitFinal: true)
        }
        idleFinalizeItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    /// 自己切句模式下的兜底：一句话说太久强制切一次（每 5s 检查一次）。
    /// 非 selfSegmentation 模式下每 45s 也强制刷新 task，防止 Apple 内部 session 超时后静默死亡。
    private func scheduleReset() {
        restartWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning, let rec = self.recognizer, rec.isAvailable else { return }
            let taskAge = Date().timeIntervalSince(self.taskStartDate)
            if self.selfSegmentation, taskAge >= self.maxSpeechSec - 0.5 {
                self.resetUtterance(emitFinal: true)
            } else if !self.selfSegmentation, taskAge >= 45 {
                // Whisper 接管期间 SF 不切句，但要定期重建 task 防苹果内部超时
                self.startNewTask(with: rec)
            }
            self.scheduleReset()
        }
        restartWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: item)
    }

    func stop() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRunning else { cont.resume(); return }
                self.isRunning = false
                self.restartWorkItem?.cancel()
                self.idleFinalizeItem?.cancel()
                self.recognitionRequest?.endAudio()
                let gen = self.generation
                // 等 endAudio 之后的 final（最多 0.8s），等不到就用最后 partial 收尾
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    if gen == self.generation {
                        if !self.finalDeliveredAfterStop { self.emit(text: self.lastPartialText, isPartial: false) }
                        self.generation += 1
                    }
                    self.recognitionTask?.cancel()
                    self.recognitionTask = nil
                    self.recognitionRequest = nil
                    cont.resume()
                }
            }
        }
    }

    func feed(audioBuffer: AVAudioPCMBuffer, absoluteStartMs: Int64) async {
        guard isRunning else { return }
        recognitionRequest?.append(audioBuffer)
    }
}
