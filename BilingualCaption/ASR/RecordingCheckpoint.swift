// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

/// 每5分钟将录音中的 segments 写盘，防止App崩溃导致长会议内容丢失。
/// 正常停止后自动删除；下次启动检测到残留时提供恢复入口。
@MainActor
final class RecordingCheckpoint {
    static let shared = RecordingCheckpoint()

    private let url: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BilingualCaption/recording_checkpoint.json")
    }()

    private var timer: Task<Void, Never>?

    struct Payload: Codable {
        let recordingStartMs: Int64
        let meetingMode: String
        let savedAt: Date
        let segments: [TranscriptSegment]
    }

    // MARK: - 录音期间

    // mode: String = preset.displayName（P0-B 迁移后传 ScenarioProfile.displayName）
    // 旧崩溃恢复 alert 只用此字串展示，不做路由，安全降级为 zh 预设
    func startCheckpointing(startMs: Int64, mode: String, segmentsProvider: @escaping @MainActor () -> [TranscriptSegment]) {
        stopCheckpointing()
        timer = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5 * 60 * 1_000_000_000)   // 每5分钟
                guard !Task.isCancelled else { break }
                let segs = segmentsProvider()
                guard !segs.isEmpty else { continue }
                self.write(Payload(recordingStartMs: startMs, meetingMode: mode,
                                   savedAt: Date(), segments: segs))
            }
        }
    }

    func stopCheckpointing() {
        timer?.cancel()
        timer = nil
    }

    /// 正常停止后调用：删除 checkpoint，不再需要恢复
    func clear() {
        stopCheckpointing()
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - 崩溃恢复

    var pendingRecovery: Payload? {
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        // 超过24小时的 checkpoint 视为过期，自动丢弃
        if Date().timeIntervalSince(payload.savedAt) > 86400 {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return payload
    }

    // MARK: - Private

    private func write(_ payload: Payload) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private init() {}
}
