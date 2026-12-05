// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI

// MARK: - 演示模式纯函数（mirror 测试覆盖）

/// 译文优先，无译文回落原文（中英模式不翻译，演示时绝不能空白）
func demoRowText(original: String, translated: String?) -> String {
    if let t = translated, !t.isEmpty { return t }
    return original
}

/// 最近 1 条 final + 当前 partial（大字占空间）
func demoSlice(segments: [TranscriptSegment]) -> [TranscriptSegment] {
    let finals   = Array(segments.filter { $0.type == .final   }.suffix(1))
    let partials = Array(segments.filter { $0.type == .partial }.suffix(1))
    return finals + partials
}

struct FloatingSubtitleView: View {
    @ObservedObject var asrManager: ASREngineManager
    @ObservedObject private var settings = SettingsManager.shared

    // 标准模式：最近 2 条 final + 当前 partial（共最多 3 行）
    private var displaySegments: [TranscriptSegment] {
        let finals   = Array(asrManager.segments.filter { $0.type == .final   }.suffix(2))
        let partials = Array(asrManager.segments.filter { $0.type == .partial }.suffix(1))
        return finals + partials
    }

    var body: some View {
        Group {
            if settings.subtitleDemoMode { demoBody } else { standardBody }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.vertical, 6)
        .onChange(of: settings.subtitleDemoMode) { _, _ in
            FloatingSubtitlePanel.shared.applyDemoAppearance()
        }
    }

    // MARK: 标准模式（逐行搬入，零修改）

    @ViewBuilder private var standardBody: some View {
        VStack(alignment: .leading, spacing: 2) {
            if displaySegments.isEmpty {
                Text("等待说话…")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.35))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            } else {
                ForEach(displaySegments) { seg in
                    CompactSegmentRow(segment: seg)
                }
            }
        }
    }

    // MARK: 演示模式

    @ViewBuilder private var demoBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            let rows = demoSlice(segments: asrManager.segments)
            if rows.isEmpty {
                Text("等待说话…")
                    .font(.system(size: 20))
                    .foregroundColor(.white.opacity(0.4))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
            } else {
                ForEach(rows) { seg in
                    DemoSegmentRow(segment: seg)
                }
            }
        }
    }
}

struct CompactSegmentRow: View {
    let segment: TranscriptSegment
    private var isPartial: Bool { segment.type == .partial }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            // 原文（主行）
            Text(segment.originalText)
                .font(.system(size: 15, weight: isPartial ? .regular : .semibold))
                .italic(isPartial)
                .foregroundColor(isPartial ? .white.opacity(0.5) : .white)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            // 译文（次行，如有）
            if let t = segment.translatedText, !t.isEmpty {
                Text(t)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(isPartial ? 0.35 : 0.65))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            isPartial ? Color.clear : Color.white.opacity(0.06)
        )
    }
}

// MARK: - 演示模式行组件（CompactSegmentRow 一个字节都不改）

struct DemoSegmentRow: View {
    let segment: TranscriptSegment
    private var isPartial: Bool { segment.type == .partial }

    var body: some View {
        Text(demoRowText(original: segment.originalText, translated: segment.translatedText))
            .font(.system(size: 26, weight: .semibold))
            .italic(isPartial)
            .foregroundColor(.white.opacity(isPartial ? 0.55 : 1.0))
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
    }
}
