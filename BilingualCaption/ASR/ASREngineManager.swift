import Foundation
import AVFoundation
import Combine

@MainActor
final class ASREngineManager: ObservableObject {
    @Published var segments: [TranscriptSegment] = []
    @Published var currentLanguageMode: LanguageMode = .auto
    @Published var isDetectingLanguage = false

    // 实时调试日志（显示在 App 内调试面板）
    @Published var debugLog: [String] = []
    private func log(_ msg: String) {
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let entry = "[\(time)] \(msg)"
        debugLog.append(entry)
        if debugLog.count > 50 { debugLog.removeFirst() }
        print("🔍 ASR:", msg)  // 也打到控制台
    }

    // 说话人追踪
    private var currentPartialId: UUID?
    private var lastFinalEndMs: Int64 = 0
    private let speakerNames = ["Speaker A", "Speaker B", "Speaker C", "Speaker D"]
    private var currentSpeakerIndex = 0 {
        didSet { currentSpeaker = speakerNames[currentSpeakerIndex % speakerNames.count] }
    }
    @Published var currentSpeaker: String = "Speaker A"
    private let speakerPauseThresholdMs: Int64 = 2000
    private var speakerIdentificationEnabled: Bool {
        // Default true if never set
        UserDefaults.standard.object(forKey: "speakerIdentification") as? Bool ?? true
    }

    private var partialEngine: (any ASREngine)?
    private var languageDetectionBuffer: [ASRResult] = []
    private var recordingStartMs: Int64 = 0
    @Published private(set) var isRecording = false

    // Ollama translation
    private let translator = OllamaTranslationEngine()
    private var translationEnabled = false

    // MARK: - Engine Setup

    // partial 引擎：SFSpeechRecognizer（实时预览，低延迟）
    private var sfEngine: SpeechAnalyzerEngine?
    // final 引擎：WhisperKit（高精度，VAD 触发批量处理）
    private var whisperEngine: WhisperKitEngine?
    @Published var whisperLoaded = false
    // Static flag so SettingsView can check without @EnvironmentObject
    static var isWhisperActive: Bool = false

    private func makeSFEngine(mode: LanguageMode) -> SpeechAnalyzerEngine {
        let locale: Locale
        switch mode {
        case .chinesePrimary, .bilingual: locale = Locale(identifier: "zh-CN")
        case .auto: locale = Locale(identifier: "zh-CN")  // P1-3: auto 默认 zh-CN，避免中文场景永久卡英文
        default: locale = Locale(identifier: "en-US")
        }
        log("创建 partial 引擎: SFSpeechRecognizer[\(locale.identifier)]")
        let engine = SpeechAnalyzerEngine(locale: locale, channel: .local,
                                          recordingStartMs: recordingStartMs)
        engine.setResultHandler { [weak self] result in
            Task { @MainActor in
                // partial 只用于预览，不触发翻译
                if result.isPartial {
                    self?.log("partial: '\(result.text.prefix(20))'")
                    await self?.handleASRResult(result, isPartial: true)
                }
                // final 由 WhisperKit 覆盖，SFSpeechRecognizer 的 final 作备用
                // （WhisperKit 未加载时才用 SFSpeechRecognizer 的 final）
                else if !(self?.whisperLoaded ?? false) {
                    self?.log("final(SF备用): '\(result.text.prefix(30))'")
                    await self?.handleASRResult(result, isPartial: false)
                }
            }
        }
        engine.onError = { [weak self] error in
            Task { @MainActor in self?.log("SF引擎错误: \(error)") }
        }
        return engine
    }

    private func makeWhisperEngine(mode: LanguageMode) -> WhisperKitEngine {
        let lang: String
        switch mode {
        case .chinesePrimary: lang = "zh"
        case .englishPrimary: lang = "en"
        default: lang = ""  // 空 = 自动检测
        }
        // P1-4: 读取用户在设置页选择的模型，不再硬编码
        let modelId = UserDefaults.standard.string(forKey: "whisperModelId")
            ?? "openai_whisper-large-v3_turbo"
        log("创建 final 引擎: WhisperKit[\(lang.isEmpty ? "auto" : lang)], model=\(modelId)")
        let engine = WhisperKitEngine(
            modelName: modelId,
            language: lang,
            channel: .local
        )
        engine.setResultHandler { [weak self] result in
            Task { @MainActor in
                self?.log("WhisperKit[\(result.isPartial ? "partial" : "final")]: '\(result.text.prefix(30))'")
                await self?.handleASRResult(result, isPartial: result.isPartial)
            }
        }
        engine.onError = { [weak self] error in
            Task { @MainActor in self?.log("WhisperKit错误: \(error)") }
        }
        return engine
    }

