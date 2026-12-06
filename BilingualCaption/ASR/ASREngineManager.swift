// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation
import AVFoundation
import Combine

// MeetingMode 已由 ScenarioProfile（4 场景预设）取代（P0-B），此处删除。

// MARK: - ASREngineManager（薄调度器）

@MainActor
final class ASREngineManager: ObservableObject {

    // MARK: - Published State（UI 绑定层）

    @Published var segments: [TranscriptSegment] = []
    @Published var currentPreset: ScenarioProfile = ScenarioProfile.preset(
        id: UserDefaults.standard.string(forKey: SettingsKey.scenarioPresetId.rawValue) ?? "zh"
    ) {
        didSet { UserDefaults.standard.set(currentPreset.id, forKey: SettingsKey.scenarioPresetId.rawValue) }
    }
    @Published var currentSpeaker: String = "Speaker A"
    /// 声纹是否已回填：false=说话人标签是停顿启发式（视图标注"待回填"），true=真实分人
    @Published var speakerCalibrated = false
    @Published var whisperLoaded = false
    /// 实际加载完成、正在干活的模型 id（状态栏必须显示这个，而不是设置里的"目标"值）
    @Published var loadedModelName: String?
    /// 非 nil 表示正在向这个模型切换（下载/编译中）——状态栏据此显示"切换中"而非假装已切换
    @Published var pendingModelId: String?
    /// 重试 3 次仍失败后置 true：状态栏显示"兜底中 + 重试按钮"，不再假装正常
    @Published var whisperLoadFailed = false
    /// 翻译真实状态：探测通过才为 true（不是"Ollama 在线"这种宽松判断）
    @Published var translationActive = false
    /// 翻译状态的原文描述（探测失败原因/就绪信息），状态栏 tooltip 与日志用
    @Published var translationStatus = "未启用"
    /// 笔记保存成功的轻提示（3s 自动消失），让"录音→笔记"闭环对用户可见
    @Published var noteSavedToast: String?
    @Published var debugLog: [String] = []

    // MARK: - 实际引擎指示器（R2b）

    /// 本次录音真实使用的 final 引擎，空串 = 未录音。
    /// 显示「实际」而非预设——SV 启动失败回落 WhisperKit 时此处即为 WhisperKit（红线：真态）。
    @Published private(set) var actualFinalEngine: String = ""

    // MARK: - Internal State

    private var isRecording = false
    private var recordingStartMs: Int64 = 0
    private var expectedDiarizationPath: String?
    /// 会议库「重试回填」目标会议：结果路由到 applyRetryDiarization 而非录音会话
    private var retryMeetingId: UUID?
    /// 重试回填进行中（详情页按钮据此显示进度、防重复触发）
    @Published private(set) var diarizationRetryInProgress = false
    @Published private(set) var diarizationCompleted = false   // D-3: 完成短暂显示后清零
    @Published private(set) var diarizationFailed = false       // D-3: 失败显示红色+重试
    private var retryGeneration = 0        // F-3: 代次隔离，防旧超时 Task 误判新回填

    // AUD-1: 音频归档失败状态（②绑会议 ID，badge 只在对应详情页出现）
    @Published private(set) var audioArchiveFailedMeetingId: UUID? = nil
    private var pendingAudioArchivePath: String? = nil     // ①3次全败后保留路径供重试按钮使用
    private var audioArchiveMeetingId: UUID? = nil         // 记录当前正在归档的会议 ID
    /// 本次录音落盘的会议 id：声纹回填时据此更新会议 bundle 的 transcript.json
    private(set) var currentMeetingId: UUID?

    /// 录音经过毫秒（与 NoteSegment.timestampMs 同基），非录音中返回 0（C2）
    var currentRecordingElapsedMs: Int64 {
        guard recordingStartMs > 0 else { return 0 }
        return Int64(Date().timeIntervalSince1970 * 1000) - recordingStartMs
    }

    /// C2：打点共享入口，热键和按钮都调这里，不复制逻辑。
    /// currentMeetingId 为 nil（非录音中）时静默忽略。
    func addMarkAtCurrentPosition() {
        guard let mid = currentMeetingId else { return }
        if let mark = MeetingLibrary.shared.addMark(meetingId: mid, timestampMs: currentRecordingElapsedMs) {
            noteSavedToast = "⚑ 已打点 \(mark.displayTimestamp)"
        }
    }

