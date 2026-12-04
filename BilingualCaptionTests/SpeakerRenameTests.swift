// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation

// MARK: - Mirror helpers

private struct TMeeting {
    var speakerNames: [String: String] = [:]
    func displaySpeaker(_ raw: String) -> String { speakerNames[raw] ?? raw }

    mutating func rename(from raw: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != raw else { return }
        speakerNames[raw] = n
    }
    mutating func clear(raw: String) { speakerNames.removeValue(forKey: raw) }
}

private struct TSegment {
    var speaker: String
    var originalText: String
}

private func mergedBySpeaker(_ segs: [TSegment]) -> [TSegment] {
    var out: [TSegment] = []
    for seg in segs {
        if var last = out.last, last.speaker == seg.speaker {
            last.originalText += seg.originalText
            out[out.count - 1] = last
        } else {
            out.append(seg)
        }
    }
    return out
}

// MARK: - 1. displaySpeaker

@Suite("displaySpeaker 映射")
struct DisplaySpeakerTests {

    @Test("无映射时返回原始标签")
    func noMappingReturnsRaw() {
        let m = TMeeting()
        #expect(m.displaySpeaker("说话人1") == "说话人1")
    }

    @Test("有映射时返回显示名")
    func mappedReturnsDisplayName() {
        var m = TMeeting()
        m.speakerNames["说话人1"] = "张总"
        #expect(m.displaySpeaker("说话人1") == "张总")
    }

    @Test("多个 key 互不干扰")
    func multipleKeysIndependent() {
        var m = TMeeting()
        m.speakerNames["说话人1"] = "张总"
        m.speakerNames["说话人2"] = "李工"
        #expect(m.displaySpeaker("说话人1") == "张总")
        #expect(m.displaySpeaker("说话人2") == "李工")
        #expect(m.displaySpeaker("说话人3") == "说话人3")
    }
}

// MARK: - 2. rename 语义

@Suite("renameSpeaker 语义")
struct RenameSpeakerTests {

    @Test("trim 前后空格")
    func trimsWhitespace() {
        var m = TMeeting()
        m.rename(from: "说话人1", to: "  张总  ")
        #expect(m.speakerNames["说话人1"] == "张总")
    }

    @Test("空名称拒绝写入")
    func emptyNameRejected() {
        var m = TMeeting()
        m.rename(from: "说话人1", to: "   ")
        #expect(m.speakerNames["说话人1"] == nil)
    }

    @Test("to == from 视为 no-op")
    func sameNameNoOp() {
        var m = TMeeting()
        m.rename(from: "说话人1", to: "说话人1")
        #expect(m.speakerNames["说话人1"] == nil)
    }

    @Test("恢复默认删除映射")
    func clearRestoresDefault() {
        var m = TMeeting()
        m.speakerNames["说话人1"] = "张总"
        m.clear(raw: "说话人1")
        #expect(m.speakerNames["说话人1"] == nil)
        #expect(m.displaySpeaker("说话人1") == "说话人1")
    }
}

// MARK: - 3. 合并语义（先映射再 mergedBySpeaker）

@Suite("同名合并")
struct SpeakerMergeTests {

    @Test("两个原始标签映射同名后连续块合并")
    func twoRawsMappedToSameName() {
        var m = TMeeting()
        m.speakerNames["说话人1"] = "张总"
        m.speakerNames["说话人3"] = "张总"

        let segs: [TSegment] = [
            TSegment(speaker: "说话人1", originalText: "甲"),
            TSegment(speaker: "说话人3", originalText: "乙"),  // 连续，映射后同名 → 合并
            TSegment(speaker: "说话人2", originalText: "丙"),
        ]
        // C3：先映射再合并一次
        let named = segs.map { seg -> TSegment in
            TSegment(speaker: m.displaySpeaker(seg.speaker), originalText: seg.originalText)
        }
        let merged = mergedBySpeaker(named)
        #expect(merged.count == 2)
        #expect(merged[0].speaker == "张总")
        #expect(merged[0].originalText == "甲乙")
    }

    @Test("不同显示名的段不合并")
    func differentNamesNotMerged() {
        var m = TMeeting()
        m.speakerNames["说话人1"] = "张总"
        m.speakerNames["说话人2"] = "李工"

        let segs = [TSegment(speaker: "说话人1", originalText: "A"),
                    TSegment(speaker: "说话人2", originalText: "B")]
        let named = segs.map { TSegment(speaker: m.displaySpeaker($0.speaker), originalText: $0.originalText) }
        let merged = mergedBySpeaker(named)
        #expect(merged.count == 2)
    }
}

// MARK: - 4. 解码兼容（无 speakerNames 字段的老数据）

@Suite("解码兼容性")
struct DecodingCompatibilityTests {

    @Test("无 speakerNames 字段的 JSON 解码后字典为空")
    func oldJsonDecodesWithEmptySpeakerNames() throws {
        // 模拟一个旧 meeting.json（没有 speakerNames key）
        let json = """
        {
          "id": "00000000-0000-0000-0000-000000000001",
          "dirName": "test",
          "title": "测试会议",
          "date": 0,
          "durationSeconds": 60,
          "languageMode": "zh",
          "tags": [],
          "isDeleted": false,
          "hasAudio": false,
          "hasTranscript": true,
          "hasSummary": false,
          "hasUserNote": false,
          "speakerCalibrated": false,
          "source": "recording",
          "segmentCount": 10,
          "schemaVersion": 1
        }
        """.data(using: .utf8)!

        // Mirror 解码：用简化结构只验证关键字段
        struct MinMeeting: Decodable {
            var speakerNames: [String: String]
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                speakerNames = (try? c.decodeIfPresent([String: String].self, forKey: .speakerNames)) ?? [:]
            }
            enum CodingKeys: String, CodingKey { case speakerNames }
        }
        let m = try JSONDecoder().decode(MinMeeting.self, from: json)
        #expect(m.speakerNames.isEmpty)
    }
}

// MARK: - 5. 序列化往返

@Suite("序列化往返")
struct SerializationRoundtripTests {

    @Test("带映射的字典 encode → decode 后保持")
    func roundtrip() throws {
        let original: [String: String] = ["说话人1": "张总", "说话人2": "李工"]
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode([String: String].self, from: data)
        #expect(decoded["说话人1"] == "张总")
        #expect(decoded["说话人2"] == "李工")
        #expect(decoded.count == 2)
    }

    @Test("空映射字典 roundtrip")
    func emptyRoundtrip() throws {
        let empty: [String: String] = [:]
        let data = try JSONEncoder().encode(empty)
        let decoded = try JSONDecoder().decode([String: String].self, from: data)
        #expect(decoded.isEmpty)
    }
}
