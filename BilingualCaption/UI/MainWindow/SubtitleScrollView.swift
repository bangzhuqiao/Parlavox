// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI

final class SubtitleScrollViewState: ObservableObject {
    var userScrolled = false
    var lastFinalId: UUID?
}

struct SubtitleScrollView: View {
    let segments: [TranscriptSegment]
    /// 声纹是否已回填（会后 true）：未回填时说话人标签来自停顿启发式，行头标注"待校准"
    var calibrated: Bool = false
    /// 空状态文案据此区分：录音中="正在聆听"，空闲=引导开始
    var isRecording: Bool = false
    @StateObject private var scrollState = SubtitleScrollViewState()

    /// 显示层派生：连续同说话人的段合并成讲话块（一人一段，换人才起新行）
    private var blocks: [SpeechBlock] { segments.groupedBySpeaker() }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if blocks.isEmpty {
                // 空状态：白屏会让用户怀疑"是不是没跑起来"，给明确的状态与下一步指引
                VStack(spacing: 10) {
                    Image(systemName: isRecording ? "waveform" : "text.bubble")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text(isRecording ? "正在聆听…" : "还没有字幕")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(isRecording ? "说话后字幕会实时出现在这里" : "在上方选择会议类型开始录制")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(blocks) { block in
                            SpeechBlockRow(block: block, calibrated: calibrated)
                                .id(block.id)
                                .transition(.asymmetric(
                                    insertion: .move(edge: .bottom).combined(with: .opacity),
                                    removal: .opacity
                                ))
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .onChange(of: segments.count) { _, _ in
                    if !scrollState.userScrolled {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                    }
                    if let last = segments.last(where: { $0.type == .final }),
                       last.id != scrollState.lastFinalId {
                        scrollState.lastFinalId = last.id
                        scrollState.userScrolled = false
                    }
                }
                .onChange(of: (segments.last?.originalText.count ?? 0) + (segments.last?.translatedText?.count ?? 0)) { _, _ in
                    if !scrollState.userScrolled { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .simultaneousGesture(
                    DragGesture().onChanged { _ in scrollState.userScrolled = true }
                )
                // "回到底部"按钮点击时滚回底部
                .onChange(of: scrollState.userScrolled) { _, scrolled in
                    if !scrolled {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                    }
                }
            }

            // "回到底部"浮动按钮（用户向上滚动后出现）
            if scrollState.userScrolled {
                Button(action: { scrollState.userScrolled = false }) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.primary)
                        .frame(width: 32, height: 32)
                        .background(.regularMaterial, in: Circle())
                        .shadow(radius: 2)
                }
                .buttonStyle(.plain)
                .padding(12)
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
                .animation(.easeInOut(duration: 0.2), value: scrollState.userScrolled)
            }
        }
    }
}

/// 讲话块行：一个人的连续发言渲染为一个段落块（头部：说话人 + 起始时间 + 状态徽标）。
/// partial 在块尾生长时只通过"识别中…"徽标和浅底色提示，正文不整段斜体——
/// 块内已转正的句子不该被尾部预览带成斜体。
struct SpeechBlockRow: View {
    let block: SpeechBlock
    var calibrated: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(channelColor)
                    .frame(width: 8, height: 8)
                Text(block.speaker)
                    .font(.caption.bold())
                    .foregroundColor(channelColor)
                // 实时标签来自停顿启发式而非声纹，如实标注；会后声纹回填后消失
                if !calibrated, block.speaker.hasPrefix("Speaker") {
                    Text("待校准")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                Text(block.displayTimestamp)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                if block.isPartial {
                    Text("识别中…")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .italic()
                }
                Spacer()
            }

            Text(block.originalText)
                .font(.body)
                .animation(.easeInOut(duration: 0.15), value: block.originalText)

            if let translated = block.translatedText, !translated.isEmpty {
                Text(translated)
                    .font(.body)
                    .foregroundColor(.secondary)
                    .animation(.easeInOut(duration: 0.15), value: translated)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(block.isPartial ? Color.secondary.opacity(0.05) : Color.secondary.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(channelColor.opacity(block.isPartial ? 0.1 : 0.2), lineWidth: 1)
        )
        .overlay(alignment: .leading) {
            // 左侧 3px 色条：说话人固定颜色，长会多人时快速区分
            RoundedRectangle(cornerRadius: 8)
                .fill(channelColor.opacity(block.isPartial ? 0.4 : 0.75))
                .frame(width: 3)
        }
    }

    // 确定性哈希：用 unicode scalar 值计算，不用 hashValue（进程间随机化）
    private var channelColor: Color { Self.speakerColor(block.speaker) }

    private static func speakerColor(_ speaker: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.22, green: 0.33, blue: 0.75), // 钴蓝
            Color(red: 0.15, green: 0.50, blue: 0.38), // 翡翠
            Color(red: 0.78, green: 0.52, blue: 0.12), // 琥珀
            Color(red: 0.55, green: 0.28, blue: 0.72), // 紫
            Color(red: 0.68, green: 0.14, blue: 0.26), // 茜红
        ]
        let h = speaker.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(h) % palette.count]
    }
}