    // 保留兼容旧调用（switchLanguageMode 用）
    private func makeEngine(mode: LanguageMode) -> SpeechAnalyzerEngine {
        makeSFEngine(mode: mode)
    }

    func switchLanguageMode(_ mode: LanguageMode) {
        currentLanguageMode = mode
        isDetectingLanguage = (mode == .auto)
        languageDetectionBuffer = []
        log("切换模式: \(mode.rawValue), isRecording=\(isRecording)")
        guard isRecording else { return }
        let oldEngine = partialEngine
        Task {
            await oldEngine?.stop()
        }
        let newEngine = makeEngine(mode: mode)
        partialEngine = newEngine
        Task {
            do {
                try await newEngine.start()
                log("引擎重启成功: \(mode.rawValue)")
            } catch {
                log("引擎重启失败: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Lifecycle

    func start(recordingStartMs: Int64, mode: LanguageMode? = nil) async throws {
        if let mode { currentLanguageMode = mode }
        self.recordingStartMs = recordingStartMs
        self.isRecording = true
        segments = []
        currentPartialId = nil
        lastFinalEndMs = 0
        currentSpeakerIndex = 0
        currentSpeaker = speakerNames[0]
        languageDetectionBuffer = []
        isDetectingLanguage = (currentLanguageMode == .auto)
        debugLog = []

        log("开始录制，模式: \(currentLanguageMode.rawValue)")
        // 注意：不重置 whisperLoaded！保留预热的 WhisperKit 实例，避免每次录音重新编译 CoreML（30s）

        // SFSpeechRecognizer：partial 实时预览（每次重建确保新鲜的 recognition task）
        let sf = makeSFEngine(mode: currentLanguageMode)
        sfEngine = sf
        partialEngine = sf
        do {
            try await sf.start()
            log("SFSpeechRecognizer 启动 ✅（partial 预览）")
        } catch {
            log("SFSpeechRecognizer 失败: \(error.localizedDescription)")
        }

        // WhisperKit：复用已加载的实例，只在未加载时才启动新实例
        if whisperLoaded, let existingWk = whisperEngine {
            log("WhisperKit 已预热，直接使用 ✅（无需重新加载 CoreML）")
            // P1 fix: 清除上次录音残留音频，重置帧计数器，否则时间戳会继续从上次录音累积
            existingWk.beginSession()
            existingWk.setResultHandler { [weak self] result in
                Task { @MainActor in
                    self?.log("WK[\(result.isPartial ? "P" : "F")]: '\(result.text.prefix(20))'")
                    await self?.handleASRResult(result, isPartial: result.isPartial)
                }
            }
        } else {
            // 未加载：后台加载（首次或预热失败）
            Task {
                do {
                    let wk = makeWhisperEngine(mode: currentLanguageMode)
                    self.whisperEngine = wk
                    self.log("WhisperKit 首次加载中（CoreML 编译约 30-60s，只需一次）")
                    try await wk.start()
                    self.whisperLoaded = true
                    ASREngineManager.isWhisperActive = true
                    self.log("WhisperKit ✅ 加载完成")
                } catch {
                    self.log("WhiskerKit 加载失败: \(error.localizedDescription)，SF 兜底")
                }
            }
        }

        // Ollama 翻译检测
        Task {
            let available = await translator.checkAvailability()
            await MainActor.run {
                self.translationEnabled = available
                self.log("Ollama \(available ? "✅ 可用 (qwen3.5:9b)" : "❌ 不可用，翻译已禁用")")
            }
        }

        // pyannote 注册回调（启动由外部调用 PyannoteService.shared.start()）
        PyannoteService.shared.onDiarizationResult = { [weak self] audioPath, speakers in
            Task { @MainActor in
                self?.applyDiarizationResult(speakers)
            }
        }
    }

    func stop() async {
        isRecording = false
        log("停止录制")

        // 录音结束自动创建笔记
        // 优先用 Whisper final；若 Whisper 未加载完（录音过短）则用 partial 中最后有文字的内容兜底
        let finalSegs = segments.filter { $0.type == .final && !$0.originalText.isEmpty }
        let partialSegs = segments.filter { $0.type == .partial && !$0.originalText.isEmpty }
        let segsToSave = finalSegs.isEmpty ? partialSegs : finalSegs
        log("停止时 final=\(finalSegs.count) partial=\(partialSegs.count) total=\(segments.count)")
        if !segsToSave.isEmpty {
            let durationSec = max(0, Int((Int64(Date().timeIntervalSince1970 * 1000) - recordingStartMs) / 1000))
            let langMode = currentLanguageMode == .chinesePrimary ? "zh→en" : "en→zh"
            let note = NotesManager.shared.createNoteFromRecording(
                segments: segsToSave,
                durationSeconds: durationSec,
                languageMode: langMode
            )
            let quality = finalSegs.isEmpty ? "（partial 兜底，Whisper 未加载完）" : ""
            log("笔记已自动保存: \"\(note.title)\"\(quality) → 会议录音文件夹")
        } else {
            log("⚠️ 无任何段落，不创建笔记（录音时间太短或麦克风无声）")
        }

        // 停止 SF partial 引擎（每次录音重建）
        await partialEngine?.stop()
        partialEngine = nil
        sfEngine = nil
        currentPartialId = nil

        // WhisperKit 引擎：保持实例存活，只停止当前处理（避免下次录音重新编译 CoreML）
        // whisperEngine 和 whiskerLoaded 保持不变，下次录音可直接复用
        // 注意：WhisperKitEngine 内部的 AVAudioEngine 状态已在 feed() 层管理，不需要调用 stop()
        log("录音已停止，WhisperKit 引擎保持热备状态")
    }

    // MARK: - pyannote Diarization

    func applyDiarizationResult(_ speakers: [SpeakerTurn]) {
        for i in segments.indices where segments[i].type == .final {
            let segStart = Double(segments[i].absoluteStartMs) / 1000.0
            let segEnd   = Double(segments[i].absoluteEndMs)   / 1000.0
            if let best = speakers.max(by: { a, b in
                speakerOverlap(a, start: segStart, end: segEnd) <
                speakerOverlap(b, start: segStart, end: segEnd)
            }) {
                segments[i].speakerLabel = best.label
                    .replacingOccurrences(of: "SPEAKER_", with: "Speaker ")
            }
        }
        log("pyannote 完成，识别到 \(Set(speakers.map(\.label)).count) 个说话人")
    }

    private func speakerOverlap(_ turn: SpeakerTurn, start: Double, end: Double) -> Double {
        max(0, min(turn.end, end) - max(turn.start, start))
    }

    /// Expose WhisperKit for file transcription (used by FileTranscriptionView)
    func transcribeFileChunk(_ samples: [Float], language: String) async throws -> String? {
        guard whisperLoaded else { return nil }
        return try await whisperEngine?.transcribeAudio(samples, language: language)
    }

    func feedAudio(buffer: AVAudioPCMBuffer, absoluteStartMs: Int64) async {
        // partial 预览：SFSpeechRecognizer
        await partialEngine?.feed(audioBuffer: buffer, absoluteStartMs: absoluteStartMs)
        // final 高精度：WhisperKit（已加载后才接收音频）
        if whisperLoaded {
            await whisperEngine?.feed(audioBuffer: buffer, absoluteStartMs: absoluteStartMs)
        }
    }

    // MARK: - Result Handling

    private func handleASRResult(_ result: ASRResult, isPartial: Bool) async {
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        // P1-3: 收 partial + final 均计入语言探测（原来只收 final，连续讲话 20s 内永不触发）
        if isDetectingLanguage {
            languageDetectionBuffer.append(result)
            let totalText = languageDetectionBuffer.map(\.text).joined()
            if totalText.count > 80 || result.endMs >= 10_000 {
                await finalizeLanguageDetection()
            }
        }

        if isPartial {
            if let pid = currentPartialId, let idx = segments.firstIndex(where: { $0.id == pid }) {
                segments[idx].originalText = text
                segments[idx].absoluteEndMs = result.endMs
            } else {
                let gap = result.startMs - lastFinalEndMs
                // P1-8: partial 路径与 final 路径统一检查说话人识别开关
                if speakerIdentificationEnabled && lastFinalEndMs > 0 && gap > speakerPauseThresholdMs {
                    currentSpeakerIndex += 1
                }
                var seg = TranscriptSegment(channel: result.channel, type: .partial,
                    absoluteStartMs: result.startMs, absoluteEndMs: result.endMs,
                    originalText: text, asrEngine: result.engine)
                seg.speakerLabel = currentSpeaker
                currentPartialId = seg.id
                segments.append(seg)
            }
        } else {
            var finalSegId: UUID
            if let pid = currentPartialId, let idx = segments.firstIndex(where: { $0.id == pid }) {
                segments[idx].originalText = text; segments[idx].type = .final
                segments[idx].absoluteEndMs = result.endMs; segments[idx].asrEngine = result.engine
                finalSegId = segments[idx].id
            } else {
                let gap = result.startMs - lastFinalEndMs
                if speakerIdentificationEnabled && lastFinalEndMs > 0 && gap > speakerPauseThresholdMs {
                    currentSpeakerIndex += 1
                }
                var seg = TranscriptSegment(channel: result.channel, type: .final,
                    absoluteStartMs: result.startMs, absoluteEndMs: result.endMs,
                    originalText: text, asrEngine: result.engine)
                seg.speakerLabel = speakerIdentificationEnabled ? currentSpeaker : "Speaker A"
                finalSegId = seg.id
                segments.append(seg)
            }
            lastFinalEndMs = result.endMs
            currentPartialId = nil

            // 异步翻译，不阻塞字幕显示
            if translationEnabled || UserDefaults.standard.bool(forKey: "textCleanup") {
                let segId = finalSegId
                let textToTranslate = text
                // 翻译方向：优先用 WhisperKit detectedLanguage，
                // SF 引擎返回的是 locale.identifier（非实际语言），改用文本 CJK 比例兜底
                let detectedLang = result.detectedLanguage ?? ""
                let isChineseEngine = detectedLang == "zh-CN" || detectedLang == "zh_CN"
                let direction: String
                if !isChineseEngine && (detectedLang.hasPrefix("zh") || detectedLang.hasPrefix("cmn")) {
                    direction = "zh→en"   // WhisperKit 确认中文
                } else if !isChineseEngine && !detectedLang.isEmpty {
                    direction = "en→zh"   // WhisperKit 确认非中文
                } else {
                    // SF 引擎或 detectedLanguage 为空：用文本 CJK 字符比例判断
                    let cjk = text.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
                    direction = (Double(cjk) / Double(max(text.count, 1)) > 0.25) ? "zh→en" : "en→zh"
                }
                let doCleanup = UserDefaults.standard.bool(forKey: "textCleanup")
                Task {
                    // P1-6: cleanup 与翻译并发执行，不再串行两次 LLM 调用
                    if doCleanup && translationEnabled {
                        async let cleanTask = self.cleanupText(textToTranslate)
                        async let transTask = self.translator.translate(textToTranslate, direction: direction)
                        let (cleaned, translated) = await (cleanTask, transTask)
                        await MainActor.run {
                            if let idx = self.segments.firstIndex(where: { $0.id == segId }) {
                                if let cleaned { self.segments[idx].originalText = cleaned }
                                if let translated { self.segments[idx].translatedText = translated }
                            }
                        }
                    } else if doCleanup {
                        if let cleaned = await self.cleanupText(textToTranslate) {
                            await MainActor.run {
                                if let idx = self.segments.firstIndex(where: { $0.id == segId }) {
                                    self.segments[idx].originalText = cleaned
                                }
                            }
                        }
                    } else {
                        if let translated = await self.translator.translate(textToTranslate, direction: direction) {
                            await MainActor.run { self.updateTranslation(segmentId: segId, text: translated) }
                        }
                    }
                }
            }
        }
    }

    private func finalizeLanguageDetection() async {
        isDetectingLanguage = false
        let allText = languageDetectionBuffer.map(\.text).joined()
        let cjk = allText.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
        let ratio = allText.isEmpty ? 0.0 : Double(cjk) / Double(allText.count)
        let mode: LanguageMode = ratio >= 0.3 ? .chinesePrimary : .englishPrimary
        log("语言探测完成: CJK比例=\(String(format:"%.0f%%", ratio*100)), 切换→\(mode.rawValue)")
        languageDetectionBuffer = []
        guard mode != currentLanguageMode else { return }
        switchLanguageMode(mode)
    }

    // Fix 4: Text cleanup via Ollama (strips filler words, fixes punctuation)
    private func cleanupText(_ text: String) async -> String? {
        guard !text.isEmpty, translationEnabled else { return nil }
        return await translator.translate(text, direction: "cleanup")
    }

    func updateTranslation(segmentId: UUID, text: String) {
        if let idx = segments.firstIndex(where: { $0.id == segmentId }) { segments[idx].translatedText = text }
    }

    func nextSpeaker() { currentSpeakerIndex += 1; log("手动换人 → \(currentSpeaker)") }

    /// 预热 WhisperKit（通过 ASREngineManager 统一管理，避免孤儿实例）
    func preloadWhisper() async {
        guard !whisperLoaded else { return }
        log("开始预热 WhisperKit（后台下载模型）")
        let wk = makeWhisperEngine(mode: currentLanguageMode)
        self.whisperEngine = wk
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
