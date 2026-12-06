// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
// Step 1 EMR-M1: svWatchdogShouldFire 纯函数单测

import Testing
@testable import BilingualCaption

@Suite("SV 看门狗触发条件")
struct WatchdogTests {

    @Test("gap≥10s + isTranscribing=true → 应触发")
    func fire_when_stuck_over_threshold() {
        #expect(svWatchdogShouldFire(gapMs: 10_001, isTranscribing: true))
    }

    @Test("gap 恰好等于阈值 → 触发（边界）")
    func fire_at_exact_threshold() {
        #expect(svWatchdogShouldFire(gapMs: 10_000, isTranscribing: true))
    }

    @Test("gap<10s → 不触发（decode 只是慢，非死）")
    func noFire_when_gap_under_threshold() {
        #expect(!svWatchdogShouldFire(gapMs: 9_999, isTranscribing: true))
    }

    @Test("gap≥10s + isTranscribing=false → 不触发（已正常完成）")
    func noFire_when_not_transcribing() {
        #expect(!svWatchdogShouldFire(gapMs: 11_000, isTranscribing: false))
    }

    @Test("自定义阈值 5s：gap=5001ms + isTranscribing=true → 触发")
    func fire_custom_threshold() {
        #expect(svWatchdogShouldFire(gapMs: 5_001, isTranscribing: true, thresholdMs: 5_000))
    }
}
