// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI

// MARK: - 行模型与纯函数（mirror 测试覆盖）

/// 行模型：final 用段 id，partial 恒为 "live"
/// 身份稳定是 partial 不跳帧的关键——旧版每次 partial 更新都重建视图导致闪烁，
/// "live" 固定 id 让 SwiftUI 原地刷新文本而非销毁重建
struct SubtitleRow: Identifiable {
    let id: String
    let original: String
    let translated: String?
    let isPartial: Bool
}

/// 只扫尾部 20 段（长会议 O(1)），取最近 finalRowCount 条 final + 当前 partial
func buildSubtitleRows(segments: [TranscriptSegment], finalRowCount: Int) -> [SubtitleRow] {
    let tail     = segments.suffix(20)
    let finals   = tail.filter { $0.type == .final }.suffix(finalRowCount)
    let partial  = tail.last(where: { $0.type == .partial })
    return finals.map {
        SubtitleRow(id: $0.id.uuidString, original: $0.originalText, translated: $0.translatedText, isPartial: false)
    } + (partial.map {
        [SubtitleRow(id: "live", original: $0.originalText, translated: $0.translatedText, isPartial: true)]
    } ?? [])
}

/// 原文小行字号：主行的 62%，下限 10pt
func originalRowSize(base: Double) -> Double { max(10, base * 0.62) }

// MARK: - 主视图

struct FloatingSubtitleView: View {
    @ObservedObject var asrManager: ASREngineManager
    @ObservedObject private var settings = SettingsManager.shared

    private var rows: [SubtitleRow] {
        buildSubtitleRows(segments: asrManager.segments, finalRowCount: Int(settings.subtitleRowCount))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if rows.isEmpty {
                Text("等待说话…")
                    .font(.system(size: 14))
                    .foregroundColor(.white.opacity(0.35))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            } else {
                ForEach(rows) { row in
                    SubtitleRowView(row: row,
                                   baseSize: settings.subtitleFontSize,
                                   fontName: settings.subtitleFontName)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.vertical, 6)
        // 新段进入/旧段退出平滑过渡（0.22s）——rows.id 列表变化触发动画
        .animation(.easeInOut(duration: 0.22), value: rows.map(\.id))
        .onChange(of: settings.subtitleLocked) { _, _ in
            FloatingSubtitlePanel.shared.applyInteractionSettings()
        }
        .onChange(of: settings.subtitleClickThrough) { _, _ in
            FloatingSubtitlePanel.shared.applyInteractionSettings()
        }
    }
}

// MARK: - 行视图

struct SubtitleRowView: View {
    let row: SubtitleRow
    let baseSize: Double
    let fontName: String

    private var smallSize: Double { originalRowSize(base: baseSize) }
    private var opacity: Double { row.isPartial ? 0.60 : 1.0 }
    private var smallOpacity: Double { row.isPartial ? 0.35 : 0.50 }

    private func makeFont(size: Double, weight: Font.Weight) -> Font {
        fontName.isEmpty
            ? .system(size: size, weight: weight)
            : .custom(fontName, size: size).weight(weight)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let t = row.translated, !t.isEmpty {
                // 有译文：原文小字在上 + 译文大字在下
                Text(row.original)
                    .font(makeFont(size: smallSize, weight: .regular))
                    .italic(row.isPartial)
                    .foregroundColor(.white.opacity(smallOpacity))
                    .lineLimit(1)

                Text(t)
                    .font(makeFont(size: baseSize, weight: .semibold))
                    .italic(row.isPartial)
                    .foregroundColor(.white.opacity(opacity))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                // 无译文（中英模式）：原文直接大字，不缩小
                Text(row.original)
                    .font(makeFont(size: baseSize, weight: .semibold))
                    .italic(row.isPartial)
                    .foregroundColor(.white.opacity(opacity))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(row.isPartial ? Color.clear : Color.white.opacity(0.06))
    }
}
