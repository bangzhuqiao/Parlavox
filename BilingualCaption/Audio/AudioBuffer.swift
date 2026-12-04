// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import AVFoundation
import Foundation

// 三缓冲器：partial / final / pyannote (diarization)
// partial 和 final 在 ASREngineManager 内部管理音频队列
// 此文件提供 pyannote (diarization) 旁路缓冲器

actor DiarizationBuffer {
    private var buffer: [Float] = []
    private var bufferStartMs: Int64 = 0
    private var isFirstAppend = true

    // 每积累 2-3s 触发初步 embedding（约 32000-48000 samples at 16kHz）
    private let preliminaryThreshold: Int = 32_000
    // utterance 结束时用完整数据
    var onPreliminaryEmbedding: (([Float], Int64) async -> Void)?
    var onFinalEmbedding: (([Float], Int64) async -> Void)?

    func append(_ samples: [Float], startMs: Int64) async {
        if isFirstAppend {
            bufferStartMs = startMs
            isFirstAppend = false
        }
        buffer.append(contentsOf: samples)

        if buffer.count >= preliminaryThreshold {
            await onPreliminaryEmbedding?(buffer, bufferStartMs)
        }
    }

    func utteranceEnded() async {
        guard !buffer.isEmpty else { return }
        await onFinalEmbedding?(buffer, bufferStartMs)
        reset()
    }

    func reset() {
        buffer = []
        isFirstAppend = true
        bufferStartMs = 0
    }
}
