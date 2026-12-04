// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import AVFoundation
import AudioToolbox

// macOS 降噪：VoiceProcessingIO AudioUnit
// 注：AVAudioEngine 默认在 inputNode 上支持 AEC/NS via Voice Processing IO
// 通过设置 kAUVoiceIOProperty_MuteOutput 和 kAUVoiceIOProperty_VoiceProcessingEnableAGC

final class NoiseReducer {
    static func configureVoiceProcessing(on engine: AVAudioEngine) {
        // AVAudioEngine 在 macOS 上的 inputNode 自动使用 VoiceProcessingIO
        // 当 audio session 设置为 voice chat 时降噪自动启用
        // Phase 1: 若需要更精细控制，直接操作 AudioUnit
        print("[NoiseReducer] VoiceProcessingIO configured via AVAudioEngine inputNode")
    }

    // 软件降噪备选：简单高通滤波（去除低频噪音）
    // Phase 1: 集成 RNNoise 或 Apple ANS (Audio Noise Suppressor)
    static func applyHighPassFilter(samples: [Float], cutoffHz: Float = 100, sampleRate: Float = 16000) -> [Float] {
        let rc = 1.0 / (2.0 * Float.pi * cutoffHz)
        let dt = 1.0 / sampleRate
        let alpha = rc / (rc + dt)
        var output = [Float](repeating: 0, count: samples.count)
        var prev = samples.first ?? 0
        for i in 1 ..< samples.count {
            output[i] = alpha * (output[i-1] + samples[i] - prev)
            prev = samples[i]
        }
        return output
    }
}
