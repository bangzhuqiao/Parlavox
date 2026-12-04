// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI

struct FloatingSubtitleView: View {
    @ObservedObject var asrManager: ASREngineManager

    // 最近 2 条 final + 当前 partial（共最多 3 行）
    private var displaySegments: [TranscriptSegment] {
        let finals = Array(asrManager.segments.filter { $0.type == .final }.suffix(2))
        let partials = Array(asrManager.segments.filter { $0.type == .partial }.suffix(1))
        return finals + partials
    }

    var body: some View {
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.vertical, 6)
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