    // Whisper 状态精细化：loaded = 模型在内存里；active = 本次录音正在用
    private var whisperActive = false
    private var whisperLoadTask: Task<Void, Never>?
    private var whisperRetryCount = 0

    // 双引擎协调：Whisper 出 final 后，丢弃早于此时间戳的 SF partial（防来回跳字）
    private var sfIgnoreBeforeMs: Int64 = 0
    private var lastSFPartialAt = Date.distantPast

    // Whisper 闲置自动释放：停录 10 分钟后释放模型内存（下次录音按 ensureWhisperLoaded 重载）
    private var whisperIdleTask: Task<Void, Never>?

    // 持续看门狗：SF 的系统识别服务僵死时既不回调 result 也不回调 error，
    // 只能靠"音频还在进 + 长时间无结果"发现（一次性 30s 检查覆盖不了会议中途僵死）
    private var lastResultAt = Date.distantPast
    private var feedCount = 0
    private var lastWatchdogFeedCount = 0
    private var watchdogTimer: Timer?

    // 默认 tiny：随 App 内置，首次运行零下载即用；ModelAutoUpgrade 会后台
    // 下载 small 并自动升级；large 系列在设置页/状态栏手动下载。默认 large-v3_turbo
    // 意味着首次录音要下载 954MB——这是"一直加载模型"反复出现的根源
    private var configuredWhisperModelId: String {
        UserDefaults.standard.string(forKey: SettingsKey.whisperModelId.rawValue) ?? ModelAutoUpgrade.bundledModelId
    }

    // MARK: - Sub-services

    private let speakerTracker = SpeakerTracker()
    private let translationCoordinator = TranslationCoordinator()

    // MARK: - Engines

    private var sfEngine: SpeechAnalyzerEngine?
    private var whisperEngine: WhisperKitEngine?
    private var senseVoiceEngine: SenseVoiceEngine?   // P0-B: zh/mix/zh2en final 引擎
    private var partialEngine: (any ASREngine)?

    static var isWhisperActive: Bool = false

    /// 全局弱引用：状态栏下拉切换、翻译模型重探等场景需要触达当前实例
    static weak var shared: ASREngineManager?

    // MARK: - Init

    init() {
        ASREngineManager.shared = self
        _ = SenseVoiceEngine.svLogPath   // Step 0: App 启动即建日志文件（confirm 后 revert）
        speakerTracker.onSpeakerChanged = { [weak self] name in
            self?.currentSpeaker = name
        }
        // 翻译失败/状态变化上达到日志区（用户可见，不再只进控制台）
        translationCoordinator.onLog = { [weak self] msg in self?.log(msg) }
        // Small 模型下载完成后热切换（用户无感知）
        NotificationCenter.default.addObserver(
            forName: .whisperModelUpgraded, object: nil, queue: .main
        ) { [weak self] _ in
            self?.reloadWhisperForCurrentSettings()
        }
    }

    /// Small/Large 下载完成后调用：按最新 UserDefaults 重新加载模型并热接管 final。
    func reloadWhisperForCurrentSettings() {
        whisperRetryCount = 0
        whisperLoadFailed = false
        ensureWhisperLoaded()
        log("模型升级通知：重新加载 \(configuredWhisperModelId)")
    }

    /// 状态栏"重试"按钮入口
    func retryWhisperLoad() {
        log("手动重试 Whisper 加载")
        reloadWhisperForCurrentSettings()
    }

    /// 状态栏切换翻译模型后调用：立即重探（真实翻译探测，不是只查服务在线）
    func refreshTranslationAvailability() {
        guard currentPreset.needsTranslation else { return }
        Task {
            let ok = await translationCoordinator.prepare(for: currentPreset)
            self.translationActive = ok
        }
    }

    // MARK: - Logging

    private func log(_ msg: String) {
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        debugLog.append("[\(time)] \(msg)")
        if debugLog.count > 50 { debugLog.removeFirst() }
        print("🔍 ASR:", msg)
    }

    // MARK: - AUD-1 音频归档（指数退避重试 + 失败非静默）

