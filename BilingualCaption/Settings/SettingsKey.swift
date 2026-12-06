// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

/// 所有 UserDefaults key 的单一来源——新增配置项必须在此注册。
enum SettingsKey: String {
    // MARK: - ASR / Whisper
    case whisperModelId          = "whisperModelId"
    case downloadedWhisperModels = "downloadedWhisperModels"
    case minSpeechMs             = "minSpeechMs"
    case maxSpeechSec            = "maxSpeechSec"
    case silenceMs               = "silenceMs"
    case speechPaddingMs         = "speechPaddingMs"
    case vadThreshold            = "vadThreshold"
    case confidenceFilter        = "confidenceFilter"
    case textCleanup             = "textCleanup"
    case keepTraditionalChinese  = "keepTraditionalChinese"
    case echoCancellation        = "echoCancellation"

    // MARK: - Translation / Ollama
    case ollamaEndpointURL       = "ollamaEndpointURL"
    case ollamaSelectedModel     = "ollamaSelectedModel"
    case ollamaApiKey            = "ollamaApiKey"
    case ollamaDisableThinking   = "ollamaDisableThinking"

    // MARK: - Diarization
    case diarizationBackend      = "diarizationBackend"
    case speakerIdentification   = "speakerIdentification"
    case speakerPauseMs          = "speakerPauseMs"

    // MARK: - Data / Privacy
    case dataMode                = "dataMode"
    case dataRetention           = "dataRetention"
    case audioRetentionDays      = "audioRetentionDays"
    case strictOffline           = "strict_offline"

    // MARK: - UI / Panel
    case panelOpacity            = "panelOpacity"
    case subtitleFontSize        = "subtitleFontSize"
    case subtitleRowCount        = "subtitleRowCount"
    case subtitleFontName        = "subtitleFontName"
    case subtitleLocked          = "subtitleLocked"
    case subtitleClickThrough    = "subtitleClickThrough"
    // 注：4a7d25f 引入的两个浮动面板旧 key（UX-4 回退）已从代码删除，
    //     UserDefaults 中可能残留但无害，自然消亡，不做迁移清理。
    case dictationLocale         = "dictationLocale"
    case customDictionary        = "customDictionary"

    // MARK: - Automation
    case meetingAutoStart        = "meetingAutoStart"

    // MARK: - Download
    case hfMirrorURL             = "hfMirrorURL"
    case svActiveModelId         = "svActiveModelId"   // M-ACT: 激活的 SenseVoice 模型目录名

    // MARK: - Scenario Preset
    case scenarioPresetId        = "scenarioPresetId"

    // MARK: - Customer Insight
    case insightActiveTemplateId = "insightActiveTemplateId"
    case insightPerMeetingCap    = "insightPerMeetingCap"
    case insightMaxChars         = "insightMaxChars"
    case insightNumPredict       = "insightNumPredict"
    case insightModelOverride    = "insightModelOverride"

    // MARK: - Migration / Onboarding（一次性标记，永久保留）
    case meetingMigrationV1Done  = "meetingMigrationV1Done"
    case onboardingCompleted     = "onboardingCompleted"
}
