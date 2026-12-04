// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import AppKit
import Foundation

@MainActor
final class MeetingDetector: ObservableObject {
    static let shared = MeetingDetector()

    @Published var detectedApp: String? = nil
    @Published var isMonitoring = false
    @Published var autoStartEnabled: Bool {
        didSet { UserDefaults.standard.set(autoStartEnabled, forKey: SettingsKey.meetingAutoStart.rawValue) }
    }

    private let meetingApps: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams2": "Microsoft Teams",
        "com.microsoft.teams": "Microsoft Teams",
        "com.tencent.meeting": "腾讯会议",
        "com.alibaba.DingTalk": "钉钉",
        "com.apple.FaceTime": "FaceTime",
        "com.apple.facetime": "FaceTime",
        "com.cisco.webex.meetings": "Webex",
        "com.ringcentral.glip": "RingCentral",
        "com.feishu.FeishuPro": "飞书",
    ]

    private var appLaunchObserver: Any?
    private var appTerminateObserver: Any?
    weak var captureManager: AudioCaptureManager?

    private init() {
        autoStartEnabled = UserDefaults.standard.object(forKey: SettingsKey.meetingAutoStart.rawValue) as? Bool ?? true
    }

    func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true
        checkRunningApps()

        appLaunchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleId = app.bundleIdentifier else { return }
            Task { @MainActor in
                self?.handleAppEvent(bundleId: bundleId, appName: app.localizedName ?? bundleId, launched: true)
            }
        }

        appTerminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleId = app.bundleIdentifier else { return }
            Task { @MainActor in
                self?.handleAppEvent(bundleId: bundleId, appName: "", launched: false)
            }
        }
    }

    func stopMonitoring() {
        if let obs = appLaunchObserver { NSWorkspace.shared.notificationCenter.removeObserver(obs) }
        if let obs = appTerminateObserver { NSWorkspace.shared.notificationCenter.removeObserver(obs) }
        isMonitoring = false
        detectedApp = nil
    }

    private func checkRunningApps() {
        for app in NSWorkspace.shared.runningApplications {
            guard let bundleId = app.bundleIdentifier,
                  let name = meetingApps[bundleId] else { continue }
            detectedApp = name
            // Don't auto-alert for already-running apps on startup
            break
        }
    }

    private func handleAppEvent(bundleId: String, appName: String, launched: Bool) {
        guard let meetingName = meetingApps[bundleId] else { return }
        if launched {
            detectedApp = meetingName
            if autoStartEnabled { showAlert(appName: meetingName) }
        } else {
            if detectedApp == meetingName { detectedApp = nil }
        }
    }

    private func showAlert(appName: String) {
        let alert = NSAlert()
        alert.messageText = "检测到 \(appName)"
        alert.informativeText = "是否开始录制会议并显示实时字幕？"
        alert.addButton(withTitle: "开始录制")
        alert.addButton(withTitle: "稍后")
        alert.alertStyle = .informational
        if alert.runModal() == .alertFirstButtonReturn {
            Task {
                do { try await captureManager?.startRecording() }
                catch { NSLog("[Parlavox] MeetingDetector 自动录制启动失败: %@", error.localizedDescription) }
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}
