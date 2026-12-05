// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation

// MARK: - Mirror：与主模块同逻辑的本地副本

private func mergeHotwords(global: [String], customer: [String], cap: Int) -> [String] {
    if customer.isEmpty { return Array(global.prefix(cap)) }
    var seen = Set<String>()
    var result: [String] = []
    for w in customer + global {
        let key = w.lowercased()
        guard !key.isEmpty, seen.insert(key).inserted else { continue }
        result.append(w)
        if result.count >= cap { break }
    }
    return result
}

private func buildWhisperPrimer(lang: String?, globalWords: [String], customerWords: [String]) -> String? {
    if lang == "en" {
        var primer = "Good morning, everyone. Welcome to today's meeting! Let's get started, shall we?"
        let words = mergeHotwords(global: globalWords, customer: customerWords, cap: 24)
        if !words.isEmpty { primer += " Today's topics include: " + words.joined(separator: ", ") + "." }
        return primer
    }
    guard !customerWords.isEmpty else { return nil }
    let words = mergeHotwords(global: globalWords, customer: customerWords, cap: 24)
    return "以下是一段会议录音，内容涉及：" + words.joined(separator: "，") + "。"
}

private func parseHotwordInput(_ raw: String) -> [String] {
    var seen = Set<String>()
    return raw.components(separatedBy: CharacterSet(charactersIn: ",，\n"))
        .compactMap { w -> String? in
            let t = w.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, seen.insert(t).inserted else { return nil }
            return t
        }
}

// MARK: - mergeHotwords

@Suite("mergeHotwords")
struct MergeHotwordsTests {

    @Test("空客户词 = global 原序前 cap 个（零回归）")
    func emptyCustomerFallsBack() {
        let g = ["A", "B", "C", "D"]
        #expect(mergeHotwords(global: g, customer: [], cap: 2) == ["A", "B"])
    }

    @Test("客户词优先出现在结果前列")
    func customerWordsFirst() {
        let result = mergeHotwords(global: ["G1", "G2"], customer: ["C1", "C2"], cap: 10)
        #expect(result.prefix(2) == ArraySlice(["C1", "C2"]))
    }

    @Test("大小写去重（OpenShift 和 openshift 只保留一个）")
    func caseInsensitiveDedup() {
        let result = mergeHotwords(global: ["openshift"], customer: ["OpenShift"], cap: 10)
        #expect(result.count == 1)
        #expect(result.first == "OpenShift")  // 客户词版本优先保留
    }

    @Test("超 cap 截断且客户词优先保留")
    func capTruncation() {
        let result = mergeHotwords(global: ["G1", "G2", "G3"], customer: ["C1", "C2"], cap: 3)
        #expect(result.count == 3)
        #expect(result.contains("C1"))
        #expect(result.contains("C2"))
    }
}

// MARK: - buildWhisperPrimer

@Suite("buildWhisperPrimer")
struct BuildWhisperPrimerTests {

    @Test("en 无词 → 裸引子（零回归：与现状逐字节一致）")
    func enNoPrimerWords() {
        let result = buildWhisperPrimer(lang: "en", globalWords: [], customerWords: [])
        #expect(result == "Good morning, everyone. Welcome to today's meeting! Let's get started, shall we?")
    }

    @Test("en 带词 → topics 后缀")
    func enWithWords() {
        let result = buildWhisperPrimer(lang: "en", globalWords: [], customerWords: ["RedHat"])!
        #expect(result.contains("Today's topics include: RedHat"))
    }

    @Test("zh 无客户词 → nil（零回归：不选客户中文无 promptTokens）")
    func zhNoCustomer() {
        #expect(buildWhisperPrimer(lang: "zh", globalWords: ["词A"], customerWords: []) == nil)
    }

    @Test("zh 有客户词 → 中文引子且含词")
    func zhWithCustomer() {
        let result = buildWhisperPrimer(lang: "zh", globalWords: [], customerWords: ["产品名"])!
        #expect(result.contains("产品名"))
        #expect(result.hasPrefix("以下是一段会议录音"))
    }
}

// MARK: - parseHotwordInput

@Suite("parseHotwordInput")
struct ParseHotwordInputTests {

    @Test("逗号/顿号/换行混合分隔")
    func mixedDelimiters() {
        let result = parseHotwordInput("词A，词B,词C\n词D")
        #expect(result == ["词A", "词B", "词C", "词D"])
    }

    @Test("空白 trim")
    func whitespaceTrimed() {
        let result = parseHotwordInput("  词A  ,  词B  ")
        #expect(result == ["词A", "词B"])
    }

    @Test("去重保序")
    func deduplication() {
        let result = parseHotwordInput("词A,词B,词A")
        #expect(result == ["词A", "词B"])
    }

    @Test("空串 → 空数组")
    func emptyString() {
        #expect(parseHotwordInput("").isEmpty)
    }
}
