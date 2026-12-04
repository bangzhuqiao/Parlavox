// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

enum SegmentType: Codable, Equatable {
    case partial   // 预览，可被 final 覆盖
    case final     // 权威，进入记录
}

enum ChannelType: Codable, Equatable {
    case local     // 麦克风（本地说话人）
    case remote    // 系统音频（远程说话人）
}

struct TranscriptSegment: Identifiable, Codable, Equatable {
    let id: UUID
    let channel: ChannelType
    var type: SegmentType
    let absoluteStartMs: Int64    // 相对录音开始的绝对毫秒
    var absoluteEndMs: Int64
    var originalText: String       // ASR 原文
    var translatedText: String?    // Qwen3 译文（异步填入）
    var speakerLabel: String?      // pyannote 角色（异步填入）
    var confidence: Float?
    var asrEngine: String          // 记录是哪个引擎生成的

    init(
        id: UUID = UUID(),
        channel: ChannelType,
        type: SegmentType,
        absoluteStartMs: Int64,
        absoluteEndMs: Int64,
        originalText: String,
        translatedText: String? = nil,
        speakerLabel: String? = nil,
        confidence: Float? = nil,
        asrEngine: String
    ) {
        self.id = id
        self.channel = channel
        self.type = type
        self.absoluteStartMs = absoluteStartMs
        self.absoluteEndMs = absoluteEndMs
        self.originalText = originalText
        self.translatedText = translatedText
        self.speakerLabel = speakerLabel
        self.confidence = confidence
        self.asrEngine = asrEngine
    }

    // absoluteStartMs 是相对录音开始的毫秒数（非 Unix 时间戳）
    var displayTimestamp: String {
        let totalSec = Int(max(0, absoluteStartMs) / 1000)
        let h = totalSec / 3600
        let m = (totalSec % 3600) / 60
        let s = totalSec % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }

    var channelColor: String {
        channel == .local ? "blue" : "green"
    }

    var displaySpeaker: String {
        speakerLabel ?? (channel == .local ? "我" : "对方")
    }
}
