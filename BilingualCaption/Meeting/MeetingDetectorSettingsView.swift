// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI

final class MeetingDetectorSettingsState: ObservableObject {
    @Published var autoStart: Bool {
        didSet {
            Task { @MainActor in MeetingDetector.shared.autoStartEnabled = autoStart }
        }
    }
    init() {
        autoStart = UserDefaults.standard.object(forKey: SettingsKey.meetingAutoStart.rawValue) as? Bool ?? true
    }
}

struct MeetingDetectorSettingsView: View {
    @ObservedObject var detector = MeetingDetector.shared
    @StateObject private var settings = MeetingDetectorSettingsState()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle("检测到会议 App 时自动提示开始录制", isOn: $settings.autoStart)

            HStack(spacing: 6) {
                Circle()
                    .fill(detector.detectedApp != nil ? Color.green : Color.secondary)
                    .frame(width: 8, height: 8)
                if let app = detector.detectedApp {
                    Text("当前检测到：\(app)").foregroundColor(.green)
                } else {
                    Text("未检测到运行中的会议 App").foregroundColor(.secondary)
                }
            }

            Divider()

            Text("支持自动检测以下会议应用：")
                .font(.caption).foregroundColor(.secondary)
            Text("Zoom · Microsoft Teams · 腾讯会议 · 钉钉 · FaceTime · Webex · 飞书")
                .font(.caption).foregroundColor(.secondary)

            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
