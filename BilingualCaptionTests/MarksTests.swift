// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation

// MARK: - Mirror types

private struct TMark: Equatable {
    var id: UUID = UUID()
    var timestampMs: Int64
    var note: String = ""

    var displayTimestamp: String {
        let s = Int(max(0, timestampMs) / 1000)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0
            ? "\(h):\(String(format: "%02d", m)):\(String(format: "%02d", sec))"
            : String(format: "%02d:%02d", m, sec)
    }
}

private struct TSegment {
    let timestampMs: Int64
    let text: String
}

private enum TItem: Equatable {
    case segment(Int, TSegment)
    case mark(TMark)

    static func == (lhs: TItem, rhs: TItem) -> Bool {
        switch (lhs, rhs) {
        case (.segment(let li, _), .segment(let ri, _)): return li == ri
        case (.mark(let lm), .mark(let rm)): return lm.id == rm.id
        default: return false
        }
    }
}

private func interleave(segments: [TSegment], marks: [TMark]) -> [TItem] {
    let sorted = marks.sorted { $0.timestampMs < $1.timestampMs }
    var result: [TItem] = []
    var mi = 0
    for (si, seg) in segments.enumerated() {
        while mi < sorted.count && sorted[mi].timestampMs <= seg.timestampMs {
            result.append(.mark(sorted[mi])); mi += 1
        }
        result.append(.segment(si, seg))
    }
    while mi < sorted.count { result.append(.mark(sorted[mi])); mi += 1 }
    return result
}

// MARK: - 1. interleave 基本行为

@Suite("interleaveMarks")
struct InterleaveTests {

    @Test("空标记：原样返回段序列")
    func emptyMarks() {
        let segs = [TSegment(timestampMs: 1000, text: "A"),
                    TSegment(timestampMs: 2000, text: "B")]
        let result = interleave(segments: segs, marks: [])
        #expect(result.count == 2)
        if case .segment(0, _) = result[0] {} else { Issue.record("第一项应为段 0") }
        if case .segment(1, _) = result[1] {} else { Issue.record("第二项应为段 1") }
    }

    @Test("标记落在两段之间")
    func markBetweenSegments() {
        let segs = [TSegment(timestampMs: 1000, text: "A"),
                    TSegment(timestampMs: 3000, text: "B")]
        let mark = TMark(timestampMs: 2000)
        let result = interleave(segments: segs, marks: [mark])
        #expect(result.count == 3)
        if case .segment(0, _) = result[0] {} else { Issue.record("期望段 0") }
        if case .mark = result[1] {} else { Issue.record("期望标记") }
        if case .segment(1, _) = result[2] {} else { Issue.record("期望段 1") }
    }

    @Test("标记落在最前（早于所有段）")
    func markBeforeAllSegments() {
        let segs = [TSegment(timestampMs: 5000, text: "A")]
        let mark = TMark(timestampMs: 1000)
        let result = interleave(segments: segs, marks: [mark])
        #expect(result.count == 2)
        if case .mark = result[0] {} else { Issue.record("标记应在最前") }
    }

    @Test("标记落在最后（晚于所有段）")
    func markAfterAllSegments() {
        let segs = [TSegment(timestampMs: 1000, text: "A")]
        let mark = TMark(timestampMs: 9000)
        let result = interleave(segments: segs, marks: [mark])
        #expect(result.count == 2)
        if case .mark = result[1] {} else { Issue.record("标记应在最后") }
    }

    @Test("同毫秒时标记排在段前")
    func sameTimestampMarkFirst() {
        let segs = [TSegment(timestampMs: 1000, text: "A")]
        let mark = TMark(timestampMs: 1000)
        let result = interleave(segments: segs, marks: [mark])
        #expect(result.count == 2)
        if case .mark = result[0] {} else { Issue.record("同毫秒时标记应在段前") }
    }
}

// MARK: - 2. 下标保序（搜索锚点回归）

@Suite("interleave 下标保序")
struct InterleaveIndexTests {

    @Test("交织输出中段的下标与输入数组一致")
    func segmentIndicesPreserved() {
        let segs = [TSegment(timestampMs: 1000, text: "A"),
                    TSegment(timestampMs: 3000, text: "B"),
                    TSegment(timestampMs: 5000, text: "C")]
        let marks = [TMark(timestampMs: 2000), TMark(timestampMs: 4000)]
        let result = interleave(segments: segs, marks: marks)

        var segIdx = 0
        for item in result {
            if case .segment(let i, _) = item {
                #expect(i == segIdx, "段下标应为 \(segIdx)，实际 \(i)")
                segIdx += 1
            }
        }
        #expect(segIdx == 3)
    }
}

// MARK: - 3. marksCount 语义

@Suite("marksCount 计数")
struct MarksCountTests {

    private class MockLibrary {
        var marks: [TMark] = []
        var count: Int { marks.count }

        func add(ts: Int64) -> TMark {
            let m = TMark(timestampMs: ts)
            marks.append(m)
            return m
        }
        func delete(id: UUID) { marks.removeAll { $0.id == id } }
    }

    @Test("add 后计数 +1")
    func addIncrements() {
        let lib = MockLibrary()
        #expect(lib.count == 0)
        _ = lib.add(ts: 1000)
        #expect(lib.count == 1)
        _ = lib.add(ts: 2000)
        #expect(lib.count == 2)
    }

    @Test("delete 后计数 -1")
    func deleteDecrements() {
        let lib = MockLibrary()
        let m = lib.add(ts: 1000)
        _ = lib.add(ts: 2000)
        #expect(lib.count == 2)
        lib.delete(id: m.id)
        #expect(lib.count == 1)
    }
}

// MARK: - 4. Mark 编解码往返

@Suite("Mark 编解码")
struct MarkCodingTests {

    @Test("带 note 的 Mark roundtrip")
    func roundtripWithNote() throws {
        struct MinMark: Codable { var id: UUID; var timestampMs: Int64; var note: String }
        let m = MinMark(id: UUID(), timestampMs: 65_000, note: "价格松动")
        let data = try JSONEncoder().encode(m)
        let decoded = try JSONDecoder().decode(MinMark.self, from: data)
        #expect(decoded.id == m.id)
        #expect(decoded.timestampMs == m.timestampMs)
        #expect(decoded.note == "价格松动")
    }

    @Test("note 为空字符串 roundtrip")
    func roundtripEmptyNote() throws {
        struct MinMark: Codable { var id: UUID; var timestampMs: Int64; var note: String }
        let m = MinMark(id: UUID(), timestampMs: 1000, note: "")
        let data = try JSONEncoder().encode(m)
        let decoded = try JSONDecoder().decode(MinMark.self, from: data)
        #expect(decoded.note == "")
    }
}

// MARK: - 5. displayTimestamp 格式

@Suite("displayTimestamp 格式")
struct DisplayTimestampTests {

    @Test("65_000ms → 01:05")
    func minuteSecond() {
        let m = TMark(timestampMs: 65_000)
        #expect(m.displayTimestamp == "01:05")
    }

    @Test("3_661_000ms → 1:01:01")
    func hourMinuteSecond() {
        let m = TMark(timestampMs: 3_661_000)
        #expect(m.displayTimestamp == "1:01:01")
    }

    @Test("0ms → 00:00")
    func zero() {
        let m = TMark(timestampMs: 0)
        #expect(m.displayTimestamp == "00:00")
    }

    @Test("59_999ms → 00:59（截断不进位）")
    func roundDownSeconds() {
        let m = TMark(timestampMs: 59_999)
        #expect(m.displayTimestamp == "00:59")
    }
}
