import Testing
import Foundation

// MARK: - Mirror types (独立于主 target 编译)

private struct TMeeting {
    let id: UUID
    let date: Date
    var dirName: String = ""

    mutating func assignDirName() {
        let fmt = DateFormatter(); fmt.dateFormat = "yyyyMMdd_HHmmss"
        dirName = "\(fmt.string(from: date))_\(id.uuidString.prefix(6).lowercased())"
    }
}

private struct TSegment {
    var speaker: String
    var originalText: String
    var translatedText: String?
    var timestampMs: Int64 = 0
}

// MARK: - makeDirName 唯一性

@Suite("makeDirName")
struct MakeDirNameTests {

    func makeDirName(date: Date, id: UUID) -> String {
        let fmt = DateFormatter(); fmt.dateFormat = "yyyyMMdd_HHmmss"
        return "\(fmt.string(from: date))_\(id.uuidString.prefix(6).lowercased())"
    }

    @Test("同秒同 UUID 产出相同名称（幂等）")
    func sameSecondSameID() {
        let date = Date(timeIntervalSinceReferenceDate: 0)
        let id = UUID()
        #expect(makeDirName(date: date, id: id) == makeDirName(date: date, id: id))
    }

    @Test("同秒不同 UUID 名称不碰撞")
    func sameSecondDifferentID() {
        let date = Date(timeIntervalSinceReferenceDate: 0)
        let a = makeDirName(date: date, id: UUID())
        let b = makeDirName(date: date, id: UUID())
        #expect(a != b)
    }

    @Test("名称格式：yyyyMMdd_HHmmss_xxxxxx")
    func formatShape() {
        let name = makeDirName(date: Date(), id: UUID())
        let parts = name.split(separator: "_")
        #expect(parts.count == 3)
        #expect(parts[0].count == 8)   // yyyyMMdd
        #expect(parts[1].count == 6)   // HHmmss
        #expect(parts[2].count == 6)   // uuid prefix
    }

    @Test("名称全小写")
    func allLowercase() {
        let name = makeDirName(date: Date(), id: UUID())
        #expect(name == name.lowercased())
    }

    @Test("100 个随机 UUID 在同一秒内无碰撞")
    func bulkUniqueness() {
        let date = Date(timeIntervalSinceReferenceDate: 1000)
        let names = (0..<100).map { _ in makeDirName(date: date, id: UUID()) }
        #expect(Set(names).count == 100)
    }
}

// MARK: - mergedBySpeaker

private func joinTexts(_ a: String, _ b: String) -> String {
    func isCJK(_ c: Character) -> Bool {
        guard let s = c.unicodeScalars.first else { return false }
        return (0x4E00...0x9FFF ~= s.value) || (0x3000...0x303F ~= s.value) ||
               (0xFF00...0xFFEF ~= s.value) || (0x3400...0x4DBF ~= s.value)
    }
    guard let last = a.last, let first = b.first else { return a + b }
    if isCJK(last) || isCJK(first) { return a + b }
    return a + " " + b
}

private func mergedBySpeaker(_ segs: [TSegment]) -> [TSegment] {
    var out: [TSegment] = []
    for seg in segs {
        if var last = out.last, last.speaker == seg.speaker {
            last.originalText = joinTexts(last.originalText, seg.originalText)
            if let t = seg.translatedText, !t.isEmpty {
                last.translatedText = joinTexts(last.translatedText ?? "", t)
            }
            out[out.count - 1] = last
        } else {
            out.append(seg)
        }
    }
    return out
}

@Suite("mergedBySpeaker")
struct MergedBySpeakerTests {

    @Test("空数组返回空")
    func emptyInput() {
        #expect(mergedBySpeaker([]).isEmpty)
    }

    @Test("单段直接返回")
    func singleSegment() {
        let segs = [TSegment(speaker: "A", originalText: "你好")]
        #expect(mergedBySpeaker(segs).count == 1)
    }

    @Test("同说话人连续段合并")
    func consecutiveSameSpeaker() {
        let segs = [
            TSegment(speaker: "A", originalText: "你好"),
            TSegment(speaker: "A", originalText: "世界"),
        ]
        let result = mergedBySpeaker(segs)
        #expect(result.count == 1)
        #expect(result[0].originalText == "你好世界")  // CJK 直连
    }

    @Test("不同说话人不合并")
    func differentSpeakers() {
        let segs = [
            TSegment(speaker: "A", originalText: "Hello"),
            TSegment(speaker: "B", originalText: "World"),
        ]
        #expect(mergedBySpeaker(segs).count == 2)
    }

