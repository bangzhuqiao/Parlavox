// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
// Step 1 / C6-VAD: 看门狗 + 触发条件 + 节流 + skip-silence + 幻觉过滤 纯函数单测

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

    // MARK: - svDecodeIsStuck（decode 时间戳制）

    @Test("decode 已跑 15s → 判定 wedge")
    func stuck_whenDecodeTimeout() {
        let start = Date().addingTimeInterval(-15)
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

    // MARK: - svShouldTrigger（含 C2 periodic 路径）

    @Test("无 speech 计数时 silence 条件满足 → silence")
    func trigger_silence_withoutSpeechGuard() {
        #expect(svShouldTrigger(silenceSampleCount: 48_001, audioBufferCount: 1_000) == "silence")
    }

    @Test("无 speech 计数时 maxBuf 条件满足 → maxBuf")
    func trigger_maxBuf_withoutSpeechGuard() {
        #expect(svShouldTrigger(silenceSampleCount: 0, audioBufferCount: 480_001) == "maxBuf")
    }

    @Test("maxBuf 优先于 silence")
    func trigger_maxBuf_takesPreference() {
        #expect(svShouldTrigger(silenceSampleCount: 50_000, audioBufferCount: 490_000) == "maxBuf")
    }

    @Test("isTranscribing=true → nil（decode 中不重入）")
    func trigger_blocked_isTranscribing() {
        #expect(svShouldTrigger(silenceSampleCount: 50_000, audioBufferCount: 500_000, isTranscribing: true) == nil)
    }

    @Test("两个条件都未满足 → nil（正常积累中）")
    func trigger_noCondition_noTrigger() {
        #expect(svShouldTrigger(silenceSampleCount: 1_000, audioBufferCount: 10_000) == nil)
    }

    @Test("C2: speech ≥ 240000 → periodic 触发（连续语音 15s 兜底）")
    func trigger_periodic_when_speech_exceeds_threshold() {
        #expect(svShouldTrigger(silenceSampleCount: 0, audioBufferCount: 1_000,
                                speechSamplesSinceLastDecode: 240_001) == "periodic")
    }

    // MARK: - svIsThrottled（节流保险丝）

    @Test("距上次 decode <3s → 节流阻塞")
    func throttle_blocks_toosoon() {
        #expect(svIsThrottled(msSinceLastDecode: 2_999, newSamplesAdded: 32_000))
    }

    @Test("新增 samples <1s → 节流阻塞")
    func throttle_blocks_toofewsamples() {
        #expect(svIsThrottled(msSinceLastDecode: 5_000, newSamplesAdded: 15_999))
    }

    @Test("间隔≥3s 且新增≥1s → 节流放行")
    func throttle_passes() {
        #expect(!svIsThrottled(msSinceLastDecode: 3_001, newSamplesAdded: 16_001))
    }

    // MARK: - svShouldSkipDecode（C5 skip-silence）

    @Test("无 speech + 低能量 → skip")
    func skip_when_no_speech_low_energy() {
        #expect(svShouldSkipDecode(speechSamplesSinceLastDecode: 0, windowMaxAbs: 0.00005))
    }

    @Test("有 speech 计数 → 不 skip（即使低能量）")
    func skip_not_when_has_speech() {
        #expect(!svShouldSkipDecode(speechSamplesSinceLastDecode: 100, windowMaxAbs: 0.00005))
    }

    @Test("高能量 → 不 skip（即使无 speech 计数）")
    func skip_not_when_high_energy() {
        #expect(!svShouldSkipDecode(speechSamplesSinceLastDecode: 0, windowMaxAbs: 0.01))
    }

    // MARK: - svMaxAbs（必改一指标）

    @Test("全零 → 0")
    func maxAbs_zeros() {
        #expect(svMaxAbs([Float](repeating: 0, count: 1600)) == 0)
    }

    @Test("正负混合 → 取最大绝对值")
    func maxAbs_mixed() {
        #expect(svMaxAbs([0.5, -0.8, 0.2]) == 0.8)
    }

    // MARK: - svIsHallucination（C4：能量感知）

    @Test("纯标点 '.' → 幻觉（常开）")
    func hallucination_period_always() {
        #expect(svIsHallucination(".", windowMaxAbs: 1.0))   // 高能量也过滤
    }

    @Test("纯标点 '。' → 幻觉（常开）")
    func hallucination_ideographic_period() {
        #expect(svIsHallucination("。", windowMaxAbs: 0.5))
    }

    @Test("'I.' 低能量窗 → 幻觉")
    func hallucination_I_dot_low_energy() {
        #expect(svIsHallucination("I.", windowMaxAbs: 0.00005))
    }

    @Test("'I.' 高能量窗 → 非幻觉（mix preset 合法英文）")
    func hallucination_I_dot_high_energy() {
        #expect(!svIsHallucination("I.", windowMaxAbs: 0.01))
    }

    @Test("正常中文 '你好' → 非幻觉")
    func hallucination_valid_chinese() {
        #expect(!svIsHallucination("你好", windowMaxAbs: 0.00005))
    }

    @Test("正常英文 'Hello.' → 非幻觉")
    func hallucination_valid_english() {
        #expect(!svIsHallucination("Hello.", windowMaxAbs: 0.00005))
    }
}
