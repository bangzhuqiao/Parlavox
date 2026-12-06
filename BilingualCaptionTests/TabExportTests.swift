// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
// UX-5：Tab 级复制/导出路由 + SRT 格式单测

import Testing
import Foundation
@testable import BilingualCaption

// MARK: - Mirror helpers

private func srtTime(_ ms: Int64) -> String { ExportManager.srtTime(ms) }

private func makeNote(text: String, translated: String? = nil) -> NoteSegment {
    NoteSegment(timestampMs: 1000, speaker: "A", originalText: text, translatedText: translated)
}

// MARK: - SRT 格式（修正①：≥2 单测）

@Suite("srtTime 格式")
struct SRTFormatTests {

    @Test("零毫秒 → 00:00:00,000")
    func zeroMs() {
        #expect(srtTime(0) == "00:00:00,000")
    }

    @Test("HH:MM:SS,mmm 格式正确（3661001ms = 1h1m1s001ms）")
    func fullFormat() {
        let ms: Int64 = 3_661_001
        #expect(srtTime(ms) == "01:01:01,001")
    }

    @Test("跨小时不溢出（90分钟）")
    func overHour() {
        let ms: Int64 = 90 * 60 * 1000  // 90min = 5400s
        #expect(srtTime(ms) == "01:30:00,000")
    }
}

@Suite("exportSRT 多段序号边界")
struct SRTMultiSegmentTests {

    @Test("3 段序号 1/2/3，第一行必须是 \"1\"（不从 0 开始）")
    func sequenceStartsAtOne() {
        let segs = (0..<3).map { i -> TranscriptSegment in
            TranscriptSegment(channel: .local, type: .final,
                              absoluteStartMs: Int64(i * 1000),
                              absoluteEndMs: Int64(i * 1000 + 500),
                              originalText: "段 \(i + 1)", translatedText: nil,
                              speakerLabel: "A", asrEngine: "test")
        }
        let srt = ExportManager.exportSRT(segments: segs)
        // 序号从 1 开始：第一行必须是 "1"，不能是 "0"
        let firstLine = srt.components(separatedBy: "\n").first ?? ""
        #expect(firstLine == "1")
        // 整个 SRT 应含 3 个序号块
        #expect(srt.contains("\n2\n"))
        #expect(srt.contains("\n3\n"))
    }

    @Test("段间双空行分隔")
    func doubleNewlineSeparator() {
        let segs = (0..<2).map { i -> TranscriptSegment in
            TranscriptSegment(channel: .local, type: .final,
                              absoluteStartMs: Int64(i * 1000), absoluteEndMs: Int64(i * 1000 + 500),
                              originalText: "text", translatedText: nil,
                              speakerLabel: "A", asrEngine: "test")
        }
        let srt = ExportManager.exportSRT(segments: segs)
        #expect(srt.contains("\n\n"))
    }
}

// MARK: - tabDisableReason 禁用逻辑（修正④）

private func makeMinimalMeeting(hasCorrected: Bool = false, hasSummary: Bool = false, hasAudio: Bool = false) -> Meeting {
    Meeting(dirName: "test", title: "Test", date: Date(), durationSeconds: 60,
            languageMode: "zh", hasAudio: hasAudio, hasSummary: hasSummary,
            hasCorrected: hasCorrected, source: "recording")
}

@Suite("tabDisableReason")
struct TabDisableReasonTests {

    @Test("校正版未校正 → 有原因文案")
    func correctedNotDone() {
        let m = makeMinimalMeeting(hasCorrected: false)
        #expect(tabDisableReason(tab: .corrected, meeting: m) != nil)
    }

    @Test("总结未生成 → 有原因文案")
    func summaryMissing() {
        let m = makeMinimalMeeting(hasSummary: false)
        #expect(tabDisableReason(tab: .summary, meeting: m) != nil)
    }

    @Test("音频缺失 → 有原因文案")
    func audioMissing() {
        let m = makeMinimalMeeting(hasAudio: false)
        #expect(tabDisableReason(tab: .audio, meeting: m) != nil)
    }

    @Test("校正版已完成 → nil（可用）")
    func correctedAvailable() {
        let m = makeMinimalMeeting(hasCorrected: true)
        #expect(tabDisableReason(tab: .corrected, meeting: m) == nil)
    }

    @Test("音频有文件 → nil（可用）")
    func audioAvailable() {
        let m = makeMinimalMeeting(hasAudio: true)
        #expect(tabDisableReason(tab: .audio, meeting: m) == nil)
    }
}

// MARK: - tabSRTText 路由

@Suite("tabSRTText")
@MainActor
struct TabSRTTextTests {

    @Test("音频 tab → nil（不支持 SRT）")
    func audioNoSRT() {
        let m = makeMinimalMeeting(hasAudio: true)
        #expect(tabSRTText(tab: .audio, meeting: m, library: .shared) == nil)
    }

    @Test("手记 tab → nil（不支持 SRT）")
    func noteNoSRT() {
        let m = makeMinimalMeeting()
        #expect(tabSRTText(tab: .note, meeting: m, library: .shared) == nil)
    }

    @Test("校正版未完成 → nil")
    func correctedNotDoneNoSRT() {
        let m = makeMinimalMeeting(hasCorrected: false)
        #expect(tabSRTText(tab: .corrected, meeting: m, library: .shared) == nil)
    }
}
