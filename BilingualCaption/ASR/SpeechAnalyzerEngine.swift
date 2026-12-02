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

    // VAD params — read from UserDefaults so Settings sliders take effect immediately
    private var maxSpeechSec: Double { let v = UserDefaults.standard.double(forKey: "maxSpeechSec"); return v > 0 ? v : 30 }
    private var restartWorkItem: DispatchWorkItem?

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
                self.startNewTask(with: rec)
                cont.resume()
            }
        }

        scheduleReset()
    }

    // 必须在主线程调用
    private func startNewTask(with rec: SFSpeechRecognizer) {
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(macOS 11.0, *) { request.addsPunctuation = true }
        request.contextualStrings = DictionaryManager.shared.allWords
        recognitionRequest = request
        taskStartDate = Date()

        let handler = resultHandler
        let ch = channel
        let startMs = recordingStartMs
        let locale = self.locale
        weak var weakSelf = self

        // P1-1: Track utterance start for monotonic timestamps
        var utteranceStartMs: Int64 = -1

        recognitionTask = rec.recognitionTask(with: request) { result, error in
            if let result {
                let nowRelMs = Int64(Date().timeIntervalSince1970 * 1000) - startMs
                // First text in this utterance — pin the start time
                if utteranceStartMs < 0 { utteranceStartMs = nowRelMs }
                let asr = ASRResult(
                    text: result.bestTranscription.formattedString,
                    startMs: utteranceStartMs,
                    endMs: nowRelMs,
                    isPartial: !result.isFinal,
                    confidence: nil,
                    detectedLanguage: locale.identifier,
                    engine: "SFSpeechRecognizer[\(locale.identifier)]",
                    channel: ch
                )
                handler?(asr)

                if result.isFinal {
                    utteranceStartMs = -1  // reset for next utterance
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        guard let self = weakSelf, self.isRunning,
                              let rec = self.recognizer, rec.isAvailable else { return }
                        self.startNewTask(with: rec)
                    }
                }
            } else if let error {
                let code = (error as NSError).code
                weakSelf?.onError?("SFSpeech error \(code): \(error.localizedDescription)")
                guard code != 203 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    guard let self = weakSelf, self.isRunning,
                          let rec = self.recognizer, rec.isAvailable else { return }
                    self.startNewTask(with: rec)
                }
            }
        }
    }

    private func scheduleReset() {
        restartWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning,
                  let rec = self.recognizer, rec.isAvailable else { return }
            self.startNewTask(with: rec)
            self.scheduleReset()
        }
        restartWorkItem = item
        let resetInterval = max(10, maxSpeechSec - 10)
        DispatchQueue.main.asyncAfter(deadline: .now() + resetInterval, execute: item)
    }

    func stop() async {
        isRunning = false
        restartWorkItem?.cancel()
        // P1-8: Wait 600ms after endAudio before cancelling — allows final result to arrive
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { [weak self] in
                self?.recognitionRequest?.endAudio()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    self?.recognitionTask?.cancel()
                    self?.recognitionTask = nil
                    self?.recognitionRequest = nil
                    cont.resume()
                }
            }
        }
    }

    func feed(audioBuffer: AVAudioPCMBuffer, absoluteStartMs: Int64) async {
        guard isRunning else { return }

        if Date().timeIntervalSince(taskStartDate) > maxSpeechSec,
           let rec = recognizer, rec.isAvailable {
            taskStartDate = Date()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRunning else { return }
                // 先取消定时 reset，防止 feed 触发的 startNewTask 与定时器竞争产生重叠任务
                self.restartWorkItem?.cancel()
                self.startNewTask(with: rec)
                self.scheduleReset()
            }
            return
        }

        recognitionRequest?.append(audioBuffer)
    }
}
