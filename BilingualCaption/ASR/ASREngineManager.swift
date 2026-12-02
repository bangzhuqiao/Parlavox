import Foundation
import AVFoundation
import Combine

// MARK: - Meeting Mode（3 固定场景）

enum MeetingMode: String, CaseIterable, Identifiable {
    case chinese   = "chinese"    // 中文会议
    case bilingual = "bilingual"  // 中英会议
    case english   = "english"    // 英文会议

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .chinese:   return "中文会议"
        case .bilingual: return "中英会议"
        case .english:   return "英文会议"
        }
    }

    var icon: String {
        switch self {
        case .chinese:   return "text.bubble"
        case .bilingual: return "text.bubble.2"
        case .english:   return "globe"
        }
    }

    var asrLanguage: String {
        switch self {
        case .chinese:   return "zh"
        case .bilingual: return ""   // per-segment auto-detect
        case .english:   return "en"
        }
    }

    var sfLocale: String {
        switch self {
        case .chinese:   return "zh-CN"
        case .bilingual: return "zh-CN"
        case .english:   return "en-US"
        }
    }

    // 中文会议不翻译；中英/英文会议都需要双语字幕
    var needsTranslation: Bool { self != .chinese }
}

// MARK: - ASREngineManager（薄调度器）

@MainActor
final class ASREngineManager: ObservableObject {

    // MARK: - Published State（UI 绑定层）

    @Published var segments: [TranscriptSegment] = []
    @Published var currentMeetingMode: MeetingMode = .english
    @Published var currentSpeaker: String = "Speaker A"
    @Published var whisperLoaded = false
    @Published var debugLog: [String] = []

    // MARK: - Internal State

    private var isRecording = false
    private var recordingStartMs: Int64 = 0
    private var expectedDiarizationPath: String?
    private var lastRecordingNoteId: UUID?

    // MARK: - Sub-services

    private let speakerTracker = SpeakerTracker()
    private let translationCoordinator = TranslationCoordinator()

    // MARK: - Engines

    private var sfEngine: SpeechAnalyzerEngine?
    private var whisperEngine: WhisperKitEngine?
    private var partialEngine: (any ASREngine)?

    static var isWhisperActive: Bool = false

    // MARK: - Init

    init() {
        speakerTracker.onSpeakerChanged = { [weak self] name in
            self?.currentSpeaker = name
        }
    }

    // MARK: - Logging

    private func log(_ msg: String) {
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        debugLog.append("[\(time)] \(msg)")
        if debugLog.count > 50 { debugLog.removeFirst() }
        print("🔍 ASR:", msg)
    }

    // MARK: - Engine Factories

    private func makeSFEngine(meetingMode: MeetingMode) -> SpeechAnalyzerEngine {
        log("创建 partial 引擎: SFSpeechRecognizer[\(meetingMode.sfLocale)]")
        let engine = SpeechAnalyzerEngine(
            locale: Locale(identifier: meetingMode.sfLocale),
            channel: .local,
            recordingStartMs: recordingStartMs
        )
        engine.setResultHandler { [weak self] result in
            Task { @MainActor in
                if result.isPartial {
                    self?.log("partial: '\(result.text.prefix(20))'")
                    await self?.handleASRResult(result, isPartial: true)
                } else if !(self?.whisperLoaded ?? false) {
                    self?.log("final(SF备用): '\(result.text.prefix(30))'")
                    await self?.handleASRResult(result, isPartial: false)
                }
            }
        }
        engine.onError = { [weak self] err in
            Task { @MainActor in self?.log("SF引擎错误: \(err)") }
        }
        return engine
    }

    private func makeWhisperEngine(meetingMode: MeetingMode) -> WhisperKitEngine {
        let lang = meetingMode.asrLanguage
        let modelId = UserDefaults.standard.string(forKey: "whisperModelId")
            ?? "openai_whisper-large-v3_turbo"
        log("创建 final 引擎: WhisperKit[\(lang.isEmpty ? "auto" : lang)], model=\(modelId)")
        let engine = WhisperKitEngine(modelName: modelId, language: lang, channel: .local)
        engine.setResultHandler { [weak self] result in
            Task { @MainActor in
                self?.log("WK[\(result.isPartial ? "P" : "F")]: '\(result.text.prefix(20))'")
                await self?.handleASRResult(result, isPartial: result.isPartial)
            }
        }
        engine.onError = { [weak self] err in
            Task { @MainActor in self?.log("WhisperKit错误: \(err)") }
        }
        return engine
    }

    // MARK: - Lifecycle

