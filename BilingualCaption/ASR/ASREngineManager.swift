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

    // WhisperKit language hint
    var asrLanguage: String {
        switch self {
        case .chinese:   return "zh"
        case .bilingual: return ""   // auto-detect per segment
        case .english:   return "en"
        }
    }

    // SFSpeechRecognizer locale for partial preview
    var sfLocale: String {
        switch self {
        case .chinese:   return "zh-CN"
        case .bilingual: return "zh-CN"
        case .english:   return "en-US"
        }
    }

    // Only English meeting mode calls Ollama for translation
    var needsTranslation: Bool { self == .english }

    // Map to legacy LanguageMode for compatibility
    var languageMode: LanguageMode {
        switch self {
        case .chinese:   return .chinesePrimary
        case .bilingual: return .bilingual
        case .english:   return .englishPrimary
        }
    }
}

@MainActor
final class ASREngineManager: ObservableObject {
    @Published var segments: [TranscriptSegment] = []
    @Published var currentLanguageMode: LanguageMode = .auto
    @Published var currentMeetingMode: MeetingMode = .english  // 当前录音模式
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
    /// Whisper 已加载且本次录音在用（SF 的 final 只在它为 false 时兜底）
    private var whisperActive = false
    private var whisperLoadTask: Task<Void, Never>?
    private var sfIgnoreBeforeMs: Int64 = 0
    private var lastSFPartialAt = Date.distantPast
    private var ollamaAvailable = false
    private var configuredWhisperModelId: String {
        UserDefaults.standard.string(forKey: "whisperModelId") ?? "openai_whisper-large-v3_turbo"
    }
    // Static flag so SettingsView can check without @EnvironmentObject
    static var isWhisperActive: Bool = false

    private func makeSFEngine(meetingMode: MeetingMode) -> SpeechAnalyzerEngine {
        let locale = Locale(identifier: meetingMode.sfLocale)
        log("创建 partial 引擎: SFSpeechRecognizer[\(locale.identifier)]")
        let engine = SpeechAnalyzerEngine(locale: locale, channel: .local,
                                          recordingStartMs: recordingStartMs)
        engine.setResultHandler { [weak self] result in
            Task { @MainActor in
                // partial 只用于预览，不触发翻译
                guard let self else { return }
                if result.isPartial {
                    // Whisper 刚出 final 之前的旧 partial（文本里还带着已定稿的那句）直接丢弃
                    guard result.startMs >= self.sfIgnoreBeforeMs else { return }
                    self.lastSFPartialAt = Date()
                    await self.handleASRResult(result, isPartial: true)
                }
                // final 由 WhisperKit 覆盖，SFSpeechRecognizer 的 final 作备用
                // （WhisperKit 未加载时才用 SFSpeechRecognizer 的 final）
                else if !self.whisperActive {
                    self.log("final(SF备用): '\(result.text.prefix(30))'")
                    await self.handleASRResult(result, isPartial: false)
                }
            }
        }
        engine.onError = { [weak self] error in
            Task { @MainActor in self?.log("SF引擎错误: \(error)") }
        }
        return engine
    }

    private func makeWhisperEngine(meetingMode: MeetingMode) -> WhisperKitEngine {
        let lang = meetingMode.asrLanguage
        let modelId = configuredWhisperModelId
        log("创建 final 引擎: WhisperKit[\(lang.isEmpty ? "auto" : lang)], model=\(modelId), mode=\(meetingMode.displayName)")
        let engine = WhisperKitEngine(
            modelName: modelId,
            language: lang,
            channel: .local
        )
        engine.setResultHandler { [weak self, weak engine] result in
            Task { @MainActor in
                guard let self, let engine, self.whisperEngine === engine else { return }
                if result.isPartial {
                    // SF 的流式预览正常时不用 Whisper 的 partial，两边轮流改同一行会来回跳字
                    guard Date().timeIntervalSince(self.lastSFPartialAt) > 3 else { return }
                    await self.handleASRResult(result, isPartial: true)
                } else {
                    self.log("WhisperKit[final]: '\(result.text.prefix(30))'")
                    await self.handleASRResult(result, isPartial: false)
                    // 这句已定稿：让 SF 从头开始下一句，否则它的累计文本会把这句再显示一遍
                    self.sfIgnoreBeforeMs = Int64(Date().timeIntervalSince1970 * 1000) - self.recordingStartMs
                    self.sfEngine?.resetUtterance(emitFinal: false)
                }
            }
        }
        engine.onError = { [weak self] error in
            Task { @MainActor in self?.log("WhisperKit错误: \(error)") }
        }
        return engine
    }

