// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

// MARK: - 离线校正服务
//
// 与「声纹回填」的区别：回填只管"谁说的"（说话人标签），校正管"说了什么"（文本质量）。
// 实时转写用小模型（small 常驻），延迟优先；离线校正用已下载的最大模型（turbo 优先），
// 质量优先，按需手动触发——不是每场会议都值得跑。
//
// 一次点击完成两件事：大模型重转写 + 声纹分人，产出 bundle 内 corrected.json。
// 原始 transcript.json 不动（原料保留），校正版是独立产物。

@MainActor
final class OfflineCorrectionService: ObservableObject {
    static let shared = OfflineCorrectionService()
    private init() {}

    @Published private(set) var workingMeetingId: UUID?
    @Published private(set) var progress: Double = 0
    @Published private(set) var stageText = ""
    @Published var errorMessage: String?

    // MARK: - 模型选择

    /// WhisperKit 模型缓存目录（与 SettingsView.isCached 判定路径一致）
    private static var modelBase: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("huggingface/models/argmaxinc/whisperkit-coreml")
    }

    private func isDownloaded(_ modelId: String) -> Bool {
        let recorded = UserDefaults.standard.stringArray(forKey: SettingsKey.downloadedWhisperModels.rawValue) ?? []
        if recorded.contains(modelId) { return true }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: Self.modelBase.appendingPathComponent(modelId).path,
                                              isDirectory: &isDir) && isDir.boolValue
    }

    /// 校正用的最佳已下载模型：质量优先（turbo 精简 > turbo 完整 > v3 精简），
    /// 都没下载就退回用户当前选择的模型（通常是 small）。不触发任何下载。
    var bestAvailableModelId: String {
        let preference = [
            "openai_whisper-large-v3-v20240930_turbo_632MB",
            "openai_whisper-large-v3_turbo",
            "openai_whisper-large-v3-v20240930_626MB",
        ]
        for id in preference where isDownloaded(id) { return id }
        return UserDefaults.standard.string(forKey: SettingsKey.whisperModelId.rawValue)
            ?? "openai_whisper-small"
    }

    var bestAvailableModelDisplayName: String {
        switch bestAvailableModelId {
        case "openai_whisper-large-v3-v20240930_turbo_632MB": return "Large-v3-turbo（精简）"
        case "openai_whisper-large-v3_turbo":                return "Large-v3-turbo（完整）"
        case "openai_whisper-large-v3-v20240930_626MB":      return "Large-v3（精简）"
        case "openai_whisper-small":                         return "Small"
        default:                                             return bestAvailableModelId
        }
    }

    // MARK: - 生成

    /// 对会议音频做大模型重转写 + 声纹分人，写入 corrected.json。
    /// 调用方保证 meeting.hasAudio；进行中重复调用直接忽略。
    func generateCorrected(for meeting: Meeting) async {
        guard workingMeetingId == nil else { return }
        let audioPath = MeetingLibrary.shared.audioURL(meeting).path
        guard FileManager.default.fileExists(atPath: audioPath) else {
            errorMessage = "音频文件不存在"
            return
        }
        workingMeetingId = meeting.id
        progress = 0
        errorMessage = nil
        defer { workingMeetingId = nil }

        do {
            // 1. 音频 → 16kHz 样本
            stageText = "读取音频…"
            let (samples, totalSec) = try await AudioFileLoader.load16kHz(url: URL(fileURLWithPath: audioPath))

            // 2. 加载校正专用引擎实例（不动实时链路的引擎）
            let modelId = bestAvailableModelId
            stageText = "加载模型 \(bestAvailableModelDisplayName)…"
            let engine = WhisperKitEngine(modelName: modelId, language: asrLanguage(for: meeting))
            try await engine.start()

            // 3. 30 秒分块转写
            let chunkSamples = 16000 * 30
            let totalChunks = max(1, Int(ceil(Double(samples.count) / Double(chunkSamples))))
            var segs: [TranscriptSegment] = []
            for i in 0..<totalChunks {
                stageText = "转写中 \(i + 1)/\(totalChunks)…"
                let startIdx = i * chunkSamples
                let endIdx = min(startIdx + chunkSamples, samples.count)
                let chunk = Array(samples[startIdx..<endIdx])
                let text = try await engine.transcribeAudio(chunk, language: asrLanguage(for: meeting))
                if !text.isEmpty {
                    segs.append(TranscriptSegment(
                        channel: .local, type: .final,
                        absoluteStartMs: Int64(Double(startIdx) / 16000.0 * 1000),
                        absoluteEndMs: Int64(min(Double(endIdx) / 16000.0, totalSec) * 1000),
                        originalText: text, asrEngine: "correction[\(modelId)]"
                    ))
                }
                progress = Double(i + 1) / Double(totalChunks + 1)
            }
            guard !segs.isEmpty else {
                errorMessage = "识别结果为空"
                return
            }

            // 4. 声纹分人（SpeakerKit 就绪时；未就绪则跳过，校正文本仍然保留）
            if SpeakerKitService.shared.isReady {
                stageText = "声纹分人中…"
                if let turns = await diarizeOneShot(audioPath: audioPath), !turns.isEmpty {
                    SpeakerTracker().applyDiarization(speakers: turns, in: &segs)
                    MeetingLibrary.shared.saveSpeakerTurns(meetingId: meeting.id, turns: turns) // ③ 离线校正
                } else {
                    NSLog("[Parlavox] 离线校正：声纹分人失败，保留原文本")
                }
            }
            progress = 1.0

            // 5. 写回 bundle（ corrected.json，不动原始转写）
            MeetingLibrary.shared.saveCorrected(meetingId: meeting.id,
                                                segments: MeetingLibrary.noteSegments(from: segs))
            stageText = "完成"
        } catch {
            errorMessage = "校正失败: \(error.localizedDescription)"
            NSLog("[Parlavox] 离线校正失败: %@", error.localizedDescription)
        }
    }

    /// 会议语言模式 → Whisper 语言码（languageMode 是显示串："中文"/"中英"/"英文"等）
    private func asrLanguage(for meeting: Meeting) -> String {
        if meeting.languageMode.contains("英") && !meeting.languageMode.contains("中") { return "en" }
        if meeting.languageMode.contains("中") { return "zh" }
        return ""   // 自动检测
    }

    /// SpeakerKit 一次性分离：结果走一次性回调，不碰录音会话的全局路由（红线保护）
    private func diarizeOneShot(audioPath: String) async -> [SpeakerTurn]? {
        await withCheckedContinuation { cont in
            SpeakerKitService.shared.diarize(audioPath: audioPath) { turns in
                cont.resume(returning: turns)
            }
        }
    }
}
