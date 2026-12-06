// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
// AUD-1: MeetingLibrary.detectFileFlags 纯函数 mirror 测试

import Testing
import Foundation
@testable import BilingualCaption

@Suite("detectFileFlags")
@MainActor
struct DetectFileFlagsTests {

    @Test("正向：bundle 有 audio.wav → hasAudio=true，其余=false")
    func audioPresent() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // 只创建 audio.wav
        try Data().write(to: tmp.appendingPathComponent("audio.wav"))

        let flags = MeetingLibrary.detectFileFlags(bundleDir: tmp)
        #expect(flags.hasAudio    == true)
        #expect(flags.hasSummary  == false)
        #expect(flags.hasCorrected == false)
    }

    @Test("反向：bundle 无任何文件 → 三标志全 false")
    func noFiles() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let flags = MeetingLibrary.detectFileFlags(bundleDir: tmp)
        #expect(flags.hasAudio    == false)
        #expect(flags.hasSummary  == false)
        #expect(flags.hasCorrected == false)
    }
}