    func start(recordingStartMs: Int64, meetingMode: MeetingMode) async throws {
        currentMeetingMode = meetingMode
        self.recordingStartMs = recordingStartMs
        isRecording = true
        segments = []
        expectedDiarizationPath = nil
        lastRecordingNoteId = nil
        debugLog = []
        speakerTracker.reset()
        currentSpeaker = "Speaker A"

        log("开始录制，模式: \(meetingMode.displayName)，翻译: \(meetingMode.needsTranslation ? "开" : "关")")

        // SF：每次录音重建（locale 随模式变化）
        let sf = makeSFEngine(meetingMode: meetingMode)
        sfEngine = sf
        partialEngine = sf
        do {
            try await sf.start()
            log("SFSpeechRecognizer[\(meetingMode.sfLocale)] 启动 ✅")
        } catch {
            log("SFSpeechRecognizer 失败: \(error.localizedDescription)")
        }

        // WhisperKit：复用已加载实例，避免 CoreML 重复编译
        if whisperLoaded, let wk = whisperEngine {
            log("WhisperKit 已预热，直接使用 ✅")
            wk.beginSession()
            wk.setResultHandler { [weak self] result in
                Task { @MainActor in
                    self?.log("WK[\(result.isPartial ? "P" : "F")]: '\(result.text.prefix(20))'")
                    await self?.handleASRResult(result, isPartial: result.isPartial)
                }
            }
        } else {
            Task {
                do {
                    let wk = self.makeWhisperEngine(meetingMode: meetingMode)
                    self.whisperEngine = wk
                    self.log("WhisperKit 首次加载中（CoreML 编译约 30-60s，只需一次）")
                    try await wk.start()
                    self.whisperLoaded = true
                    ASREngineManager.isWhisperActive = true
                    self.log("WhisperKit ✅ 加载完成")
                } catch {
                    self.log("WhisperKit 加载失败: \(error.localizedDescription)，SF 兜底")
                }
            }
        }

        // 翻译可用性检查（异步，不阻塞录音启动）
        if meetingMode.needsTranslation {
            Task {
                let ok = await translationCoordinator.prepare(for: meetingMode)
                self.log("Ollama \(ok ? "✅ 可用" : "❌ 不可用，将无译文")")
            }
        } else {
            translationCoordinator.disable()
            log("中文会议：翻译已关闭")
        }

        // pyannote 回调（路径校验守护旧会话污染）
        PyannoteService.shared.onDiarizationResult = { [weak self] audioPath, speakers in
            Task { @MainActor in
                guard let self, self.expectedDiarizationPath == audioPath else {
                    self?.log("pyannote 结果路径不匹配，已丢弃（旧会话结果）")
                    return
                }
                self.applyDiarizationResult(speakers)
            }
        }
    }

    func stop() async {
        isRecording = false
        log("停止录制")

        // flush Whisper buffer 中尚未触发静音切断的尾部语音
        await whisperEngine?.flushFinal()

        // 自动创建笔记（优先 final；录音过短时 partial 兜底）
        let finalSegs   = segments.filter { $0.type == .final   && !$0.originalText.isEmpty }
        let partialSegs = segments.filter { $0.type == .partial && !$0.originalText.isEmpty }
        let segsToSave  = finalSegs.isEmpty ? partialSegs : finalSegs
        log("停止时 final=\(finalSegs.count) partial=\(partialSegs.count)")
        if !segsToSave.isEmpty {
            let dur = max(0, Int((Int64(Date().timeIntervalSince1970 * 1000) - recordingStartMs) / 1000))
            let note = NotesManager.shared.createNoteFromRecording(
                segments: segsToSave,
                durationSeconds: dur,
                languageMode: currentMeetingMode.displayName
            )
            lastRecordingNoteId = note.id
            let quality = finalSegs.isEmpty ? "（partial 兜底）" : ""
            log("笔记已保存: \"\(note.title)\"\(quality)")
        } else {
            log("⚠️ 无段落，不创建笔记（录音太短或麦克风无声）")
        }

        await partialEngine?.stop()
        partialEngine = nil
        sfEngine = nil
        speakerTracker.reset()
        log("录音已停止，WhisperKit 保持热备")
    }

    // MARK: - Audio Feed

    func feedAudio(buffer: AVAudioPCMBuffer, absoluteStartMs: Int64) async {
        await partialEngine?.feed(audioBuffer: buffer, absoluteStartMs: absoluteStartMs)
        if whisperLoaded {
            await whisperEngine?.feed(audioBuffer: buffer, absoluteStartMs: absoluteStartMs)
        }
    }

    // MARK: - Result Handling（核心路由，逻辑已下沉到子服务）

    private func handleASRResult(_ result: ASRResult, isPartial: Bool) async {
        guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)

        if isPartial {
            speakerTracker.handlePartial(result: result, in: &segments)
        } else {
            let segId = speakerTracker.handleFinal(result: result, in: &segments)
            translationCoordinator.dispatch(
                text: text,
                detectedLang: result.detectedLanguage,
                segmentId: segId
            ) { [weak self] id, cleaned, translated in
                guard let self, let idx = self.segments.firstIndex(where: { $0.id == id }) else { return }
                if let cleaned    { self.segments[idx].originalText  = cleaned }
                if let translated { self.segments[idx].translatedText = translated }
            }
        }
    }

    // MARK: - Diarization

    func expectDiarization(for path: String) { expectedDiarizationPath = path }

    func applyDiarizationResult(_ speakers: [SpeakerTurn]) {
        speakerTracker.applyDiarization(speakers: speakers, in: &segments)
        log("pyannote 完成，识别到 \(Set(speakers.map(\.label)).count) 个说话人")
        if let noteId = lastRecordingNoteId {
            NotesManager.shared.refreshNoteSpeakers(noteId: noteId, segments: segments)
            log("笔记说话人标签已回填")
        }
    }

    // MARK: - Public API

    func nextSpeaker() {
        speakerTracker.advance()
        log("手动换人 → \(speakerTracker.currentSpeaker)")
    }

    func updateTranslation(segmentId: UUID, text: String) {
        if let idx = segments.firstIndex(where: { $0.id == segmentId }) {
            segments[idx].translatedText = text
        }
    }

    func transcribeFileChunk(_ samples: [Float], language: String) async throws -> String? {
        guard whisperLoaded else { return nil }
        return try await whisperEngine?.transcribeAudio(samples, language: language)
    }

    func preloadWhisper() async {
        guard !whisperLoaded else { return }
        log("开始预热 WhisperKit")
        let wk = makeWhisperEngine(meetingMode: currentMeetingMode)
        whisperEngine = wk
        do {
            try await wk.start()
            whisperLoaded = true
            ASREngineManager.isWhisperActive = true
            log("WhisperKit 预热完成 ✅")
        } catch {
            log("WhisperKit 预热失败: \(error.localizedDescription)")
        }
    }
}