    /// ③ 唯一归档入口：替换旧 attachAudioToCurrentMeeting 直接调用，消除双轨竞态。
    /// 返回供声纹分离使用的路径（成功=bundle路径，失败=session路径兜底）。
    func scheduleAudioArchive(from path: String) -> String {
        guard let meetingId = currentMeetingId else {
            NSLog("[ASREngineManager] 音频归档失败：会议 ID 为 nil（路径：%@）", path)
            return path
        }
        // 同步首次尝试（guard 2 竞态：文件可能尚未 flush，2s 后重试大概率成功）
        if let bundlePath = MeetingLibrary.shared.attachAudio(meetingId: meetingId, fromPath: path) {
            log("音频归档成功 → \(bundlePath)")
            audioArchiveFailedMeetingId = nil
            pendingAudioArchivePath = nil
            audioArchiveMeetingId = nil
            return bundlePath
        }
        // 首次失败：静默启动重试（guard 2 竞态 2s 后大概率成功，不假警报）
        // badge 只在 3 次全败后显示，见 archiveRetryLoop
        NSLog("[ASREngineManager] 音频首次归档失败，启动指数退避重试：%@", path)
        pendingAudioArchivePath = path
        audioArchiveMeetingId = meetingId
        // audioArchiveFailedMeetingId 暂不置位，等重试全败再显示 badge
        Task { @MainActor [weak self] in
            await self?.archiveRetryLoop(path: path, meetingId: meetingId)
        }
        return path   // 暂时返回 session 路径供声纹分离使用
    }

    private func archiveRetryLoop(path: String, meetingId: UUID) async {
        for delay: UInt64 in [2_000_000_000, 8_000_000_000, 30_000_000_000] {
            try? await Task.sleep(nanoseconds: delay)
            guard audioArchiveMeetingId == meetingId else { return }  // 被新录音取代
            if let _ = MeetingLibrary.shared.attachAudio(meetingId: meetingId, fromPath: path) {
                log("音频归档重试成功（延迟 \(delay/1_000_000_000)s）：\(path)")
                audioArchiveFailedMeetingId = nil
                pendingAudioArchivePath = nil
                audioArchiveMeetingId = nil
                return
            }
            NSLog("[ASREngineManager] 音频归档重试失败（延迟 %llus）：%@", delay/1_000_000_000, path)
        }
        log("音频归档 3 次重试全败，请检查存储空间或磁盘权限：\(path)")
        audioArchiveFailedMeetingId = meetingId   // 三败才显示 badge，避免竞态假警报
    }

