// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

enum NetworkReason: Sendable {
    case modelDownload
    case cloudSummary
    case telemetry
}

enum DataMode: String, Sendable {
    case strictOffline          // 严格离线（默认）
    case cloudSummaryEnabled    // 可选云总结
    case unrestricted           // 无限制（开发调试）
}

protocol NetworkGate: Actor, Sendable {
    func allow(_ reason: NetworkReason) -> Bool
    var currentMode: DataMode { get }
}

actor StrictOfflineGate: NetworkGate {
    let currentMode: DataMode = .strictOffline
    func allow(_ reason: NetworkReason) -> Bool { false }
}

actor FullNetworkGate: NetworkGate {
    var currentMode: DataMode = .strictOffline

    func setMode(_ mode: DataMode) {
        currentMode = mode
    }

    func allow(_ reason: NetworkReason) -> Bool {
        switch currentMode {
        case .strictOffline: return false
        case .cloudSummaryEnabled:
            return reason == .cloudSummary || reason == .modelDownload
        case .unrestricted: return true
        }
    }
}

// Global gate (injected via environment or singleton)
// In offlineRelease target: always StrictOfflineGate
// In fullRelease target: FullNetworkGate, default strictOffline
@MainActor
var appNetworkGate: any NetworkGate = StrictOfflineGate()
