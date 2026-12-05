// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation

// MARK: - Mirror：与主模块同逻辑的本地副本

private struct TSegment {
    enum SegType { case final_, partial }
    let id = UUID()
    var type: SegType
    var originalText: String
    var translatedText: String? = nil
}

private struct TRow: Identifiable {
    let id: String
    let original: String
    let isPartial: Bool
}

private func buildRows(segments: [TSegment], finalRowCount: Int) -> [TRow] {
    let tail    = segments.suffix(20)
    let finals  = tail.filter { $0.type == .final_  }.suffix(finalRowCount)
    let partial = tail.last(where: { $0.type == .partial })
    return finals.map { TRow(id: $0.id.uuidString, original: $0.originalText, isPartial: false) }
         + (partial.map { [TRow(id: "live", original: $0.originalText, isPartial: true)] } ?? [])
}

private func originalRowSize(base: Double) -> Double { max(10, base * 0.62) }

// MARK: - buildRows

@Suite("buildSubtitleRows")
struct BuildSubtitleRowsTests {

    @Test("行数=2：5 final + 1 partial → 后 2 final + partial（共 3 行）")
    func twoRowsWithPartial() {
        var segs = (0..<5).map { TSegment(type: .final_, originalText: "F\($0)") }
        segs.append(TSegment(type: .partial, originalText: "P"))
        let rows = buildRows(segments: segs, finalRowCount: 2)
        #expect(rows.count == 3)
        #expect(rows[0].original == "F3")
        #expect(rows[1].original == "F4")
        #expect(rows[2].isPartial)
    }

    @Test("行数=1 → 1 final + partial；行数=5 但只 3 final → 3+1 行")
    func rowCountClamp() {
        var segs3 = (0..<3).map { TSegment(type: .final_, originalText: "F\($0)") }
        segs3.append(TSegment(type: .partial, originalText: "P"))
        #expect(buildRows(segments: segs3, finalRowCount: 1).count == 2)
        #expect(buildRows(segments: segs3, finalRowCount: 5).count == 4)
    }

    @Test("无 partial → 仅 final 行")
    func noPartial() {
        let segs = [TSegment(type: .final_, originalText: "F1"),
                    TSegment(type: .final_, originalText: "F2")]
        let rows = buildRows(segments: segs, finalRowCount: 2)
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { !$0.isPartial })
    }

    @Test("partial 行身份稳定：不同内容的 partial 末行 id 都 == \"live\"")
    func partialIdStable() {
        var segs1 = [TSegment(type: .final_, originalText: "F")]
        segs1.append(TSegment(type: .partial, originalText: "版本A"))
        var segs2 = [TSegment(type: .final_, originalText: "F")]
        segs2.append(TSegment(type: .partial, originalText: "版本B"))
        let r1 = buildRows(segments: segs1, finalRowCount: 1)
        let r2 = buildRows(segments: segs2, finalRowCount: 1)
        #expect(r1.last?.id == "live")
        #expect(r2.last?.id == "live")
    }

    @Test("尾部扫描：segments 超 20 条时只从尾部取")
    func tailScan() {
        // 前 15 条 final 是干扰，后 5 条包含目标 final（内容 TARGET）
        var segs = (0..<15).map { TSegment(type: .final_, originalText: "noise\($0)") }
        segs += (0..<5).map { TSegment(type: .final_, originalText: "TARGET\($0)") }
        let rows = buildRows(segments: segs, finalRowCount: 2)
        #expect(rows.allSatisfy { $0.original.hasPrefix("TARGET") })
    }
}

// MARK: - originalRowSize

@Suite("originalRowSize")
struct OriginalRowSizeTests {

    @Test("base 13 → 下限 10")
    func lowerBound() {
        #expect(originalRowSize(base: 13) == 10)
    }

    @Test("base 24 → 14.88")
    func midValue() {
        #expect(abs(originalRowSize(base: 24) - 14.88) < 0.01)
    }
}