    @Test("英文段间补空格")
    func englishSpacing() {
        let segs = [
            TSegment(speaker: "A", originalText: "Hello"),
            TSegment(speaker: "A", originalText: "World"),
        ]
        #expect(mergedBySpeaker(segs)[0].originalText == "Hello World")
    }

    @Test("CJK 与英文混合：CJK 侧直连")
    func cjkEnglishBoundary() {
        let segs = [
            TSegment(speaker: "A", originalText: "你好"),
            TSegment(speaker: "A", originalText: "World"),
        ]
        #expect(mergedBySpeaker(segs)[0].originalText == "你好World")
    }

    @Test("ABBA 模式：4段→3段")
    func abbaPattern() {
        let segs = [
            TSegment(speaker: "A", originalText: "甲"),
            TSegment(speaker: "B", originalText: "乙"),
            TSegment(speaker: "B", originalText: "丙"),
            TSegment(speaker: "A", originalText: "丁"),
        ]
        let result = mergedBySpeaker(segs)
        #expect(result.count == 3)
        #expect(result[1].originalText == "乙丙")
    }

    @Test("保留首段时间戳")
    func preservesFirstTimestamp() {
        let segs = [
            TSegment(speaker: "A", originalText: "甲", timestampMs: 1000),
            TSegment(speaker: "A", originalText: "乙", timestampMs: 2000),
        ]
        #expect(mergedBySpeaker(segs)[0].timestampMs == 1000)
    }
}

// MARK: - 迁移幂等性（逻辑层）

@Suite("迁移幂等性")
struct MigrationIdempotencyTests {

    @Test("同 id 重复迁移跳过")
    func skipDuplicateId() {
        var migrated: Set<UUID> = []
        let id = UUID()

        func migrateIfNeeded(_ id: UUID) -> Bool {
            guard !migrated.contains(id) else { return false }
            migrated.insert(id)
            return true
        }

        #expect(migrateIfNeeded(id) == true)
        #expect(migrateIfNeeded(id) == false)
        #expect(migrated.count == 1)
    }

    @Test("不同 id 各自迁移一次")
    func differentIdsEachOnce() {
        var migrated: Set<UUID> = []
        let ids = (0..<5).map { _ in UUID() }

        for id in ids { migrated.insert(id) }
        for id in ids { migrated.insert(id) }  // 重复插入

        #expect(migrated.count == 5)
    }
}

// MARK: - 防抖单槽覆盖回归测试（逻辑层 mirror）

/// 验证：切会议时旧 pending 必须先 flush，不能被新会议覆盖丢弃。
@Suite("防抖单槽安全")
struct DebounceSlotTests {

    // Mirror 防抖逻辑：单槽 + 切会议时先 flush
    private class DebounceSlot {
        var pending: (id: UUID, value: String)?
        var flushed: [(id: UUID, value: String)] = []

        func save(id: UUID, value: String) {
            if let p = pending, p.id != id { flush() } // 切会议先 flush
            pending = (id, value)
        }

        func flush() {
            guard let p = pending else { return }
            flushed.append(p)
            pending = nil
        }
    }

    @Test("切会议时旧 pending 立即落盘，不被覆盖")
    func switchMeetingFlushesOld() {
        let slot = DebounceSlot()
        let a = UUID(), b = UUID()

        slot.save(id: a, value: "A的编辑")  // t=0s 编辑会议 A
        slot.save(id: b, value: "B的编辑")  // t=0.5s 切到会议 B（< 防抖 1s）

        // A 应该已被 flush，B 还在 pending
        #expect(slot.flushed.count == 1)
        #expect(slot.flushed[0].id == a)
        #expect(slot.flushed[0].value == "A的编辑")
        #expect(slot.pending?.id == b)
    }

    @Test("同一会议连续编辑只保留最新值")
    func sameMeetingKeepsLatest() {
        let slot = DebounceSlot()
        let id = UUID()

        slot.save(id: id, value: "第一次")
        slot.save(id: id, value: "第二次")
        slot.save(id: id, value: "第三次")

        #expect(slot.flushed.isEmpty)        // 未切会议，不触发 flush
        #expect(slot.pending?.value == "第三次")
    }

    @Test("flush 后 pending 清空")
    func flushClearsPending() {
        let slot = DebounceSlot()
        slot.save(id: UUID(), value: "数据")
        slot.flush()
        #expect(slot.pending == nil)
        #expect(slot.flushed.count == 1)
    }
}
