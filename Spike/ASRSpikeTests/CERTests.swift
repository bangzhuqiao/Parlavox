import Testing
import Foundation
@testable import ASRSpike

// MARK: - mergeOverlap mirror

private func mergeOverlap(_ a: String, _ b: String, maxLookback: Int = 100) -> String {
    let bChars = Array(b)
    let punctSet = CharacterSet.punctuationCharacters.union(.whitespaces)
    var aForMatch = Array(a)
    while let last = aForMatch.last, last.unicodeScalars.allSatisfy({ punctSet.contains($0) }) {
        aForMatch.removeLast()
    }
    let lookback = min(maxLookback, aForMatch.count, bChars.count)
    guard lookback > 0 else { return b }
    var bestLen = 0
    for len in 1...lookback {
        if aForMatch[(aForMatch.count - len)...] == bChars[..<len] { bestLen = len }
    }
    return String(bChars.dropFirst(bestLen))
}

@Suite("mergeOverlap")
struct MergeOverlapTests {

    @Test("中文重叠：去掉重复前缀")
    func chineseOverlap() {
        let a = "今天讨论产品发布"
        let b = "产品发布进展顺利"
        #expect(mergeOverlap(a, b) == "进展顺利")
    }

    @Test("无重叠：b 原样返回")
    func noOverlap() {
        #expect(mergeOverlap("你好", "世界") == "世界")
    }

    @Test("完全包含（b 全是 a 的后缀）→ 返回空串")
    func fullContainment() {
        // a ends with "ABC", b = "ABC" → all of b is overlapping suffix
        #expect(mergeOverlap("XYZABC", "ABC") == "")
    }

    @Test("英文带空格：单词级重叠正确去重")
    func englishWithSpaces() {
        let a = "hello world"
        let b = "world today"
        #expect(mergeOverlap(a, b) == " today")
    }

    // MARK: P0-A.3 标点容错

    @Test("尾标点重复句：去掉 a 尾部句号后匹配成功")
    func trailingPunctuationTolerance() {
        // A 以句号结尾，B 以相同内容开头——不剥标点会错过匹配
        let a = "你会发现PPT不是一个。"
        let b = "PPT不是一个动作，它其实是"
        let result = mergeOverlap(a, b)
        // 匹配"PPT不是一个"（6字），b 剥掉前 6 字后 = "动作，它其实是"
        #expect(result == "动作，它其实是")
        // 组合后 "PPT不是一个" 只出现一次
        #expect((a + result).components(separatedBy: "PPT不是一个").count == 2)
    }

    @Test("防误合：仅尾部标点相似、无真实重叠 → b 完整保留")
    func noFalsePositive() {
        let a = "今天会议开始。"
        let b = "下周继续讨论。"
        // 两句无重叠，b 应原样返回
        #expect(mergeOverlap(a, b) == "下周继续讨论。")
    }
}

@Suite("cerDistance")
struct CERTests {

    @Test("完全相同 → 0.0")
    func identicalStrings() {
        #expect(cerDistance(ref: "你好世界", hyp: "你好世界") == 0.0)
    }

    @Test("全错等长 → 1.0")
    func allWrong() {
        #expect(cerDistance(ref: "ABCD", hyp: "WXYZ") == 1.0)
    }

    @Test("插/删/替换混合 → 手算值")
    func mixed() {
        // ref="ABCD"(4), hyp="AXD" → 替换B→X, 删C: 编辑距离=2, CER=2/4=0.5
        #expect(abs(cerDistance(ref: "ABCD", hyp: "AXD") - 0.5) < 1e-9)
    }
}
