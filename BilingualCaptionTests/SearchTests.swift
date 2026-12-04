// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation

// MARK: - Mirror helpers

private func makeSnippet(text: String, matchRange: Range<String.Index>, context: Int = 20)
    -> (text: String, range: Range<String.Index>) {
    let pre  = text[..<matchRange.lowerBound]
    let post = text[matchRange.upperBound...]
    let startIdx = pre.count > context
        ? text.index(matchRange.lowerBound, offsetBy: -context) : text.startIndex
    let endIdx = post.count > context
        ? text.index(matchRange.upperBound, offsetBy: context)  : text.endIndex
    let snippet = String(text[startIdx..<endIdx])
    let preOff  = text.distance(from: startIdx, to: matchRange.lowerBound)
    let matchLen = text.distance(from: matchRange.lowerBound, to: matchRange.upperBound)
    let hs = snippet.index(snippet.startIndex, offsetBy: min(preOff, snippet.count))
    let he = snippet.index(hs, offsetBy: min(matchLen, snippet.distance(from: hs, to: snippet.endIndex)))
    return (snippet, hs..<he)
}

private func hit(in text: String, query: String) -> (snippet: String, range: Range<String.Index>)? {
    let lower = text.lowercased()
    guard let r = lower.range(of: query.lowercased()) else { return nil }
    let so = lower.distance(from: lower.startIndex, to: r.lowerBound)
    let eo = lower.distance(from: lower.startIndex, to: r.upperBound)
    guard let os = text.index(text.startIndex, offsetBy: so, limitedBy: text.endIndex),
          let oe = text.index(text.startIndex, offsetBy: eo, limitedBy: text.endIndex) else { return nil }
    let (s, hlr) = makeSnippet(text: text, matchRange: os..<oe)
    return (s, hlr)
}

// MARK: - 片段截取测试

@Suite("搜索片段截取")
struct SnippetTests {

    @Test("命中在开头：前缀截取不越界")
    func hitAtStart() {
        let text = "预算会议记录，这是一段很长的会议内容描述"
        let result = hit(in: text, query: "预算")!
        #expect(result.snippet.hasPrefix("预算"))
        #expect(!result.range.isEmpty)
        #expect(result.snippet.contains("预算"))
    }

    @Test("命中在中间：前后各约 20 字")
    func hitInMiddle() {
        let prefix = String(repeating: "甲", count: 30)
        let suffix = String(repeating: "乙", count: 30)
        let text = prefix + "关键词" + suffix
        let result = hit(in: text, query: "关键词")!
        #expect(result.snippet.contains("关键词"))
        // 前缀被截断到 context 字
        let preLen = result.snippet.distance(from: result.snippet.startIndex, to: result.range.lowerBound)
        #expect(preLen <= 20)
        // 后缀被截断
        let postLen = result.snippet.distance(from: result.range.upperBound, to: result.snippet.endIndex)
        #expect(postLen <= 20)
    }

    @Test("命中在结尾：后缀截取不越界")
    func hitAtEnd() {
        let text = "这是一段会议内容，最后是关键词"
        let result = hit(in: text, query: "关键词")!
        #expect(result.snippet.hasSuffix("关键词"))
        #expect(result.range.upperBound == result.snippet.endIndex)
    }

    @Test("大小写不敏感")
    func caseInsensitive() {
        let text = "Project Budget Review"
        let result = hit(in: text, query: "budget")
        #expect(result != nil)
        #expect(result!.snippet.contains("Budget"))
    }

    @Test("无命中返回 nil")
    func noMatch() {
        #expect(hit(in: "普通内容", query: "不存在的词") == nil)
    }
}

// MARK: - 缓存失效测试（逻辑层 mirror）

@Suite("缓存失效")
struct CacheInvalidationTests {

    private class MirrorCache {
        var store: [UUID: String] = [:]

        func populate(id: UUID, text: String) -> String {
            if let v = store[id] { return v }
            store[id] = text
            return text
        }

        func invalidate(id: UUID) { store.removeValue(forKey: id) }
        func remove(id: UUID) { store.removeValue(forKey: id) }
    }

    @Test("写路径调用后缓存被清")
    func invalidateOnWrite() {
        let cache = MirrorCache()
        let id = UUID()
        _ = cache.populate(id: id, text: "旧内容")
        #expect(cache.store[id] != nil)

        cache.invalidate(id: id)   // 模拟 saveTranscript 挂点
        #expect(cache.store[id] == nil)

        // 再次读取重新填充
        _ = cache.populate(id: id, text: "新内容")
        #expect(cache.store[id] == "新内容")
    }

    @Test("永久删除移除缓存条目")
    func removeOnPermanentDelete() {
        let cache = MirrorCache()
        let id = UUID()
        _ = cache.populate(id: id, text: "数据")
        cache.remove(id: id)
        #expect(cache.store[id] == nil)
    }

    @Test("软删除不清缓存（只 permanentlyDelete 才清）")
    func softDeleteKeepsCache() {
        let cache = MirrorCache()
        let id = UUID()
        _ = cache.populate(id: id, text: "数据")
        // 软删 = 不调 invalidate/remove
        #expect(cache.store[id] != nil)
    }
}

// MARK: - 排序规则测试

@Suite("搜索结果排序")
struct SearchSortTests {

    struct FakeHit {
        let field: String   // "title" / "transcript"
        let priority: Int
    }

    private func sortHits(_ hits: [FakeHit]) -> [FakeHit] {
        hits.sorted { $0.priority < $1.priority }
    }

    @Test("标题命中排在转写命中前")
    func titleBeforeTranscript() {
        let hits: [FakeHit] = [
            FakeHit(field: "transcript", priority: 3),
            FakeHit(field: "title",      priority: 0),
            FakeHit(field: "note",       priority: 2),
        ]
        let sorted = sortHits(hits)
        #expect(sorted[0].field == "title")
        #expect(sorted[1].field == "note")
        #expect(sorted[2].field == "transcript")
    }

    @Test("同优先级按原顺序稳定排序不混乱")
    func stableWithinPriority() {
        let hits = (0..<5).map { _ in FakeHit(field: "transcript", priority: 3) }
        let sorted = sortHits(hits)
        #expect(sorted.count == 5)
        #expect(sorted.allSatisfy { $0.priority == 3 })
    }
}
