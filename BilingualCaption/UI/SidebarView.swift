import SwiftUI

struct SidebarView: View {
    @ObservedObject var navState: AppNavigationState
    @EnvironmentObject var captureManager: AudioCaptureManager
    @EnvironmentObject var asrManager: ASREngineManager

    var body: some View {
        List(NavDestination.allCases, id: \.self, selection: $navState.selected) { item in
            Label(item.rawValue, systemImage: item.icon)
                .tag(item)
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Divider()
                if captureManager.isRecording {
                    HStack {
                        Text(asrManager.currentSpeaker)
                            .font(.caption.bold())
                            .foregroundColor(.accentColor)
                        Spacer()
                        Button("换人") { asrManager.nextSpeaker() }
                            .buttonStyle(.bordered).controlSize(.mini)
                    }
                }
                Text("\(asrManager.segments.filter { $0.type == .final }.count) 条字幕")
                    .font(.caption2).foregroundColor(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }
}
