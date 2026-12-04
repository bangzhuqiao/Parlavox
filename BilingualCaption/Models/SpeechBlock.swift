// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

/// 讲话块：连续同一说话人的若干 ASR 段在**显示层**的合并单元。
///
/// 设计要点：
/// - 数据层仍以 TranscriptSegment 为准——翻译映射、笔记、导出、声纹回填全部不变；
/// - 块是纯派生数据，segments 一变就重新分组。会后声纹回填 speakerLabel 后，
///   这里自动按真实说话人重新分块，视图自然重排，无需额外接线；
/// - 实时阶段 speakerLabel 来自 SpeakerTracker 的停顿启发式（近似换人），
///   声道切换（我↔对方）和手动"换人"按钮也会自然形成块边界。
struct SpeechBlock: Identifiable, Equatable {
    /// 稳定 id = 首个子段 id：partial 在块尾生长时块 id 不变，列表不跳动
    let id: UUID
    let speaker: String
    let channel: ChannelType
    let startMs: Int64
    var segments: [TranscriptSegment]

    var isPartial: Bool { segments.last?.type == .partial }

    var originalText: String {
        segments.map(\.originalText).reduce("", SpeechBlock.join)
    }

    /// 块内各子段译文按序拼接（未翻出的段跳过）
    var translatedText: String? {
        let parts = segments.compactMap(\.translatedText).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return parts.reduce("", SpeechBlock.join)
    }

    var displayTimestamp: String {
        let totalSec = Int(max(0, startMs) / 1000)
        let h = totalSec / 3600
        let m = (totalSec % 3600) / 60
        let s = totalSec % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }

    /// 段间拼接：任一端是 CJK 就直接相连，否则补空格（英文单词不能粘一起）
    static func join(_ a: String, _ b: String) -> String {
        guard let last = a.last, let first = b.first else { return a + b }
        if isCJK(last) || isCJK(first) { return a + b }
        return a + " " + b
    }

    private static func isCJK(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { s in
            (0x4E00...0x9FFF).contains(s.value) ||    // CJK 统一表意文字
            (0x3000...0x303F).contains(s.value) ||    // 中文标点（。，、？！）
            (0xFF00...0xFFEF).contains(s.value)       // 全角字符
        }
    }
}

extension Array where Element == TranscriptSegment {
    /// 把相邻且"显示说话人 + 声道"都相同的段合并成讲话块。
    /// 分组键用 displaySpeaker 而非 speakerLabel：关闭说话人识别时 label 为 nil，
    /// 此时自然退化为按"我/对方"（声道）分块，依然成立。
    func groupedBySpeaker() -> [SpeechBlock] {
        var blocks: [SpeechBlock] = []
        for seg in self {
            let speaker = seg.displaySpeaker
            if let last = blocks.last,
               last.speaker == speaker, last.channel == seg.channel {
                blocks[blocks.count - 1].segments.append(seg)
            } else {
                blocks.append(SpeechBlock(
                    id: seg.id,
                    speaker: speaker,
                    channel: seg.channel,
                    startMs: seg.absoluteStartMs,
                    segments: [seg]
                ))
            }
        }
        return blocks
    }
}
