import SwiftUI

final class SubtitleScrollViewState: ObservableObject {
    var userScrolled = false
    var lastFinalId: UUID?
}

struct SubtitleScrollView: View {
    let segments: [TranscriptSegment]
    @StateObject private var scrollState = SubtitleScrollViewState()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(segments) { seg in
                        SubtitleSegmentRow(segment: seg)
                            .id(seg.id)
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
            // 最后一行的文字在变长（partial 更新 / 译文回填）时也要跟着滚到底
            .onChange(of: (segments.last?.originalText.count ?? 0) + (segments.last?.translatedText?.count ?? 0)) { _, _ in
                if !scrollState.userScrolled { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .simultaneousGesture(
                DragGesture().onChanged { _ in scrollState.userScrolled = true }
            )
            .onTapGesture { scrollState.userScrolled = false }
        }
    }
}

struct SubtitleSegmentRow: View {
    let segment: TranscriptSegment
    private let isPartial: Bool

    init(segment: TranscriptSegment) {
        self.segment = segment
        isPartial = segment.type == .partial
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(channelColor)
                    .frame(width: 8, height: 8)
                Text(segment.displaySpeaker)
                    .font(.caption.bold())
                    .foregroundColor(channelColor)
                Text(segment.displayTimestamp)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                if isPartial {
                    Text("识别中…")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .italic()
                }
                Spacer()
            }

            Text(segment.originalText)
                .font(.body)
                .italic(isPartial)
                .foregroundColor(isPartial ? .secondary : .primary)
                .animation(.easeInOut(duration: 0.15), value: segment.originalText)

            if let translated = segment.translatedText, !translated.isEmpty {
                Text(translated)
                    .font(.body)
                    .foregroundColor(isPartial ? .secondary.opacity(0.7) : .secondary)
                    .italic(isPartial)
                    .animation(.easeInOut(duration: 0.15), value: translated)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isPartial ? Color.secondary.opacity(0.05) : Color.secondary.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(channelColor.opacity(isPartial ? 0.1 : 0.2), lineWidth: 1)
        )
    }

    private var channelColor: Color {
        segment.channel == .local ? .blue : .green
    }
}
