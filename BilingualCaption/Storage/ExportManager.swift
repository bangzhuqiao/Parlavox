// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

final class ExportManager {

    static func exportMarkdown(segments: [TranscriptSegment], sessionTitle: String) -> String {
        var md = "# \(sessionTitle)\n\n"
        md += "> 导出时间：\(DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short))\n\n---\n\n"
        for seg in segments where seg.type == .final {
            let speaker = seg.speakerLabel ?? "Speaker"
            md += "**\(speaker)** | \(seg.displayTimestamp)\n\n"
            md += "\(seg.originalText)\n\n"
            if let t = seg.translatedText, !t.isEmpty { md += "> \(t)\n\n" }
        }
        return md
    }

    static func exportSRT(segments: [TranscriptSegment]) -> String {
        var srt = ""
        let finals = segments.filter { $0.type == .final }
        for (i, seg) in finals.enumerated() {
            srt += "\(i + 1)\n"
            srt += "\(srtTime(seg.absoluteStartMs)) --> \(srtTime(seg.absoluteEndMs))\n"
            srt += seg.originalText
            if let t = seg.translatedText, !t.isEmpty { srt += "\n\(t)" }
            srt += "\n\n"
        }
        return srt
    }

    static func exportCSV(segments: [TranscriptSegment]) -> String {
        var csv = "Index,Speaker,Start,End,Original,Translation\n"
        for (i, seg) in segments.filter({ $0.type == .final }).enumerated() {
            let orig = seg.originalText.replacingOccurrences(of: "\"", with: "\"\"")
            let trans = (seg.translatedText ?? "").replacingOccurrences(of: "\"", with: "\"\"")
            csv += "\(i+1),\"\(seg.speakerLabel ?? "Speaker")\",\(seg.absoluteStartMs),\(seg.absoluteEndMs),\"\(orig)\",\"\(trans)\"\n"
        }
        return csv
    }

    static func saveToTemp(_ content: String, name: String) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static func srtTime(_ ms: Int64) -> String {   // internal（非 private）供 mirror 测试
        let t = max(0, ms)
        let h = t / 3_600_000; let m = (t % 3_600_000) / 60_000
        let s = (t % 60_000) / 1_000; let ms2 = t % 1_000
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms2)
    }
}
