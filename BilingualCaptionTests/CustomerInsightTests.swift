// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation

// MARK: - Mirror：与主模块同逻辑的本地副本

private func stableHash(_ s: String) -> UInt64 {
    var h: UInt64 = 14695981039346656037
    for b in s.utf8 { h ^= UInt64(b); h = h &* 1099511628211 }
    return h
}

private let factoryBody = "以下是客户【{客户}】历次会议总结，请聚合输出。\n\n---\n\n{输入}"

private func renderInsightPrompt(templateBody: String, customerName: String, input: String) -> String {
    let body = templateBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? factoryBody : templateBody
    var result = body.replacingOccurrences(of: "{客户}", with: customerName)
    if result.contains("{输入}") {
        result = result.replacingOccurrences(of: "{输入}", with: input)
    } else {
        result += "\n\n---\n\n\(input)"
    }
    return result
}

private func insightFullSignature(base: String, templateBody: String) -> String {
    base + "|tpl:" + String(stableHash(templateBody))
}

private struct TMeeting {
    let id: UUID
    var date: Date
    init(id: UUID = UUID(), date: Date = Date()) { self.id = id; self.date = date }
}

private func customerInsightSignature(meetings: [TMeeting], summariesByMeeting: [UUID: [String: String]]) -> String {
    meetings.map(\.id).sorted { $0.uuidString < $1.uuidString }.map { id in
        let summaries = summariesByMeeting[id] ?? [:]
        let content = summaries.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined()
        return "\(id.uuidString):\(stableHash(content))"
    }.joined(separator: ",")
}

private func buildCustomerInsightInput(
    customerName: String,
    meetings: [TMeeting],
    summariesByMeeting: [UUID: [String: String]],
    perMeetingCap: Int = 3000,
    maxChars: Int = 12000
) -> String? {
    let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
    let sorted = meetings.sorted { $0.date > $1.date }
    var blocks: [String] = []
    for m in sorted {
        guard let summaries = summariesByMeeting[m.id], !summaries.isEmpty else { continue }
        let body = summaries.sorted { $0.key < $1.key }.map { "【\($0.key)】\($0.value)" }.joined(separator: "\n")
        var block = "## 会议（\(fmt.string(from: m.date))）\n\(body)"
        if block.count > perMeetingCap { block = String(block.prefix(perMeetingCap)) + "...[截断]" }
        blocks.append(block)
    }
    guard !blocks.isEmpty else { return nil }
    var result = blocks.joined(separator: "\n\n")
    while result.count > maxChars && blocks.count > 1 { blocks.removeLast(); result = blocks.joined(separator: "\n\n") }
    if result.count > maxChars { result = String(result.prefix(maxChars)) + "\n...[超预算截断]" }
    return result
}

// MARK: - stableHash

@Suite("stableHash")
struct StableHashTests {

    @Test("同输入同输出（调用两次）")
    func deterministic() {
        #expect(stableHash("hello") == stableHash("hello"))
    }

    @Test("同输入同输出（不同字符串变量）")
    func deterministicDifferentVars() {
        let a = "会议总结"; let b = "会议总结"
        #expect(stableHash(a) == stableHash(b))
    }

    @Test("不同输入输出不同")
    func different() {
        #expect(stableHash("abc") != stableHash("abd"))
    }

    @Test("空串确定值不为 0")
    func emptyNotZero() {
        #expect(stableHash("") == 14695981039346656037)  // FNV offset basis
    }
}

// MARK: - customerInsightSignature

@Suite("customerInsightSignature")
struct CustomerInsightSignatureTests {

    @Test("同输入同签名")
    func deterministic() {
        let m = TMeeting()
        let sums: [UUID: [String: String]] = [m.id: ["brief": "内容"]]
        let s1 = customerInsightSignature(meetings: [m], summariesByMeeting: sums)
        let s2 = customerInsightSignature(meetings: [m], summariesByMeeting: sums)
        #expect(s1 == s2)
    }

    @Test("总结内容变 → 签名变")
    func contentChangeInvalidates() {
        let m = TMeeting()
        let s1 = customerInsightSignature(meetings: [m], summariesByMeeting: [m.id: ["brief": "旧"]])
        let s2 = customerInsightSignature(meetings: [m], summariesByMeeting: [m.id: ["brief": "新"]])
        #expect(s1 != s2)
    }

    @Test("会议集合增加 → 签名变")
    func meetingAddedInvalidates() {
        let m1 = TMeeting(); let m2 = TMeeting()
        let sums: [UUID: [String: String]] = [m1.id: ["brief": "内容"], m2.id: ["brief": "内容2"]]
        let s1 = customerInsightSignature(meetings: [m1], summariesByMeeting: sums)
        let s2 = customerInsightSignature(meetings: [m1, m2], summariesByMeeting: sums)
        #expect(s1 != s2)
    }

