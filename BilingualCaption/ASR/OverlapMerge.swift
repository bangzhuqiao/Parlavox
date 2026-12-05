// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
//
// mergeOverlap：SenseVoice 30s 窗口边界去重（P0-A.3 标点容错版）。
// 纯函数，mirror 测试覆盖。

import Foundation

/// 字符级前后缀重叠去重：找 a 的最长后缀与 b 的最长前缀的公共部分，
/// 返回去掉该重叠前缀后的 b（中文按字、英文按字母，天然兼容）。
///
/// 标点容错（P0-A.3）：匹配前剥离 a 尾部标点/空白，定位后输出保留 a 原文。
/// 已知 limitation：同音异字（欧松版/欧松板）导致字符不相等时匹配失败，
/// 属窗口边界的固有问题，spike 阶段可接受。
///
/// - Parameters:
///   - a: 已累积文本
///   - b: 新窗口文本
///   - maxLookback: 最多向前看的字符数（防超长段误匹配）
func mergeOverlap(_ a: String, _ b: String, maxLookback: Int = 100) -> String {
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
        if aForMatch[(aForMatch.count - len)...] == bChars[..<len] {
            bestLen = len
        }
    }
    return String(bChars.dropFirst(bestLen))
}
