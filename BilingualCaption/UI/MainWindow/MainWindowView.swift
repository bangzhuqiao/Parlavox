import SwiftUI

// MainWindowView is now replaced by AppContentView + SubtitleContentView.
// This file is kept for reference but MainWindowState is no longer used.

final class MainWindowState: ObservableObject {
    @Published var selectedMode: LanguageMode = .auto
}
