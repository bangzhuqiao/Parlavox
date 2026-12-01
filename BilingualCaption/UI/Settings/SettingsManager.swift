import Foundation
import Combine

final class SettingsManager: ObservableObject {
    static let shared = SettingsManager()

    @Published var vadThreshold: Double {
        didSet { UserDefaults.standard.set(vadThreshold, forKey: "vadThreshold") }
    }
    @Published var silenceMs: Double {
        didSet { UserDefaults.standard.set(silenceMs, forKey: "silenceMs") }
    }
    @Published var speakerPauseMs: Double {
        didSet { UserDefaults.standard.set(speakerPauseMs, forKey: "speakerPauseMs") }
    }
    @Published var panelOpacity: Double {
        didSet { UserDefaults.standard.set(panelOpacity, forKey: "panelOpacity") }
    }
    @Published var confidenceFilter: Double {
        didSet { UserDefaults.standard.set(confidenceFilter, forKey: "confidenceFilter") }
    }
    @Published var dataMode: String {
        didSet { UserDefaults.standard.set(dataMode, forKey: "dataMode") }
    }

    private init() {
        vadThreshold = UserDefaults.standard.double(forKey: "vadThreshold").nonZeroOrDefault(0.5)
        silenceMs = UserDefaults.standard.double(forKey: "silenceMs").nonZeroOrDefault(800)
        speakerPauseMs = UserDefaults.standard.double(forKey: "speakerPauseMs").nonZeroOrDefault(2000)
        panelOpacity = UserDefaults.standard.double(forKey: "panelOpacity").nonZeroOrDefault(0.78)
        confidenceFilter = UserDefaults.standard.double(forKey: "confidenceFilter").nonZeroOrDefault(0.65)
        dataMode = UserDefaults.standard.string(forKey: "dataMode") ?? "strict_offline"
    }
}

private extension Double {
    func nonZeroOrDefault(_ fallback: Double) -> Double {
        self == 0 ? fallback : self
    }
}
