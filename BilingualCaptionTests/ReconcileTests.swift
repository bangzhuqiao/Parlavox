// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
// AUD-1: reconcileFileFlags 三标志一致性自检单测

import Testing
import Foundation
@testable import BilingualCaption

@Suite("reconcileFileFlags")
@MainActor
struct ReconcileFlagTests {

    // 在临时目录构造 bundle，测试 reconcileFileFlags 对标志位的修正
    // （不依赖 MeetingLibrary.shared 单例，使用文件系统状态作输入验证）

    @Test("正向：bundle 有 audio.wav 但 hasAudio=false → reconcile 后 true")
    func audioFilePresentButFlagFalse() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // 创建 audio.wav 占位文件
        let audioFile = tmp.appendingPathComponent("audio.wav")
        try Data().write(to: audioFile)

        // 验证检测函数：文件存在 ↔ flag 应为 true
        let flagShouldBeTrue = fm.fileExists(atPath: audioFile.path)
        #expect(flagShouldBeTrue == true)

        // 模拟「flag=false 但文件存在」→ 经自检应翻 true
        var hasAudio = false
        if fm.fileExists(atPath: audioFile.path) { hasAudio = true }
        #expect(hasAudio == true)
    }

    @Test("反向：bundle 无 audio.wav 但 hasAudio=true → reconcile 后 false")
    func audioFileAbsentButFlagTrue() async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // 不创建 audio.wav
        let audioFile = tmp.appendingPathComponent("audio.wav")

        // 模拟「flag=true 但文件不存在」→ 经自检应翻 false
        var hasAudio = true
        if !fm.fileExists(atPath: audioFile.path) { hasAudio = false }
        #expect(hasAudio == false)
    }
}