    func switchLanguageMode(_ mode: LanguageMode) {
        currentLanguageMode = mode
        languageDetectionBuffer = []
        log("切换 LanguageMode: \(mode.rawValue), isRecording=\(isRecording)")
        guard isRecording else { return }
        let oldEngine = partialEngine
        Task { await oldEngine?.stop() }
        let newEngine = makeSFEngine(meetingMode: currentMeetingMode)
        newEngine.selfSegmentation = !whisperActive
        partialEngine = newEngine
        sfEngine = newEngine
        Task {
            do {
                try await newEngine.start()
            } catch {
                log("引擎重启失败: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Lifecycle

    func start(recordingStartMs: Int64, meetingMode: MeetingMode) async throws {
        currentMeetingMode = meetingMode
        currentLanguageMode = meetingMode.languageMode
        self.recordingStartMs = recordingStartMs
        self.isRecording = true
        segments = []
        currentPartialId = nil
        lastFinalEndMs = 0
        currentSpeakerIndex = 0
        currentSpeaker = speakerNames[0]
        languageDetectionBuffer = []
        isDetectingLanguage = false   // 3模式不再需要自动语言探测
        debugLog = []

        log("开始录制，模式: \(meetingMode.displayName)，翻译: \(meetingMode.needsTranslation ? "开" : "关")")

        // SFSpeechRecognizer：partial 实时预览
        let sf = makeSFEngine(meetingMode: meetingMode)
        sfEngine = sf
        partialEngine = sf
        do {
            try await sf.start()
            log("SFSpeechRecognizer[\(meetingMode.sfLocale)] 启动 ✅")
        } catch {
            log("SFSpeechRecognizer 失败: \(error.localizedDescription)")
        }

        // WhisperKit：已加载则直接复用（按本次会议模式重设语言），否则后台加载，
        // 加载完成前由 SF 的 final 兜底
        sfIgnoreBeforeMs = 0
        lastSFPartialAt = .distantPast
        whisperActive = false
        sf.selfSegmentation = true
        ensureWhisperLoaded()

        // 英文会议要翻译；开了"文本清洗"的话其它模式也要用 Ollama
        translationEnabled = false
        ollamaAvailable = false
        if meetingMode.needsTranslation || UserDefaults.standard.bool(forKey: "textCleanup") {
            Task {
                let available = await translator.checkAvailability()
                self.ollamaAvailable = available
                self.translationEnabled = available && meetingMode.needsTranslation
                self.log("Ollama \(available ? "✅ 可用" : "❌ 不可用，将无译文/清洗")")
            }
        } else {
            log("中文/中英会议：翻译已关闭，不调 Ollama")
        }

        // pyannote 注册回调（启动由外部调用 PyannoteService.shared.start()）
        PyannoteService.shared.onDiarizationResult = { [weak self] audioPath, speakers in
            Task { @MainActor in
                self?.applyDiarizationResult(speakers)
            }
        }
    }

    func stop() async {
        guard isRecording else { return }
        log("停止录制，等待最后一句…")

        // 先让两个引擎把最后一句吐出来，再建笔记
        //（原来是先建笔记、而且从不 flush Whisper → 最后一句永远丢）
        await partialEngine?.stop()
        if whisperActive { await whisperEngine?.flush() }
        // 结果是经 Task{@MainActor} 回来的，让出几次主线程等它们落到 segments 里
        for _ in 0..<5 { try? await Task.sleep(nanoseconds: 40_000_000) }
        isRecording = false
        whisperActive = false
        partialEngine = nil
        sfEngine = nil

        // 还停在 partial 的那一行就是最后一句（Whisper 没来得及定稿），直接转正
        for i in segments.indices where segments[i].type == .partial {
            segments[i].type = .final
        }
        currentPartialId = nil

        let segsToSave = segments.filter { !$0.originalText.isEmpty }
        if !segsToSave.isEmpty {
            let durationSec = max(0, Int((Int64(Date().timeIntervalSince1970 * 1000) - recordingStartMs) / 1000))
            let note = NotesManager.shared.createNoteFromRecording(
                segments: segsToSave,
                durationSeconds: durationSec,
                languageMode: currentMeetingMode.displayName
            )
            log("笔记已自动保存: \"\(note.title)\"（\(segsToSave.count) 段）→ 会议录音文件夹")
        } else {
            log("⚠️ 无任何段落，不创建笔记（录音时间太短或麦克风无声）")
        }
        log("录音已停止，WhisperKit 引擎保持热备状态")
    }

    /// 保证 Whisper 按当前设置的模型加载（只会有一个加载任务在跑），
    /// 加载完如果正在录音就立刻接管 final。
    private func ensureWhisperLoaded() {
        let wantModel = configuredWhisperModelId
        if whisperLoaded, let wk = whisperEngine, wk.modelName == wantModel {
            activateWhisperIfRecording()
            return
        }
        if whisperLoadTask != nil, whisperEngine?.modelName == wantModel { return }   // 正在加载同一个模型

        // 没加载，或者设置里换了模型 → 重新加载
        whisperLoadTask?.cancel()
        whisperLoaded = false
        ASREngineManager.isWhisperActive = false
        let wk = makeWhisperEngine(meetingMode: currentMeetingMode)
        whisperEngine = wk
        log("WhisperKit 加载中（首次需下载模型 + CoreML 编译）")
        whisperLoadTask = Task { [weak self] in
            do {
                try await wk.start()
            } catch {
                guard let self, self.whisperEngine === wk else { return }
                self.whisperLoadTask = nil
                self.whisperEngine = nil
                self.log("WhisperKit 加载失败: \(error.localizedDescription)，SF 兜底")
                return
            }
            guard let self, self.whisperEngine === wk else { return }
            self.whisperLoadTask = nil
            self.whisperLoaded = true
            ASREngineManager.isWhisperActive = true
            self.log("WhisperKit ✅ 加载完成")
            self.activateWhisperIfRecording()
        }
    }

    private func activateWhisperIfRecording() {
        guard isRecording, whisperLoaded, let wk = whisperEngine else { return }
        wk.beginSession(language: currentMeetingMode.asrLanguage, recordingStartMs: recordingStartMs)
        whisperActive = true
        // 把 SF 还没定稿的那句先收尾，之后的 final 都交给 Whisper
        sfEngine?.resetUtterance(emitFinal: true)
        sfEngine?.selfSegmentation = false
        log("WhisperKit 接管 final（语言: \(currentMeetingMode.asrLanguage.isEmpty ? "自动" : currentMeetingMode.asrLanguage)）")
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
        if whisperActive {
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
            if let pid = currentPartialId, let idx = segments.firstIndex(where: { $0.id == pid }),
               result.engine.hasPrefix("SFSpeech"), segments[idx].asrEngine.hasPrefix("SFSpeech"),
               segments[idx].absoluteStartMs != result.startMs {
                // SF 已经开始新的一句，但上一句一直没等到 final（比如声音太小 Whisper 没触发）：
                // 把上一句原样保留为 final，不要被新的一句覆盖掉
                segments[idx].type = .final
                lastFinalEndMs = segments[idx].absoluteEndMs
                currentPartialId = nil
            }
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
        guard !text.isEmpty, ollamaAvailable else { return nil }
        return await translator.translate(text, direction: "cleanup")
    }

    func updateTranslation(segmentId: UUID, text: String) {
        if let idx = segments.firstIndex(where: { $0.id == segmentId }) { segments[idx].translatedText = text }
    }

    func nextSpeaker() { currentSpeakerIndex += 1; log("手动换人 → \(currentSpeaker)") }

    /// 预热 WhisperKit（通过 ASREngineManager 统一管理，避免孤儿实例）
    func preloadWhisper() async {
        ensureWhisperLoaded()
        await whisperLoadTask?.value
    }
}
