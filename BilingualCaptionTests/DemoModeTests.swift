// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation

// MARK: - Mirror：与主模块同逻辑的本地副本

private struct TSegment: Identifiable {
    enum SegType { case final_, partial }
    let id = UUID()
    var type: SegType
    var originalText: String
    var translatedText: String?
}

private func demoRowText(original: String, translated: String?) -> String {
    if let t = translated, !t.isEmpty { return t }
    return original
}

private func demoSlice(segments: [TSegment]) -> [TSegment] {
    let finals   = Array(segments.filter { $0.type == .final_  }.suffix(1))
    let partials = Array(segments.filter { $0.type == .partial }.suffix(1))
    return finals + partials
}

// MARK: - demoRowText

@Suite("demoRowText")
struct DemoRowTextTests {

    @Test("有译文 → 返回译文")
    func withTranslation() {
        #expect(demoRowText(original: "Hello", translated: "你好") == "你好")
    }

    @Test("译文 nil → 回落原文")
    func nilTranslation() {
        #expect(demoRowText(original: "Hello", translated: nil) == "Hello")
    }

    @Test("译文空串 → 回落原文")
    func emptyTranslation() {
        #expect(demoRowText(original: "Hello", translated: "") == "Hello")
    }
}

// MARK: - demoSlice

@Suite("demoSlice")
struct DemoSliceTests {

    @Test("3 条 final + 1 条 partial → 最后 1 条 final + partial（共 2 行，final 在前）")
    func threeFinalOnePar() {
        let segs = [
            TSegment(type: .final_,  originalText: "F1"),
            TSegment(type: .final_,  originalText: "F2"),
            TSegment(type: .final_,  originalText: "F3"),
            TSegment(type: .partial, originalText: "P1"),
        ]
        let result = demoSlice(segments: segs)
        #expect(result.count == 2)
        #expect(result[0].originalText == "F3")
        #expect(result[1].originalText == "P1")
    }

    @Test("只有 final 无 partial → 1 行")
    func onlyFinal() {
        let segs = [TSegment(type: .final_, originalText: "F1")]
        #expect(demoSlice(segments: segs).count == 1)
    }

    @Test("空数组 → 空数组")
    func emptyInput() {
        #expect(demoSlice(segments: []).isEmpty)
    }
}
