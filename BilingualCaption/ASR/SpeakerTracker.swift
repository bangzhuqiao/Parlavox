// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

/// 说话人追踪：管理 partial/final 段插入、换人判断、diarization 结果回填。
/// @MainActor——所有 segments 操作与 ASREngineManager 在同一 actor 上。
@MainActor
final class SpeakerTracker {

    // MARK: - State

    private(set) var currentSpeaker: String = "Speaker A"
    private(set) var currentPartialId: UUID?
    private(set) var lastFinalEndMs: Int64 = 0

    private let speakerNames = ["Speaker A", "Speaker B", "Speaker C", "Speaker D"]
    private var currentSpeakerIndex = 0 {
        didSet {
            currentSpeaker = speakerNames[currentSpeakerIndex % speakerNames.count]
            onSpeakerChanged?(currentSpeaker)
        }
    }

    // ASREngineManager 注入，当 currentSpeaker 变化时更新 @Published 属性
    var onSpeakerChanged: ((String) -> Void)?

    // MARK: - Config（从 SettingsManager / UserDefaults 实时读取）

    private var pauseThresholdMs: Int64 { Int64(SettingsManager.shared.speakerPauseMs) }
    private var identificationEnabled: Bool {
        UserDefaults.standard.object(forKey: SettingsKey.speakerIdentification.rawValue) as? Bool ?? true
    }

    // MARK: - Lifecycle

    func reset() {
        currentSpeakerIndex = 0
        currentSpeaker = speakerNames[0]
        currentPartialId = nil
        lastFinalEndMs = 0
    }

    func advance() {
        currentSpeakerIndex += 1
    }

    /// SF 开始新一句但旧句没等到 final 时，管理器将旧句转正后通知 tracker 更新 lastFinalEndMs
    func commitAbandonedPartial(endMs: Int64) {
        lastFinalEndMs = endMs
        currentPartialId = nil
    }

    // MARK: - Segment Handling

    /// 处理 partial 结果：更新已有 partial 段文本，或新建 partial 段。
    func handlePartial(result: ASRResult, in segments: inout [TranscriptSegment]) {
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        if let pid = currentPartialId, let idx = segments.firstIndex(where: { $0.id == pid }) {
            segments[idx].originalText = text
            segments[idx].absoluteEndMs = result.endMs
        } else {
            let gap = result.startMs - lastFinalEndMs
            // Whisper partial 不触发换人：帧驱动时间轴与 SF 墙钟不同步，
            // 双引擎 partial 交错会造成误判；换人只由 SF 路径触发
            if !result.engine.hasPrefix("WhisperKit"),
               identificationEnabled && lastFinalEndMs > 0 && gap > pauseThresholdMs {
                currentSpeakerIndex += 1
            }
            var seg = TranscriptSegment(
                channel: result.channel, type: .partial,
                absoluteStartMs: result.startMs, absoluteEndMs: result.endMs,
                originalText: text, asrEngine: result.engine
            )
            seg.speakerLabel = currentSpeaker
            currentPartialId = seg.id
            segments.append(seg)
        }
    }

    /// 处理 final 结果：提升已有 partial 段，或新建 final 段。
    /// 返回落地段的 UUID，供翻译协调器使用。
    @discardableResult
    func handleFinal(result: ASRResult, in segments: inout [TranscriptSegment]) -> UUID {
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)

        let segId: UUID
        if let pid = currentPartialId, let idx = segments.firstIndex(where: { $0.id == pid }) {
            segments[idx].originalText = text
            segments[idx].type = .final
            segments[idx].absoluteEndMs = result.endMs
            segments[idx].asrEngine = result.engine
            segId = segments[idx].id
        } else {
            let gap = result.startMs - lastFinalEndMs
            if identificationEnabled && lastFinalEndMs > 0 && gap > pauseThresholdMs {
                currentSpeakerIndex += 1
            }
            var seg = TranscriptSegment(
                channel: result.channel, type: .final,
                absoluteStartMs: result.startMs, absoluteEndMs: result.endMs,
                originalText: text, asrEngine: result.engine
            )
            seg.speakerLabel = identificationEnabled ? currentSpeaker : "Speaker A"
            segId = seg.id
            segments.append(seg)
        }

        lastFinalEndMs = result.endMs
        currentPartialId = nil
        return segId
    }

    // MARK: - Diarization

    /// pyannote 结果到达后，按时间重叠最大原则回填 final 段的说话人标签。
    func applyDiarization(speakers: [SpeakerTurn], in segments: inout [TranscriptSegment]) {
        for i in segments.indices where segments[i].type == .final {
            let start = Double(segments[i].absoluteStartMs) / 1000.0
            let end   = Double(segments[i].absoluteEndMs)   / 1000.0
            if let best = speakers.max(by: { a, b in overlap(a, s: start, e: end) < overlap(b, s: start, e: end) }) {
                segments[i].speakerLabel = best.label.replacingOccurrences(of: "SPEAKER_", with: "Speaker ")
            }
        }
    }

    private func overlap(_ turn: SpeakerTurn, s: Double, e: Double) -> Double {
        max(0, min(turn.end, e) - max(turn.start, s))
    }
}
