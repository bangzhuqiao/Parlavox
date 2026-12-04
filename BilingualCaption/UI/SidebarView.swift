// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI

struct SidebarView: View {
    @ObservedObject var navState: AppNavigationState
    @EnvironmentObject var captureManager: AudioCaptureManager
    @EnvironmentObject var asrManager: ASREngineManager

    var body: some View {
        List(NavDestination.allCases, id: \.self, selection: $navState.selected) { item in
            HStack(spacing: 0) {
                Label(item.rawValue, systemImage: item.icon)
                    .tag(item)
                if item == .subtitle && captureManager.isRecording {
                    Spacer()
                    Circle()
                        .fill(Color.red)
                        .frame(width: 7, height: 7)
                        .padding(.trailing, 4)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            if captureManager.isRecording || !asrManager.segments.isEmpty {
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
                                // Q&A 环节手动换人是最准的实时信号：⌘↩ 立刻开新讲话块
                                .keyboardShortcut(.return, modifiers: .command)
                                .help("下一位发言人（⌘↩）——讲话块从这里起新行")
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
}
