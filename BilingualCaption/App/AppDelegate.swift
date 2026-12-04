// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import AppKit
import SwiftUI
import Carbon

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 最先注入 HF 镜像环境变量（必须在 WhisperKit/Hub 任何代码运行前）
        DownloadMirrorManager.shared.apply()

        NSApp.setActivationPolicy(.regular)
        Task { PyannoteService.shared.start() }
        cleanupOldAudio()
    }

    private func cleanupOldAudio() {
        let days = UserDefaults.standard.integer(forKey: SettingsKey.audioRetentionDays.rawValue)
        guard days > 0 else { return }  // 0 or unset = keep forever
        let sessionsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BilingualCaption/sessions")
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: sessionsDir, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles
        ) else { return }
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else { return }
        for dir in contents {
            if let created = try? dir.resourceValues(forKeys: [.creationDateKey]).creationDate,
               created < cutoff {
                try? FileManager.default.removeItem(at: dir)
                print("🗑️ 自动清理过期录音: \(dir.lastPathComponent)")
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in menu bar even after main window closed
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        PyannoteService.shared.stop()
        GlobalHotkeyManager.shared.unregister()
    }
}
