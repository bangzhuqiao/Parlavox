// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation
import SwiftUI

extension TimeInterval {
    var durationString: String {
        let total = Int(self)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%02d:%02d", m, s)
    }
}

extension Int {
    var durationString: String { TimeInterval(self).durationString }
}

extension Color {
    /// 说话人确定性配色（色板与哈希勿动，提取自原 SubtitleScrollView 私有实现）。
    /// 用 unicodeScalars reduce 而非 hashValue——后者进程间随机化，配色会变。
    static func speaker(for name: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.22, green: 0.33, blue: 0.75), // 钴蓝
            Color(red: 0.15, green: 0.50, blue: 0.38), // 翡翠
            Color(red: 0.78, green: 0.52, blue: 0.12), // 琥珀
            Color(red: 0.55, green: 0.28, blue: 0.72), // 紫
            Color(red: 0.68, green: 0.14, blue: 0.26), // 茜红
        ]
        let h = name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(h) % palette.count]
    }
}
