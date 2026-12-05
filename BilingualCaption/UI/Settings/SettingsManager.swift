// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation
import Combine

final class SettingsManager: ObservableObject {
    static let shared = SettingsManager()

    @Published var vadThreshold: Double {
        didSet { UserDefaults.standard.set(vadThreshold, forKey: SettingsKey.vadThreshold.rawValue) }
    }
    @Published var silenceMs: Double {
        didSet { UserDefaults.standard.set(silenceMs, forKey: SettingsKey.silenceMs.rawValue) }
    }
    @Published var speakerPauseMs: Double {
        didSet { UserDefaults.standard.set(speakerPauseMs, forKey: SettingsKey.speakerPauseMs.rawValue) }
    }
    @Published var panelOpacity: Double {
        didSet { UserDefaults.standard.set(panelOpacity, forKey: SettingsKey.panelOpacity.rawValue) }
    }
    @Published var subtitleDemoMode: Bool {
        didSet { UserDefaults.standard.set(subtitleDemoMode, forKey: SettingsKey.subtitleDemoMode.rawValue) }
    }
    @Published var confidenceFilter: Double {
        didSet { UserDefaults.standard.set(confidenceFilter, forKey: SettingsKey.confidenceFilter.rawValue) }
    }
    @Published var dataMode: String {
        didSet { UserDefaults.standard.set(dataMode, forKey: SettingsKey.dataMode.rawValue) }
    }

    private init() {
        vadThreshold = UserDefaults.standard.double(forKey: SettingsKey.vadThreshold.rawValue).nonZeroOrDefault(0.5)
        silenceMs = UserDefaults.standard.double(forKey: SettingsKey.silenceMs.rawValue).nonZeroOrDefault(800)
        speakerPauseMs = UserDefaults.standard.double(forKey: SettingsKey.speakerPauseMs.rawValue).nonZeroOrDefault(2000)
        panelOpacity = UserDefaults.standard.double(forKey: SettingsKey.panelOpacity.rawValue).nonZeroOrDefault(0.78)
        confidenceFilter = UserDefaults.standard.double(forKey: SettingsKey.confidenceFilter.rawValue).nonZeroOrDefault(0.65)
        dataMode = UserDefaults.standard.string(forKey: SettingsKey.dataMode.rawValue) ?? "strict_offline"
        subtitleDemoMode = UserDefaults.standard.bool(forKey: SettingsKey.subtitleDemoMode.rawValue)
    }
}

private extension Double {
    func nonZeroOrDefault(_ fallback: Double) -> Double {
        self == 0 ? fallback : self
    }
}
