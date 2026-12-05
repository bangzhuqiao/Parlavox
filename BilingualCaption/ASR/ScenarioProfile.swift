// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
//
// ScenarioProfile：4 场景预设体系，取代旧 MeetingMode 3 态。
// 映射表来源：P0-A 三方对决实证 + P0-A.4 主链路审计 + TranslationCoordinator 现状证据。

import Foundation

// MARK: - 枚举

enum ASREngineKind {
    case senseVoice    // 中文/混说/中转英 final 引擎
    case whisperKit    // 英文 final 引擎
}

enum PrimerPolicy {
    case english   // 英文引子（仅 en 预设，热词幻觉风险已知：Anthropic→Ansible 教训）
    case chinese   // 中文引子（热词非空时）
    case none      // 无 primer
}

enum TranslationDirection {
    /// 无翻译
    case none
    /// 按段动态检测：CJK>25%→zh→en，否则→en→zh（旧 bilingual/english 实际行为）
    /// en 预设保留动态行为以覆盖英文会议中夹中文句的边界语义（P0-B C2 确认）
    case perSegment
    /// 固定中→英（zh2en 新场景，SenseVoice zh + Qwen zh→en）
    case zhToEn
}

// MARK: - ScenarioProfile

struct ScenarioProfile: Identifiable, Hashable {
    let id: String                         // 稳定标识，持久化用："zh"/"en"/"mix"/"zh2en"
    let displayName: String
    let icon: String                       // SF Symbol
    let asrEngine: ASREngineKind
    let whisperLanguage: String            // 显式，禁止 nil（A/B 实证：detectLanguage 锁英文）
    let primerPolicy: PrimerPolicy
    let translationDirection: TranslationDirection
    let needsTranslation: Bool             // 翻译链开关
    let sfLocale: String                   // SFSpeechRecognizer partial 引擎 locale

    // MARK: - 工厂预设

    static let presets: [ScenarioProfile] = [
        ScenarioProfile(
            id: "zh", displayName: "中文会议", icon: "text.bubble",
            asrEngine: .senseVoice, whisperLanguage: "zh",
            primerPolicy: .chinese, translationDirection: .none,
            needsTranslation: false, sfLocale: "zh-CN"
        ),
        ScenarioProfile(
            id: "en", displayName: "英文会议", icon: "globe",
            asrEngine: .whisperKit, whisperLanguage: "en",
            primerPolicy: .english, translationDirection: .perSegment,
            needsTranslation: true, sfLocale: "en-US"
            // .perSegment 保留旧 english 动态方向，覆盖英文会议中夹中文句的边界语义（C2 确认）
        ),
        ScenarioProfile(
            id: "mix", displayName: "中英混说", icon: "text.bubble.2",
            asrEngine: .senseVoice, whisperLanguage: "zh",
            primerPolicy: .chinese, translationDirection: .perSegment,
            needsTranslation: true, sfLocale: "zh-CN"
            // 等价旧 bilingual：needsTranslation=true + 动态方向（C2 实证）
        ),
        ScenarioProfile(
            id: "zh2en", displayName: "中转英", icon: "arrow.right.circle",
            asrEngine: .senseVoice, whisperLanguage: "zh",
            primerPolicy: .chinese, translationDirection: .zhToEn,
            needsTranslation: true, sfLocale: "zh-CN"
        ),
    ]

    static func preset(id: String) -> ScenarioProfile {
        presets.first { $0.id == id } ?? presets[0]
    }

    // MARK: - 旧 MeetingMode 迁移映射

    static func migratedFromMeetingMode(_ rawValue: String) -> ScenarioProfile {
        switch rawValue {
        case "chinese":   return preset(id: "zh")
        case "bilingual": return preset(id: "mix")   // bilingual→mix，翻译语义等价
        case "english":   return preset(id: "en")
        default:          return preset(id: "zh")
        }
    }
}
