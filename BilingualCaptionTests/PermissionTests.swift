// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
// Step 1 EMR-M1: svValidateMicStatus 纯函数单测（必改 2 注入式）

import Testing
import AVFoundation
@testable import BilingualCaption

@Suite("麦克风权限预检")
struct PermissionTests {

    @Test("denied → throws AudioCapture code 4")
    func denied_throwsCode4() throws {
        #expect(throws: NSError.self) {
            try svValidateMicStatus(.denied)
        }
        do {
            try svValidateMicStatus(.denied)
        } catch let e as NSError {
            #expect(e.domain == "AudioCapture")
            #expect(e.code == 4)
            #expect(e.localizedDescription.contains("麦克风"))
        }
    }

    @Test("restricted → throws AudioCapture code 4")
    func restricted_throwsCode4() {
        do {
            try svValidateMicStatus(.restricted)
        } catch let e as NSError {
            #expect(e.code == 4)
        } catch {
            Issue.record("应抛 NSError，实际: \(error)")
        }
    }

    @Test("authorized → 不抛错")
    func authorized_noThrow() throws {
        try svValidateMicStatus(.authorized)   // 不应抛
    }

    @Test("notDetermined → 不抛错（由 requestMicrophonePermission 处理）")
    func notDetermined_noThrow() throws {
        try svValidateMicStatus(.notDetermined)
    }
}
