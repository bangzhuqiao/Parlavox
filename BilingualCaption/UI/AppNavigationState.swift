// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI

enum NavDestination: String, CaseIterable, Hashable {
    case subtitle   = "会议字幕"
    case notes      = "会议库"
    case transcribe = "离线转写"
    case statistics = "统计"
    case settings   = "设置"

    var icon: String {
        switch self {
        case .subtitle:   return "waveform.and.mic"
        case .notes:      return "archivebox.fill"
        case .transcribe: return "doc.badge.gearshape"
        case .statistics: return "chart.bar.fill"
        case .settings:   return "gear"
        }
    }
}

final class AppNavigationState: ObservableObject {
    @Published var selected: NavDestination = .subtitle
}
