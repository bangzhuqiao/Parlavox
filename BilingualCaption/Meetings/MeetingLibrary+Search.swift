// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation
import SwiftUI

// MARK: - Search Models

struct SearchHit: Identifiable {
    enum Field: String {
        case title = "标题", tags = "标签", note = "手记"
        case transcript = "转写", summary = "总结", corrected = "校正版"

        var tab: MeetingDetailState.Tab {
            switch self {
            case .title, .tags: return .transcript
            case .note:         return .note
            case .transcript:   return .transcript
            case .summary:      return .summary
            case .corrected:    return .corrected
            }
        }
        var priority: Int {
            switch self {
            case .title: return 0; case .tags: return 1; case .note: return 2
            case .transcript: return 3; case .summary: return 4; case .corrected: return 5
            }
        }
        var labelColor: Color {
            switch self {
            case .title, .tags: return .accentColor
            case .note:         return Color(red: 0.15, green: 0.50, blue: 0.38)
            case .transcript:   return Color(red: 0.22, green: 0.33, blue: 0.75)
            case .summary:      return Color(red: 0.55, green: 0.28, blue: 0.72)
            case .corrected:    return Color(red: 0.78, green: 0.52, blue: 0.12)
            }
        }
    }

    let id = UUID()
    let meeting: Meeting
    let field: Field
    let snippet: String
    let highlightRange: Range<String.Index>
    let segmentIndex: Int?   // transcript/corrected 命中时有值，用于定位滚动
}

struct SearchResultGroup: Identifiable {
    var id: UUID { meeting.id }
    let meeting: Meeting
    var hits: [SearchHit]
    var totalCount: Int   // 包含 hits.count 以上的全部命中数
}

// MARK: - 内容缓存

struct CachedText {
    let note: String
    let transcript: [(index: Int, text: String)]
    let summaries: [(key: String, text: String)]
    let corrected: [(index: Int, text: String)]
}

// MARK: - Search Extension

extension MeetingLibrary {

    func invalidateSearchCache(meetingId: UUID) {
        searchTextCache.removeValue(forKey: meetingId)
    }

    private func populateCache(meetingId: UUID) -> CachedText {
        if let c = searchTextCache[meetingId] { return c }
        let note        = loadUserNote(meetingId: meetingId)
        let transcript  = loadTranscript(meetingId: meetingId).enumerated().map { (index: $0.offset, text: $0.element.originalText) }
        let summaries   = loadSummaries(meetingId: meetingId).map { (key: $0.key, text: $0.value) }
        let corrected   = loadCorrected(meetingId: meetingId).enumerated().map { (index: $0.offset, text: $0.element.originalText) }
        let cached = CachedText(note: note, transcript: transcript, summaries: summaries, corrected: corrected)
        searchTextCache[meetingId] = cached
        return cached
    }

    // MARK: 主搜索入口（@MainActor 继承自 MeetingLibrary）

    func search(query: String) -> [SearchResultGroup] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }

        var groups: [SearchResultGroup] = []

        for meeting in activeMeetings {
            var hits: [SearchHit] = []

            // ① 标题
            if let h = hit(in: meeting.title, query: q, meeting: meeting, field: .title, idx: nil) { hits.append(h) }
            // ② tags（找到一个即止）
            for tag in meeting.tags {
                if let h = hit(in: tag, query: q, meeting: meeting, field: .tags, idx: nil) { hits.append(h); break }
            }

            let cache = populateCache(meetingId: meeting.id)

            // ③ 手记（整体为一段，取首个命中）
            if let h = hit(in: cache.note, query: q, meeting: meeting, field: .note, idx: nil) { hits.append(h) }

            // ④ 转写段（每段独立，累积命中，不限上限——显示层最多展 3 条）
            for entry in cache.transcript {
                if let h = hit(in: entry.text, query: q, meeting: meeting, field: .transcript, idx: entry.index) { hits.append(h) }
            }

            // ⑤ 总结（取首个命中类型）
            for entry in cache.summaries {
                if let h = hit(in: entry.text, query: q, meeting: meeting, field: .summary, idx: nil) { hits.append(h); break }
            }

            // ⑥ 校正版段
            for entry in cache.corrected {
                if let h = hit(in: entry.text, query: q, meeting: meeting, field: .corrected, idx: entry.index) { hits.append(h) }
            }

            guard !hits.isEmpty else { continue }

            hits.sort { $0.field.priority < $1.field.priority }
            let total = hits.count
            groups.append(SearchResultGroup(meeting: meeting, hits: Array(hits.prefix(3)), totalCount: total))
        }

        // 有标题命中的排前面；同级按日期倒序
        groups.sort { a, b in
            let aT = a.hits.first?.field == .title
            let bT = b.hits.first?.field == .title
            if aT != bT { return aT }
            return a.meeting.date > b.meeting.date
        }
        return groups
    }

    // MARK: - Helpers

    private func hit(in text: String, query: String, meeting: Meeting,
                     field: SearchHit.Field, idx: Int?) -> SearchHit? {
        let lower = text.lowercased()
        guard let r = lower.range(of: query) else { return nil }
        let startOff = lower.distance(from: lower.startIndex, to: r.lowerBound)
        let endOff   = lower.distance(from: lower.startIndex, to: r.upperBound)
        guard let os = text.index(text.startIndex, offsetBy: startOff, limitedBy: text.endIndex),
              let oe = text.index(text.startIndex, offsetBy: endOff,   limitedBy: text.endIndex) else { return nil }
        let (snippet, hlRange) = makeSnippet(text: text, matchRange: os..<oe)
        return SearchHit(meeting: meeting, field: field, snippet: snippet,
                         highlightRange: hlRange, segmentIndex: idx)
    }

    /// 前后各取 20 字上下文，返回片段字符串和命中在片段内的 Range
    static func makeSnippet(text: String, matchRange: Range<String.Index>, context: Int = 20)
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

    // 实例方法包装，供 extension 内调用
    private func makeSnippet(text: String, matchRange: Range<String.Index>)
        -> (text: String, range: Range<String.Index>) {
        Self.makeSnippet(text: text, matchRange: matchRange)
    }
}
