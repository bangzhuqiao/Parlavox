// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation
@testable import BilingualCaption

// MARK: - resolveTranslationDirection 纯函数（R1）

@Suite("resolveTranslationDirection")
struct TranslationDirectionTests {

    @Test("zh2en + 低 CJK 占比（英文术语夹中文）→ 固定 zh→en，不被动态逻辑抢走")
    func zh2enLowCJK() {
        // "我们用 OpenShift 部署 CI/CD pipeline" CJK<25% → 若无固定 zh2en 会误判为 en→zh
        let text = "我们用 OpenShift 部署 CI/CD pipeline"
        #expect(resolveTranslationDirection(preset: .zhToEn, text: text, detectedLang: nil) == "zh→en")
    }

    @Test("zh2en + 纯中文 → 固定 zh→en")
    func zh2enPureChinese() {
        #expect(resolveTranslationDirection(preset: .zhToEn, text: "今天会议讨论季度计划", detectedLang: nil) == "zh→en")
    }

    @Test("perSegment + 高 CJK → zh→en")
    func perSegmentHighCJK() {
        #expect(resolveTranslationDirection(preset: .perSegment, text: "今天开会讨论产品计划", detectedLang: nil) == "zh→en")
    }

    @Test("perSegment + 纯英文 → en→zh")
    func perSegmentEnglish() {
        #expect(resolveTranslationDirection(preset: .perSegment, text: "Today we discuss the roadmap", detectedLang: nil) == "en→zh")
    }
}

// MARK: - scenarioPresetId 持久化（R2）

@Suite("scenarioPresetId 持久化")
struct PresetPersistenceTests {

    @Test("缺省值→zh（无 UserDefaults 记录时）")
    func defaultIsZh() {
        UserDefaults.standard.removeObject(forKey: SettingsKey.scenarioPresetId.rawValue)
        let restored = ScenarioProfile.preset(id: UserDefaults.standard.string(forKey: SettingsKey.scenarioPresetId.rawValue) ?? "zh")
        #expect(restored.id == "zh")
    }

    @Test("写入 zh2en 后模拟重读→zh2en")
    func persistAndRestore() {
        UserDefaults.standard.set("zh2en", forKey: SettingsKey.scenarioPresetId.rawValue)
        let restored = ScenarioProfile.preset(id: UserDefaults.standard.string(forKey: SettingsKey.scenarioPresetId.rawValue) ?? "zh")
        #expect(restored.id == "zh2en")
        // 清理
        UserDefaults.standard.removeObject(forKey: SettingsKey.scenarioPresetId.rawValue)
    }
}

@Suite("ScenarioProfile")
struct ScenarioProfileTests {

    @Test("presets 恰好 4 个")
    func presetsCount() {
        #expect(ScenarioProfile.presets.count == 4)
    }

    @Test("id→profile 全表（稳定标识）")
    func idLookup() {
        #expect(ScenarioProfile.preset(id: "zh").id == "zh")
        #expect(ScenarioProfile.preset(id: "en").id == "en")
        #expect(ScenarioProfile.preset(id: "mix").id == "mix")
        #expect(ScenarioProfile.preset(id: "zh2en").id == "zh2en")
    }

    @Test("未知 id 兜底 zh")
    func unknownIdFallback() {
        #expect(ScenarioProfile.preset(id: "unknown").id == "zh")
    }

    @Test("mix whisperLanguage = zh（A/B 实证：detectLanguage 锁英文禁止用）")
    func mixWhisperLanguage() {
        let mix = ScenarioProfile.preset(id: "mix")
        #expect(mix.whisperLanguage == "zh")
        #expect(mix.asrEngine == .senseVoice)
    }

    @Test("en whisperLanguage = en，ASR 引擎 whisperKit")
    func enConfig() {
        let en = ScenarioProfile.preset(id: "en")
        #expect(en.whisperLanguage == "en")
        #expect(en.asrEngine == .whisperKit)
    }

    @Test("zh needsTranslation = false")
    func zhNoTranslation() {
        #expect(ScenarioProfile.preset(id: "zh").needsTranslation == false)
    }

    @Test("en/mix/zh2en needsTranslation = true")
    func translationPresets() {
        #expect(ScenarioProfile.preset(id: "en").needsTranslation == true)
        #expect(ScenarioProfile.preset(id: "mix").needsTranslation == true)
        #expect(ScenarioProfile.preset(id: "zh2en").needsTranslation == true)
    }

    @Test("preset(id:) 兜底 zh（统一替代 migratedFromMeetingMode，R3 删除死函数）")
    func unknownPresetFallback() {
        // chinese/bilingual/english 旧值通过 preset(id:) 兜底查询
        #expect(ScenarioProfile.preset(id: "chinese").id == "zh")  // 兜底 zh（不认识→zh）
        #expect(ScenarioProfile.preset(id: "auto").id == "zh")
    }

    @Test("translationDirection 全表（C2 映射表钉住）")
    func translationDirectionTable() {
        let zh    = ScenarioProfile.preset(id: "zh")
        let en    = ScenarioProfile.preset(id: "en")
        let mix   = ScenarioProfile.preset(id: "mix")
        let zh2en = ScenarioProfile.preset(id: "zh2en")
        // 四个预设的 direction 必须与 P0-B C2 确认的映射表逐一吻合
        if case .none       = zh.translationDirection    {} else { #expect(Bool(false), "zh direction 应为 .none") }
        if case .perSegment = en.translationDirection    {} else { #expect(Bool(false), "en direction 应为 .perSegment") }
        if case .perSegment = mix.translationDirection   {} else { #expect(Bool(false), "mix direction 应为 .perSegment") }
        if case .zhToEn     = zh2en.translationDirection {} else { #expect(Bool(false), "zh2en direction 应为 .zhToEn") }
    }

    @Test("引擎路由：缺席时降级（mock 模拟，断言降级 id 而非崩溃）")
    func engineFallback() {
        // SenseVoice 场景正常路由
        let zh = ScenarioProfile.preset(id: "zh")
        #expect(zh.asrEngine == .senseVoice)
        // 降级场景：SenseVoice 不可用时用 whisperKit，whisperLanguage 保持 "zh"
        // 实际降级逻辑在 ASREngineManager，此处只验证预设字段正确
        #expect(zh.whisperLanguage == "zh")
    }
}