    /// ① 用户点击「重试」按钮时调用；pendingAudioArchivePath 存有失败路径
    func retryAudioArchive() {
        guard let path = pendingAudioArchivePath,
              let meetingId = audioArchiveMeetingId else { return }
        audioArchiveFailedMeetingId = nil   // 临时清除，让 UI 不显示失败态
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let _ = MeetingLibrary.shared.attachAudio(meetingId: meetingId, fromPath: path) {
                self.log("用户手动重试归档成功：\(path)")
                self.pendingAudioArchivePath = nil
                self.audioArchiveMeetingId = nil
            } else {
                NSLog("[ASREngineManager] 用户手动重试归档失败：%@", path)
                self.audioArchiveFailedMeetingId = meetingId
            }
        }
    }

    // MARK: - SenseVoice 启动

    private func startSenseVoice() async {
        let modelMgr = SenseVoiceModelManager.shared
        // M-ACT：优先复用预热实例（首击零加载）；无预热实例则冷启动
        let sv: SenseVoiceEngine
        if let prewarmed = modelMgr.takePrewarmedEngine() {
            sv = prewarmed
            sv.resetSession(recordingStartMs: recordingStartMs)
            log("SenseVoice 复用预热实例（首击零加载）✅")
        } else {
            sv = SenseVoiceEngine(channel: .local)
            sv.recordingStartMs = recordingStartMs
            do {
                try await sv.start()
            } catch {
                log("SenseVoice 启动失败，降级 WhisperKit[\(currentPreset.whisperLanguage)]: \(error.localizedDescription)")
                ensureWhisperLoaded()
                return
            }
        }
        sv.onError = { [weak self] err in
            Task { @MainActor in self?.log("SenseVoice 错误: \(err)") }
        }
        sv.setResultHandler { [weak self] result in
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                self.log("SV[final]: '\(result.text.prefix(30))'")
                await self.handleASRResult(result, isPartial: false)
                self.sfIgnoreBeforeMs = Int64(Date().timeIntervalSince1970 * 1000) - self.recordingStartMs
                self.sfEngine?.resetUtterance(emitFinal: false)
            }
        }
        senseVoiceEngine = sv
        actualFinalEngine = "SenseVoice-Small"   // R2b: 真实引擎置真
        // M-ACT：录音结束后后台重新预热（下次录音零加载）——在 stopRecording 路径触发
    }

    // MARK: - Engine Factories

    private func makeSFEngine(preset: ScenarioProfile) -> SpeechAnalyzerEngine {
        log("创建 partial 引擎: SFSpeechRecognizer[\(preset.sfLocale)]")
        let engine = SpeechAnalyzerEngine(
            locale: Locale(identifier: preset.sfLocale),
            channel: .local,
            recordingStartMs: recordingStartMs
        )
        engine.setResultHandler { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                if result.isPartial {
                    // Whisper 刚出 final 之前的旧 partial（还带着已定稿那句）直接丢弃
                    guard result.startMs >= self.sfIgnoreBeforeMs else { return }
                    self.lastSFPartialAt = Date()
                    // SF 活跃时关闭 Whisper partial（节省 ANE 算力）
                    self.whisperEngine?.partialsEnabled = false
                    await self.handleASRResult(result, isPartial: true)
                } else if !self.whisperActive {
                    // SF final 只在 Whisper 未接管时作备用
                    self.log("final(SF备用): '\(result.text.prefix(30))'")
                    await self.handleASRResult(result, isPartial: false)
                }
            }
        }
        engine.onError = { [weak self] err in
            Task { @MainActor in self?.log("SF引擎错误: \(err)") }
        }
        return engine
    }

    private func makeWhisperEngine(preset: ScenarioProfile) -> WhisperKitEngine {
        let lang = preset.whisperLanguage
        log("创建 final 引擎: WhisperKit[\(lang.isEmpty ? "auto" : lang)], model=\(configuredWhisperModelId)")
        let engine = WhisperKitEngine(modelName: configuredWhisperModelId, language: lang, channel: .local)
        engine.setResultHandler { [weak self, weak engine] result in
            Task { @MainActor in
                // 旧实例的回调（模型切换后）直接丢弃
                guard let self, let engine, self.whisperEngine === engine else { return }
                if result.isPartial {
                    // SF 超 3s 无响应：开启 Whisper partial 兜底预览
                    let sfSilent = Date().timeIntervalSince(self.lastSFPartialAt) > 3
                    self.whisperEngine?.partialsEnabled = sfSilent
                    guard sfSilent else { return }
                    await self.handleASRResult(result, isPartial: true)
                } else {
                    self.log("WK[final]: '\(result.text.prefix(30))'")
                    await self.handleASRResult(result, isPartial: false)
                    // 这句已定稿：让 SF 从头开始下一句，否则它的累计文本会把这句再显示一遍
                    self.sfIgnoreBeforeMs = Int64(Date().timeIntervalSince1970 * 1000) - self.recordingStartMs
                    self.sfEngine?.resetUtterance(emitFinal: false)
                }
            }
        }
        engine.onError = { [weak self] err in
            Task { @MainActor in self?.log("WhisperKit错误: \(err)") }
        }
        return engine
    }

    // MARK: - Lifecycle

    @Published private(set) var sessionCustomer: Customer? = nil

    func start(recordingStartMs: Int64, preset: ScenarioProfile, customer: Customer? = nil) async throws {
        sessionCustomer = customer
        if let c = customer {
            NSLog("[ASREngineManager] 本场客户：%@，热词 %d 个", c.name, c.hotwords.count)
        }
        currentPreset = preset
        self.recordingStartMs = recordingStartMs
        isRecording = true
        segments = []
        expectedDiarizationPath = nil
        currentMeetingId = nil
        debugLog = []
        speakerTracker.reset()
        currentSpeaker = "Speaker A"
        speakerCalibrated = false   // 新录音：说话人标签回到启发式状态
        sfIgnoreBeforeMs = 0
        lastSFPartialAt = .distantPast
        whisperActive = false
        whisperIdleTask?.cancel()   // 录音开始，取消闲置释放计时器
        lastResultAt = Date()
        feedCount = 0
        lastWatchdogFeedCount = 0
        watchdogTimer?.invalidate()
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.watchdogCheck() }
        }

        log("开始录制，模式: \(preset.displayName)，翻译: \(preset.needsTranslation ? "开" : "关")")

        // 启动5分钟 checkpoint，防崩溃丢失长会议内容
        RecordingCheckpoint.shared.startCheckpointing(
            startMs: recordingStartMs,
            mode: preset.displayName
        ) { [weak self] in self?.segments ?? [] }

        // SF：每次录音重建（locale 随模式变化），先用 selfSegmentation=true 自己切句
        let sf = makeSFEngine(preset: preset)
        sf.selfSegmentation = true
        sf.extraContextualWords = sessionCustomer?.hotwords ?? []  // 热词注入
        sfEngine = sf
        partialEngine = sf
        do {
            try await sf.start()
            log("SFSpeechRecognizer[\(preset.sfLocale)] 启动 ✅")
        } catch {
            log("SFSpeechRecognizer 失败: \(error.localizedDescription)")
        }

        // Final 引擎路由（P0-B）：预设决定 SenseVoice 或 WhisperKit
        let modelMgr = SenseVoiceModelManager.shared
        // Step 0 路由诊断（confirm 后 revert）
        let routeMsg = "[SV-ROUTE] preset=\(preset.id) asrEngine=\(preset.asrEngine) isAvailable=\(modelMgr.isAvailable) modelPath=\(modelMgr.modelPath)"
        NSLog("%@", routeMsg)
        let svUrl = URL(fileURLWithPath: SenseVoiceEngine.svLogPath)
        if let data = (routeMsg + "\n").data(using: .utf8),
           let fh = try? FileHandle(forUpdating: svUrl) {
            fh.seekToEndOfFile(); fh.write(data); try? fh.close()
        }
        if preset.asrEngine == .senseVoice && modelMgr.isAvailable {
            await startSenseVoice()
            log("SenseVoice 启动 ✅（模型: \(modelMgr.modelPath)）")
        } else {
            if preset.asrEngine == .senseVoice {
                // 降级：模型缺席，自动走 WhisperKit 显式 zh（A/B 实证）
                log("⚠️ SenseVoice 模型缺席，降级 WhisperKit[\(preset.whisperLanguage)]（请在设置页下载模型）")
            }
            ensureWhisperLoaded()
        }

        // 翻译可用性：真实探测（发一条测试翻译），不再只看"Ollama 在线"
        if preset.needsTranslation {
            translationStatus = "探测中…"
            Task {
                let ok = await translationCoordinator.prepare(for: preset)
                self.translationActive = ok
                self.translationStatus = self.translationCoordinator.statusText
            }
        } else {
            translationCoordinator.disable()
            translationActive = false
            translationStatus = "中文会议，未启用"
            log("中文会议：翻译已关闭")
        }

        // 两个后端共用同一个回调模板（路径校验防旧会话污染）
        let diarizationHandler: (String, [SpeakerTurn]) -> Void = { [weak self] audioPath, speakers in
            Task { @MainActor in
                guard let self, self.expectedDiarizationPath == audioPath else {
                    self?.log("diarization 结果路径不匹配，已丢弃（旧会话结果）")
                    return
                }
                if let mid = self.retryMeetingId {
                    // 会议库「重试回填」通道：与录音会话回填互不干扰
                    self.retryMeetingId = nil
                    self.diarizationRetryInProgress = false
                    self.applyRetryDiarization(speakers, toMeeting: mid)
                } else {
                    self.applyDiarizationResult(speakers)
                }
            }
        }
        PyannoteService.shared.onDiarizationResult = diarizationHandler
        SpeakerKitService.shared.onDiarizationResult = diarizationHandler
        // 重试失败（未就绪/推理出错）：复位状态，按钮不会永远停在「回填中」
        SpeakerKitService.shared.onDiarizationError = { [weak self] _ in
            Task { @MainActor in
                self?.retryMeetingId = nil
                self?.diarizationRetryInProgress = false
                self?.log("重试回填失败：SpeakerKit 未就绪或推理出错")
            }
        }
    }

    func stop() async {
        guard isRecording else { return }
        log("停止录制，等待最后一句…")

        // 先让两个引擎把最后一句吐出来，再建笔记
        await partialEngine?.stop()
        if whisperActive { await whisperEngine?.flush() }
        // 等 Whisper/SF 的 Task{@MainActor} 结果落到 segments
        for _ in 0..<5 { try? await Task.sleep(nanoseconds: 40_000_000) }

        // R5: SenseVoice stop() 内部 flush 完后再等一轮，
        // 否则 resultHandler Task 到达 MainActor 时 isRecording 已 false → guard 丢掉最后一句
        await senseVoiceEngine?.stop()
        // M-ACT：录音结束后后台重新预热，下次录音首击零加载
        if senseVoiceEngine != nil { SenseVoiceModelManager.shared.rewarmInBackground() }
        for _ in 0..<5 { try? await Task.sleep(nanoseconds: 40_000_000) }

        isRecording = false
        actualFinalEngine = ""   // 非录音中清空指示器
        whisperActive = false
        partialEngine = nil
        sfEngine = nil
        senseVoiceEngine = nil
        watchdogTimer?.invalidate()
        watchdogTimer = nil

        // 还停在 partial 的最后一句（Whisper 没来得及定稿）直接转正
        for i in segments.indices where segments[i].type == .partial {
            segments[i].type = .final
        }
        speakerTracker.reset()

        // 自动创建会议（包含刚转正的 partial 段）：会议聚合根落盘，
        // 音频文件随后由 AudioCaptureManager 归档进 bundle
        let segsToSave = segments.filter { !$0.originalText.isEmpty }
        log("停止时 segments=\(segments.count) 有效=\(segsToSave.count)")
        if !segsToSave.isEmpty {
            let dur = max(0, Int((Int64(Date().timeIntervalSince1970 * 1000) - recordingStartMs) / 1000))
            let meeting = MeetingLibrary.shared.createMeetingFromRecording(
                segments: segsToSave,
                durationSeconds: dur,
                languageMode: currentPreset.displayName,
                customerId: sessionCustomer?.id,
                presetId: currentPreset.id
            )
            sessionCustomer = nil
            currentMeetingId = meeting.id
            log("会议已保存: \"\(meeting.title)\"（\(segsToSave.count) 段）→ \(meeting.dirName)")
            // 轻提示让用户立刻看到闭环，3s 自动消失
            noteSavedToast = meeting.title
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                self?.noteSavedToast = nil
            }
        } else {
            log("⚠️ 无段落，不创建会议（录音太短或麦克风无声）")
        }

        // 正常停止 → 清除 checkpoint（内容已安全写入笔记）
        RecordingCheckpoint.shared.clear()
        log("录音已停止，WhisperKit 保持热备")

        // 10 分钟无录音：释放 Whisper 实例，回收 ~0.5-2GB 内存
        // 下次录音时 ensureWhisperLoaded() 重载（本地 small 约 3s）
        whisperIdleTask?.cancel()
        whisperIdleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10 * 60 * 1_000_000_000)
            guard let self, !self.isRecording else { return }
            self.whisperEngine = nil
            self.whisperLoaded = false
            self.loadedModelName = nil   // 状态栏要如实显示"未加载"
            ASREngineManager.isWhisperActive = false
            self.log("Whisper 闲置 10 分钟，已释放内存（下次录音自动重载）")
        }
    }

    // MARK: - WhisperKit 加载管理

    /// 保证 Whisper 按当前设置的模型加载（防重复加载），加载完如果正在录音就立刻接管 final。
    private func ensureWhisperLoaded() {
        let wantModel = configuredWhisperModelId
        if whisperLoaded, let wk = whisperEngine, wk.modelName == wantModel {
            activateWhisperIfRecording()
            return
        }
        // 相同模型正在加载中，等它完成
        if whisperLoadTask != nil, whisperEngine?.modelName == wantModel { return }

        // 没加载，或设置里换了模型 → 重新加载
        if whisperEngine?.modelName != wantModel {
            // 换模型是新的用户意图，重置失败/重试状态
            whisperRetryCount = 0
            whisperLoadFailed = false
        }
        whisperLoadTask?.cancel()
        whisperLoaded = false
        pendingModelId = wantModel
        ASREngineManager.isWhisperActive = false
        let wk = makeWhisperEngine(preset: currentPreset)
        whisperEngine = wk
        wk.sessionHotwords = sessionCustomer?.hotwords ?? []  // C1: 创建即同步（唯一赋值点）
        log("WhisperKit 加载中（首次需下载模型 + CoreML 编译）: \(wantModel)")
        whisperLoadTask = Task { [weak self] in
            do {
                try await wk.start()
            } catch {
                guard let self, self.whisperEngine === wk, !Task.isCancelled else { return }
                self.whisperLoadTask = nil
                self.whisperEngine = nil
                self.whisperRetryCount += 1
                // 下载失败多为网络抖动：退避自动重试 3 次，不再一次失败就永久 SF 兜底
                guard self.whisperRetryCount <= 3 else {
                    self.whisperLoadFailed = true
                    self.pendingModelId = nil
                    self.log("WhisperKit 加载失败: \(error.localizedDescription)，已重试 3 次，SF 兜底")
                    return
                }
                let delay = Double(self.whisperRetryCount) * 10   // 10s / 20s / 30s
                self.log("WhisperKit 加载失败: \(error.localizedDescription)，\(Int(delay))s 后第 \(self.whisperRetryCount) 次重试")
                self.whisperLoadTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
                    guard let self, !Task.isCancelled else { return }
                    self.whisperLoadTask = nil
                    self.ensureWhisperLoaded()
                }
                return
            }
            guard let self, self.whisperEngine === wk else { return }
            self.whisperLoadTask = nil
            self.whisperLoaded = true
            self.whisperLoadFailed = false
            self.whisperRetryCount = 0
            // 状态栏真态：显示实际加载成功的模型 id，不是配置想要的名字
            self.loadedModelName = wk.actuallyLoadedModelId ?? wk.modelName
            self.actualFinalEngine = "WhisperKit(\(self.loadedModelName ?? wk.modelName))"  // R2b: 真实引擎
            self.pendingModelId = nil
            ASREngineManager.isWhisperActive = true
            self.log("WhisperKit ✅ 加载完成: \(self.loadedModelName ?? wk.modelName)")
            self.activateWhisperIfRecording()
        }
    }

    private func activateWhisperIfRecording() {
        guard isRecording, whisperLoaded, let wk = whisperEngine else { return }
        wk.beginSession(language: currentPreset.whisperLanguage, recordingStartMs: recordingStartMs)
        // 先把 SF 正在说的那句收尾——此时 whisperActive 还是 false，
        // final 能正常落地进 segments 并触发翻译；顺序反了这句会被静默丢掉
        sfEngine?.resetUtterance(emitFinal: true)
        sfEngine?.selfSegmentation = false
        whisperActive = true
        log("WhisperKit 接管 final（语言: \(currentPreset.whisperLanguage.isEmpty ? "自动" : currentPreset.whisperLanguage)）")
    }

    // MARK: - 持续看门狗

    /// 音频还在流进来，但 15s 没有任何识别结果（partial/final 都算），
    /// 说明 SF 的系统识别服务僵死了——它僵死时既不回调 result 也不回调 error，
    /// 一次性检查覆盖不了会议中途僵死，只能靠持续心跳发现。
    private func watchdogCheck() {
        guard isRecording else { return }
        let audioFlowing = feedCount != lastWatchdogFeedCount
        lastWatchdogFeedCount = feedCount
        let silentFor = Date().timeIntervalSince(lastResultAt)
        guard audioFlowing, silentFor > 15 else { return }
        log("看门狗：音频正常但 \(Int(silentFor))s 无识别结果，重建 SF 引擎")
        rebuildSFEngine()
    }

    private func rebuildSFEngine() {
        let old = sfEngine
        // Whisper 未接管时，先把旧引擎嘴里的半句落地，避免重建丢内容
        if !whisperActive { old?.resetUtterance(emitFinal: true) }
        let sf = makeSFEngine(preset: currentPreset)
        sf.selfSegmentation = !whisperActive
        sf.extraContextualWords = sessionCustomer?.hotwords ?? []  // 看门狗重建时保持热词
        sfEngine = sf
        partialEngine = sf
        Task {
            try? await sf.start()
            await old?.stop()
        }
        lastResultAt = Date()
    }

    // MARK: - Audio Feed

    func feedAudio(buffer: AVAudioPCMBuffer, absoluteStartMs: Int64) async {
        feedCount += 1
        await partialEngine?.feed(audioBuffer: buffer, absoluteStartMs: absoluteStartMs)
        // SenseVoice 路由：存在时接管 final，Whisper 只在降级时工作
        if let sv = senseVoiceEngine {
            await sv.feed(audioBuffer: buffer, absoluteStartMs: absoluteStartMs)
        } else if whisperActive {
            await whisperEngine?.feed(audioBuffer: buffer, absoluteStartMs: absoluteStartMs)
        }
    }

    // MARK: - Result Handling

    private func handleASRResult(_ result: ASRResult, isPartial: Bool) async {
        guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        lastResultAt = Date()   // 看门狗心跳
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)

        if isPartial {
            // SF 开始新一句但上一句一直没等到 final（声音太小 Whisper 没触发）：把上句原样转正
            if let pid = speakerTracker.currentPartialId,
               let idx = segments.firstIndex(where: { $0.id == pid }),
               result.engine.hasPrefix("SFSpeech"), segments[idx].asrEngine.hasPrefix("SFSpeech"),
               segments[idx].absoluteStartMs != result.startMs {
                segments[idx].type = .final
                speakerTracker.commitAbandonedPartial(endMs: segments[idx].absoluteEndMs)
            }
            speakerTracker.handlePartial(result: result, in: &segments)
            // 实时译文：partial 也送翻译（协调器内节流+单飞+代次失效），
            // 英文会议不再等整句定稿 + qwen 推理完才出中文——之前"没有实时中文字幕"的结构性根因
            if currentPreset.needsTranslation,
               let pid = speakerTracker.currentPartialId {
                translationCoordinator.dispatchPartial(
                    text: text,
                    detectedLang: result.detectedLanguage,
                    segmentId: pid
                ) { [weak self] id, translated in
                    guard let self, let idx = self.segments.firstIndex(where: { $0.id == id }) else { return }
                    // 该段已转正则不回写——final 译文是权威，不能被迟到的 partial 译文覆盖
                    if self.segments[idx].type != .final {
                        self.segments[idx].translatedText = translated
                    }
                }
            }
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
        speakerCalibrated = true   // 视图摘掉"待回填"，按真实说话人重新分块
        log("pyannote 完成，识别到 \(Set(speakers.map(\.label)).count) 个说话人")
        if let meetingId = currentMeetingId {
            MeetingLibrary.shared.updateTranscript(meetingId: meetingId, fromASR: segments)
            MeetingLibrary.shared.markSpeakerCalibrated(meetingId)
            MeetingLibrary.shared.saveSpeakerTurns(meetingId: meetingId, turns: speakers) // ① 录音回填
            log("会议说话人标签已回填")
        }
    }

    /// 会议库「重试回填」入口：独立于录音会话的回填通道。
    /// 复用 expectedDiarizationPath 路径校验，防旧会话结果污染。
    func retryDiarization(forMeeting meetingId: UUID, audioPath: String) {
        guard !diarizationRetryInProgress else { return }
        retryMeetingId = meetingId
        diarizationRetryInProgress = true
        diarizationCompleted = false
        diarizationFailed = false
        retryGeneration += 1               // F-3: 新代次
        let gen = retryGeneration
        expectDiarization(for: audioPath)
        SpeakerKitService.shared.diarize(audioPath: audioPath)
        // D-3: 120s 超时防无限转圈；F-3: 比对代次防旧 Task 误判新回填
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000_000)
            await MainActor.run {
                guard let self, self.retryGeneration == gen,
                      self.diarizationRetryInProgress, !self.diarizationCompleted else { return }
                self.diarizationRetryInProgress = false
                self.diarizationFailed = true
                self.log("回填超时（120s），请检查声纹模型或重试")
            }
        }
    }

    /// 库内会议回填：bundle 转写 → 补结束时间 → 声纹匹配 → 写回 bundle。
    /// 录音会话的 applyDiarizationResult 操作的是内存 segments，此路径专供库内历史会议。
    private func applyRetryDiarization(_ speakers: [SpeakerTurn], toMeeting meetingId: UUID) {
        let lib = MeetingLibrary.shared
        let notes = lib.loadTranscript(meetingId: meetingId)
        guard !notes.isEmpty else { return }
        // NoteSegment 只存开始时间：结束取下一段开始，末段取会议时长
        let meetingEndMs = Int64(lib.meeting(id: meetingId)?.durationSeconds ?? 0) * 1000
        var segs: [TranscriptSegment] = notes.enumerated().map { i, n in
            let end = i + 1 < notes.count ? notes[i + 1].timestampMs : max(meetingEndMs, n.timestampMs)
            return TranscriptSegment(
                channel: .local, type: .final,
                absoluteStartMs: n.timestampMs, absoluteEndMs: end,
                originalText: n.originalText, translatedText: n.translatedText,
                speakerLabel: n.speaker, asrEngine: "diarization-retry"
            )
        }
        speakerTracker.applyDiarization(speakers: speakers, in: &segs)
        lib.updateTranscript(meetingId: meetingId, fromASR: segs)
        lib.markSpeakerCalibrated(meetingId)
        lib.saveSpeakerTurns(meetingId: meetingId, turns: speakers) // ② 重试回填
        log("重试回填完成：识别到 \(Set(speakers.map(\.label)).count) 个说话人，标签已写回会议")
        // D-3: 完成终态
        diarizationCompleted = true
        diarizationRetryInProgress = false
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await MainActor.run { self?.diarizationCompleted = false }
        }
    }

    /// 录音文件就绪后归档进当前会议 bundle，返回 bundle 内新路径。
    /// diarization 必须用新路径——文件已被移动，旧路径读不到。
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
        ensureWhisperLoaded()
    }
}
