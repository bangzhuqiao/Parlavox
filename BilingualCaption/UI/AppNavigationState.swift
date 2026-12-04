import SwiftUI

enum NavDestination: String, CaseIterable, Hashable {
    case subtitle   = "会议字幕"
    case summary    = "AI 总结"
    case notes      = "笔记"
    case transcribe = "离线转写"
    case backup     = "备份"
    case statistics = "统计"
    case settings   = "设置"

    var icon: String {
        switch self {
        case .subtitle:   return "waveform.and.mic"
        case .summary:    return "sparkles"
        case .notes:      return "note.text"
        case .transcribe: return "doc.badge.gearshape"
        case .backup:     return "externaldrive"
        case .statistics: return "chart.bar.fill"
        case .settings:   return "gear"
        }
    }
}

final class AppNavigationState: ObservableObject {
    @Published var selected: NavDestination = .subtitle
}
