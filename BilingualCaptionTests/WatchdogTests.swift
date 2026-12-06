// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
// Step 1/C6: 看门狗 + 触发条件纯函数单测

import Testing
import Foundation
@testable import BilingualCaption

@Suite("SV 看门狗触发条件")
struct WatchdogTests {

    // MARK: - svWatchdogShouldFire（gap 诊断日志条件，保留原 5 测）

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

    // MARK: - svDecodeIsStuck（必改三：decode 时间戳制，替代 Int.max 哨兵）

    @Test("decode 已跑 15s → 判定 wedge")
    func stuck_whenDecodeTimeout() {
        let start = Date().addingTimeInterval(-15)   // 15 秒前开始
        #expect(svDecodeIsStuck(decodeStartDate: start, isTranscribing: true))
    }

    @Test("decode 仅跑 5s → 不判定 wedge（慢但未死）")
    func notStuck_whenShortDecode() {
        let start = Date().addingTimeInterval(-5)
        #expect(!svDecodeIsStuck(decodeStartDate: start, isTranscribing: true))
    }

    @Test("decodeStartDate=nil → 未在 decode，不触发")
    func notStuck_whenNilDate() {
        #expect(!svDecodeIsStuck(decodeStartDate: nil, isTranscribing: true))
    }

    // MARK: - svShouldTrigger（必改四：删 speechCount 守卫后的触发纯函数）

    @Test("无 speech 计数时 silence 条件满足 → 触发（必改四验收）")
    func trigger_silence_withoutSpeechGuard() {
        // speechSampleCount 为 0，仍应触发——守卫已删
        let reason = svShouldTrigger(silenceSampleCount: 48_001, audioBufferCount: 1000)
        #expect(reason == "silence")
    }

    @Test("无 speech 计数时 maxBuf 条件满足 → 触发")
    func trigger_maxBuf_withoutSpeechGuard() {
        let reason = svShouldTrigger(silenceSampleCount: 0, audioBufferCount: 480_001)
        #expect(reason == "maxBuf")
    }

    @Test("maxBuf 优先于 silence（双条件同时满足时 maxBuf 先出）")
    func trigger_maxBuf_takesPreference() {
        let reason = svShouldTrigger(silenceSampleCount: 50_000, audioBufferCount: 490_000)
        #expect(reason == "maxBuf")
    }

    @Test("isTranscribing=true → nil（decode 中不重入）")
    func trigger_blocked_isTranscribing() {
        let reason = svShouldTrigger(silenceSampleCount: 50_000, audioBufferCount: 500_000, isTranscribing: true)
        #expect(reason == nil)
    }

    @Test("两个条件都未满足 → nil（正常积累中）")
    func trigger_noCondition_noTrigger() {
        let reason = svShouldTrigger(silenceSampleCount: 1000, audioBufferCount: 10_000)
        #expect(reason == nil)
    }
}
