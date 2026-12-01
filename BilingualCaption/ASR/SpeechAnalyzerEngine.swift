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
    private var silenceThresholdMs: Double { let v = UserDefaults.standard.double(forKey: "silenceMs"); return v > 0 ? v : 800 }
    private var restartWorkItem: DispatchWorkItem?

    // contextualStrings now sourced from DictionaryManager.shared.allWords at task start

    init(locale: Locale = Locale(identifier: "en-US"),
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
        // 授权（可在任意线程）
        let authorized = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
        guard authorized else {
            throw NSError(domain: "ASR", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "语音识别未授权"])
        }

        // SFSpeechRecognizer 和 SFSpeechRecognitionTask 必须在主线程创建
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

        // 44 秒后主动重置（60 秒硬限制前切换）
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

        recognitionTask = rec.recognitionTask(with: request) { result, error in
            if let result {
                let nowRelMs = Int64(Date().timeIntervalSince1970 * 1000) - startMs
                let asr = ASRResult(
                    text: result.bestTranscription.formattedString,
                    startMs: max(0, nowRelMs - 800),
                    endMs: max(0, nowRelMs),
                    isPartial: !result.isFinal,
                    confidence: nil,
                    detectedLanguage: locale.identifier,
                    engine: "SFSpeechRecognizer[\(locale.identifier)]",
                    channel: ch
                )
                handler?(asr)

                if result.isFinal {
                    // 静音后自然结束，立即重启
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        guard let self = weakSelf, self.isRunning,
                              let rec = self.recognizer, rec.isAvailable else { return }
                        self.startNewTask(with: rec)
                    }
                }
            } else if let error {
                let code = (error as NSError).code
                weakSelf?.onError?("SFSpeech error \(code): \(error.localizedDescription)")
                // 超时或其他错误重启（203 = 自然结束由 isFinal 处理，不重复重启）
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
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { [weak self] in
                self?.recognitionRequest?.endAudio()
                self?.recognitionTask?.cancel()
                self?.recognitionTask = nil
                self?.recognitionRequest = nil
                cont.resume()
            }
        }
    }

    func feed(audioBuffer: AVAudioPCMBuffer, absoluteStartMs: Int64) async {
        guard isRunning else { return }

        // 主动重置：距上次 startNewTask 超过 maxSpeechSec，提前切换
        // 立即更新 taskStartDate 防止后续帧重复触发（Bug #3 修复）
        if Date().timeIntervalSince(taskStartDate) > maxSpeechSec,
           let rec = recognizer, rec.isAvailable {
            taskStartDate = Date()  // 立即重置，防止后续帧在 async 执行前再次触发
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRunning else { return }
                self.startNewTask(with: rec)
                self.scheduleReset()
            }
            return
        }

        recognitionRequest?.append(audioBuffer)
    }
}
