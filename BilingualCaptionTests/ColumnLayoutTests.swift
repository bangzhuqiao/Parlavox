// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Mirror：与主模块同逻辑的本地副本（mirror 模式）
// fitLeftWidth / clampLeftWidth 已随左列折叠机制移除，不再 mirror
private func resolveColumnWidth(manual: CGFloat, auto: CGFloat) -> CGFloat { manual > 0 ? manual : auto }
private func clampListWidth(_ w: CGFloat) -> CGFloat { min(360, max(220, w)) }   // 树有缩进，区间 [220,360]
private func groupedRowId(groupKey: String, meetingId: UUID) -> String { groupKey + "|" + meetingId.uuidString }

private func parseGroupKeys(_ raw: String) -> Set<String> {
    guard !raw.isEmpty else { return [] }
    return Set(raw.split(separator: ",").map(String.init))
}
private func serializeGroupKeys(_ s: Set<String>) -> String { s.sorted().joined(separator: ",") }

// MARK: - resolveColumnWidth

@Suite("resolveColumnWidth")
struct ResolveColumnWidthTests {

    @Test("manual>0 优先")
    func manualPriority() {
        #expect(resolveColumnWidth(manual: 180, auto: 160) == 180)
    }

    @Test("manual=0 用 auto")
    func autoFallback() {
        #expect(resolveColumnWidth(manual: 0, auto: 160) == 160)
    }

    @Test("manual 负值视为 0 → 用 auto")
    func negativeManualFallback() {
        #expect(resolveColumnWidth(manual: -1, auto: 200) == 200)
    }
}

// MARK: - clampListWidth（区间 [220, 360]）

@Suite("clampListWidth")
struct ClampListWidthTests {

    @Test("219 → 220 下限")
    func clampLow() {
        #expect(clampListWidth(219) == 220)
    }

    @Test("220 保持")
    func atLower() {
        #expect(clampListWidth(220) == 220)
    }

    @Test("361 → 360 上限")
    func clampHigh() {
        #expect(clampListWidth(361) == 360)
    }

    @Test("360 保持")
    func atUpper() {
        #expect(clampListWidth(360) == 360)
    }

    @Test("中间值不变")
    func midRange() {
        #expect(clampListWidth(290) == 290)
    }
}

// MARK: - parseGroupKeys / serializeGroupKeys

@Suite("parseGroupKeys")
struct ParseGroupKeysTests {

    @Test("空串 → 空集合")
    func emptyString() {
        #expect(parseGroupKeys("").isEmpty)
    }

    @Test("单 key")
    func singleKey() {
        #expect(parseGroupKeys("trash") == ["trash"])
    }

    @Test("多 key 逗号分隔")
    func multipleKeys() {
        #expect(parseGroupKeys("all,trash") == ["all", "trash"])
    }

    @Test("cust: 前缀 key 正确解析")
    func custKey() {
        let uuid = "00000000-0000-0000-0000-000000000001"
        #expect(parseGroupKeys("cust:\(uuid)") == ["cust:\(uuid)"])
    }
}

// MARK: - groupedRowId

@Suite("groupedRowId")
struct GroupedRowIdTests {

    @Test("复合格式：groupKey|UUID")
    func compositeFormat() {
        let uuid = UUID()
        let result = groupedRowId(groupKey: "all", meetingId: uuid)
        #expect(result == "all|\(uuid.uuidString)")
    }

    @Test("不同组、同会议 id → id 不同")
    func differentGroupsSameMeeting() {
        let uuid = UUID()
        let id1 = groupedRowId(groupKey: "all", meetingId: uuid)
        let id2 = groupedRowId(groupKey: "uncat", meetingId: uuid)
        #expect(id1 != id2)
    }

    @Test("同组、不同会议 id → id 不同")
    func sameGroupDifferentMeetings() {
        let id1 = groupedRowId(groupKey: "all", meetingId: UUID())
        let id2 = groupedRowId(groupKey: "all", meetingId: UUID())
        #expect(id1 != id2)
    }
}

@Suite("serializeGroupKeys")
struct SerializeGroupKeysTests {

    @Test("空集合 → 空串")
    func emptySet() {
        #expect(serializeGroupKeys([]).isEmpty)
    }

    @Test("单 key")
    func singleKey() {
        #expect(serializeGroupKeys(["trash"]) == "trash")
    }

    @Test("往返：parse → serialize → parse 一致")
    func roundTrip() {
        let raw = "all,trash"
        let parsed = parseGroupKeys(raw)
        let serialized = serializeGroupKeys(parsed)
        #expect(parseGroupKeys(serialized) == parsed)
    }
}
