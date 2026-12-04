// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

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
