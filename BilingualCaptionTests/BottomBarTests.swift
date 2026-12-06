// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
// C-3: 底栏状态映射单测

import Testing
import Foundation
@testable import BilingualCaption

@Suite("BottomBar 状态映射")
struct BottomBarTests {

    // MARK: - c3EngineChipInfo

    @Test("SenseVoice 正常路由：标签=SenseVoice-Small，非降级，tier=int8")
    func engineChip_senseVoice_normal() {
        let preset = ScenarioProfile.preset(id: "zh")
        let (label, isDegraded, tier) = c3EngineChipInfo(
            preset: preset,
            actualFinalEngine: "SenseVoice",
            loadedModelName: nil)
        #expect(label == "SenseVoice-Small")
        #expect(isDegraded == false)
        #expect(tier == "int8")
    }

    @Test("mix 预设 R6 降级至 WhisperKit：isDegraded=true，标签从 actualFinalEngine 括号内读真实模型")
    func engineChip_mix_degraded_to_whisper() {
        let preset = ScenarioProfile.preset(id: "mix")  // asrEngine=.senseVoice
        // actualFinalEngine 格式：ASREngineManager R2b 置真为 "WhisperKit(model-id)"
        let (label, isDegraded, tier) = c3EngineChipInfo(
            preset: preset,
            actualFinalEngine: "WhisperKit(openai_whisper-small)",
            loadedModelName: nil)   // loadedModelName 不参与文案生成（红旗修复后）
        #expect(isDegraded == true)
        #expect(label.contains("已降级"))
        #expect(label.contains("Small"))   // 从 actualFinalEngine 解析，不硬编码 LV3
        #expect(tier == "fp16")
    }

    @Test("en 预设正常 WhisperKit：非降级，模型名从 actualFinalEngine 括号内读取")
    func engineChip_en_normal_whisper() {
        let preset = ScenarioProfile.preset(id: "en")   // asrEngine=.whisperKit
        let (label, isDegraded, _) = c3EngineChipInfo(
            preset: preset,
            actualFinalEngine: "WhisperKit(openai_whisper-small)",
            loadedModelName: nil)
        #expect(isDegraded == false)
        #expect(label.contains("WKit"))
        #expect(label.contains("Small"))
    }

    @Test("actualFinalEngine 空（非录音中）：label=—")
    func engineChip_notRecording() {
        let preset = ScenarioProfile.preset(id: "zh")
        let (label, isDegraded, tier) = c3EngineChipInfo(
            preset: preset,
            actualFinalEngine: "",
            loadedModelName: nil)
        #expect(label == "—")
        #expect(isDegraded == false)
        #expect(tier == "")
    }

    // MARK: - c3LanguageMode

    @Test("zh 预设 → 语言模式 zh")
    func languageMode_zh() {
        #expect(c3LanguageMode(preset: ScenarioProfile.preset(id: "zh")) == "zh")
    }

    @Test("mix 预设 → 语言模式 auto")
    func languageMode_mix() {
        #expect(c3LanguageMode(preset: ScenarioProfile.preset(id: "mix")) == "auto")
    }

    @Test("en 预设 → 语言模式 en")
    func languageMode_en() {
        #expect(c3LanguageMode(preset: ScenarioProfile.preset(id: "en")) == "en")
    }

    @Test("zh2en 预设 → 语言模式 zh")
    func languageMode_zh2en() {
        #expect(c3LanguageMode(preset: ScenarioProfile.preset(id: "zh2en")) == "zh")
    }
}
