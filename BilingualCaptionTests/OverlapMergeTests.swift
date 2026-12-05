// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
// P0-A.3 全部用例移植至主包（Spike mirror 在 Spike 包内不可见）

import Testing
import Foundation
@testable import BilingualCaption

@Suite("mergeOverlap")
struct OverlapMergeTests {

    @Test("中文重叠：去掉重复前缀")
    func chineseOverlap() {
        #expect(mergeOverlap("今天讨论产品发布", "产品发布进展顺利") == "进展顺利")
    }

    @Test("无重叠：b 原样返回")
    func noOverlap() {
        #expect(mergeOverlap("你好", "世界") == "世界")
    }

    @Test("完全包含（b 全是 a 的后缀）→ 返回空串")
    func fullContainment() {
        #expect(mergeOverlap("XYZABC", "ABC") == "")
    }

    @Test("英文带空格：单词级重叠正确去重")
    func englishWithSpaces() {
        #expect(mergeOverlap("hello world", "world today") == " today")
    }

    @Test("尾标点重复句：去掉 a 尾部句号后匹配成功（P0-A.3）")
    func trailingPunctuationTolerance() {
        let a = "你会发现PPT不是一个。"
        let b = "PPT不是一个动作，它其实是"
        let result = mergeOverlap(a, b)
        #expect(result == "动作，它其实是")
        #expect((a + result).components(separatedBy: "PPT不是一个").count == 2)
    }

    @Test("防误合：仅尾部标点相似、无真实重叠 → b 完整保留")
    func noFalsePositive() {
        #expect(mergeOverlap("今天会议开始。", "下周继续讨论。") == "下周继续讨论。")
    }
}
