// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Mirror：与主模块同逻辑的本地副本（mirror 模式）
private func fitLeftWidth(textWidths: [CGFloat]) -> CGFloat {
    min(240, max(140, (textWidths.max() ?? 0) + 82))
}
private func resolveColumnWidth(manual: CGFloat, auto: CGFloat) -> CGFloat { manual > 0 ? manual : auto }
private func clampLeftWidth(_ w: CGFloat) -> CGFloat { min(240, max(140, w)) }
private func clampListWidth(_ w: CGFloat) -> CGFloat { min(320, max(200, w)) }

// MARK: - fitLeftWidth

@Suite("fitLeftWidth")
struct FitLeftWidthTests {

    @Test("空数组 → 140 下限")
    func emptyReturnsMin() {
        #expect(fitLeftWidth(textWidths: []) == 140)
    }

    @Test("textWidths 含 300 → 240 上限封顶")
    func largeTextCaps() {
        #expect(fitLeftWidth(textWidths: [300]) == 240)
    }

    @Test("单调性：文本更宽 → 列宽不减小（钳制区间内）")
    func monotone() {
        let w1 = fitLeftWidth(textWidths: [60])
        let w2 = fitLeftWidth(textWidths: [100])
        #expect(w2 >= w1)
    }

    @Test("中间值无截断")
    func midValue() {
        // textWidth=80 → 80+82=162，在 [140,240] 内
        #expect(fitLeftWidth(textWidths: [80]) == 162)
    }

    @Test("下限边界：textWidth=0 → 140")
    func lowerBound() {
        #expect(fitLeftWidth(textWidths: [0]) == 140)
    }

    @Test("上限边界：textWidth=158 → 240")
    func upperBound() {
        // 158+82=240 恰好封顶
        #expect(fitLeftWidth(textWidths: [158]) == 240)
    }
}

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
        // CGFloat 存储为 Double，负数 > 0 为 false
        #expect(resolveColumnWidth(manual: -1, auto: 200) == 200)
    }
}

// MARK: - clampLeftWidth

@Suite("clampLeftWidth")
struct ClampLeftWidthTests {

    @Test("139 → 140 下限")
    func clampLow() {
        #expect(clampLeftWidth(139) == 140)
    }

    @Test("140 保持")
    func atLower() {
        #expect(clampLeftWidth(140) == 140)
    }

    @Test("241 → 240 上限")
    func clampHigh() {
        #expect(clampLeftWidth(241) == 240)
    }

    @Test("240 保持")
    func atUpper() {
        #expect(clampLeftWidth(240) == 240)
    }

    @Test("中间值不变")
    func midRange() {
        #expect(clampLeftWidth(190) == 190)
    }
}

// MARK: - clampListWidth

@Suite("clampListWidth")
struct ClampListWidthTests {

    @Test("199 → 200 下限")
    func clampLow() {
        #expect(clampListWidth(199) == 200)
    }

    @Test("200 保持")
    func atLower() {
        #expect(clampListWidth(200) == 200)
    }

    @Test("321 → 320 上限")
    func clampHigh() {
        #expect(clampListWidth(321) == 320)
    }

    @Test("320 保持")
    func atUpper() {
        #expect(clampListWidth(320) == 320)
    }
}