    @Test("会议顺序无关")
    func orderIndependent() {
        let m1 = TMeeting(); let m2 = TMeeting()
        let sums: [UUID: [String: String]] = [m1.id: ["brief": "A"], m2.id: ["brief": "B"]]
        let s1 = customerInsightSignature(meetings: [m1, m2], summariesByMeeting: sums)
        let s2 = customerInsightSignature(meetings: [m2, m1], summariesByMeeting: sums)
        #expect(s1 == s2)
    }
}

// MARK: - buildCustomerInsightInput

@Suite("buildCustomerInsightInput")
struct BuildCustomerInsightInputTests {

    @Test("全空（无总结）→ nil")
    func allEmpty() {
        let m = TMeeting()
        #expect(buildCustomerInsightInput(customerName: "X", meetings: [m], summariesByMeeting: [:]) == nil)
    }

    @Test("单场有总结直通")
    func singleMeeting() {
        let m = TMeeting()
        let result = buildCustomerInsightInput(customerName: "X", meetings: [m],
                                               summariesByMeeting: [m.id: ["brief": "内容"]])
        #expect(result != nil)
        #expect(result!.contains("内容"))
    }

    @Test("倒序排列：新会议内容在前")
    func newestFirst() {
        let old = TMeeting(date: Date(timeIntervalSinceNow: -86400))
        let new = TMeeting(date: Date())
        let sums: [UUID: [String: String]] = [old.id: ["brief": "旧内容"], new.id: ["brief": "新内容"]]
        let result = buildCustomerInsightInput(customerName: "X", meetings: [old, new], summariesByMeeting: sums)!
        let newPos = result.range(of: "新内容")!.lowerBound
        let oldPos = result.range(of: "旧内容")!.lowerBound
        #expect(newPos < oldPos)
    }

    @Test("超总预算：丢最旧保最新")
    func dropOldestWhenOverBudget() {
        let old = TMeeting(date: Date(timeIntervalSinceNow: -86400))
        let new = TMeeting(date: Date())
        let sums: [UUID: [String: String]] = [
            old.id: ["brief": String(repeating: "旧", count: 60)],
            new.id: ["brief": String(repeating: "新", count: 60)]
        ]
        let result = buildCustomerInsightInput(customerName: "X", meetings: [old, new], summariesByMeeting: sums,
                                               perMeetingCap: 3000, maxChars: 100)!
        #expect(result.contains("新"))
    }

    @Test("单场超 cap → 截断")
    func singleMeetingTruncated() {
        let m = TMeeting()
        let longContent = String(repeating: "A", count: 5000)
        let result = buildCustomerInsightInput(customerName: "X", meetings: [m],
                                               summariesByMeeting: [m.id: ["brief": longContent]],
                                               perMeetingCap: 100)!
        #expect(result.count < 5000)
        #expect(result.contains("截断"))
    }
}

// MARK: - renderInsightPrompt

@Suite("renderInsightPrompt")
struct RenderInsightPromptTests {

    @Test("占位符 {客户} 被替换")
    func customerPlaceholder() {
        let result = renderInsightPrompt(templateBody: "客户：{客户}", customerName: "Acme", input: "内容")
        #expect(result.contains("Acme"))
        #expect(!result.contains("{客户}"))
    }

    @Test("body 空白时回退出厂模板")
    func emptyBodyFallback() {
        let result = renderInsightPrompt(templateBody: "   ", customerName: "X", input: "数据")
        #expect(result.contains("{输入}") == false)  // 出厂 body 含 {输入}，已被替换
        #expect(result.contains("数据"))
    }

    @Test("含 {输入} 时输入恰好出现一次")
    func inputAppearsExactlyOnce() {
        // 出厂 body 含 {输入}，输入应替换占位符，不再末尾追加
        let input = "UNIQUE_INPUT_MARKER"
        let result = renderInsightPrompt(templateBody: factoryBody, customerName: "X", input: input)
        let occurrences = result.components(separatedBy: input).count - 1
        #expect(occurrences == 1)
    }

    @Test("不含 {输入} 时追加到末尾")
    func inputAppendedWhenNoPlaceholder() {
        let result = renderInsightPrompt(templateBody: "仅有 {客户} 占位符", customerName: "X", input: "追加内容")
        #expect(result.hasSuffix("追加内容"))
    }
}

// MARK: - insightFullSignature

@Suite("insightFullSignature")
struct InsightFullSignatureTests {

    @Test("同 base 不同模板 → 不同签名")
    func differentTemplatesDifferentSigs() {
        let sig1 = insightFullSignature(base: "base", templateBody: "模板A")
        let sig2 = insightFullSignature(base: "base", templateBody: "模板B")
        #expect(sig1 != sig2)
    }

    @Test("相同输入 → 相同签名（幂等）")
    func sameInputSameSig() {
        let s1 = insightFullSignature(base: "base", templateBody: "模板A")
        let s2 = insightFullSignature(base: "base", templateBody: "模板A")
        #expect(s1 == s2)
    }
}
