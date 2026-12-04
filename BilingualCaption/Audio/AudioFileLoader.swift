// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation
import AVFoundation

/// 共享音频加载器：任意音频文件 → 16kHz 单声道 Float32（Whisper / SpeakerKit 的输入格式）。
/// 从 FileTranscriptionView 提取，供文件转写与会议「离线校正」共用。
enum AudioFileLoader {

    static func load16kHz(url: URL) async throws -> (samples: [Float], durationSec: Double) {
        let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

        let audioFile = try AVAudioFile(forReading: url)
        let srcFormat = audioFile.processingFormat
        let srcLength = audioFile.length
        let durationSec = Double(srcLength) / srcFormat.sampleRate

        // 已是 16kHz 单声道：直接读
        if srcFormat.sampleRate == 16000 && srcFormat.channelCount == 1 {
            let buf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: AVAudioFrameCount(srcLength))!
            try audioFile.read(into: buf)
            let data = Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
            return (data, durationSec)
        }

        // 否则转换
        guard let converter = AVAudioConverter(from: srcFormat, to: targetFormat) else {
            throw NSError(domain: "AudioFileLoader", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建音频转换器"])
        }

        let targetFrames = AVAudioFrameCount(Double(srcLength) * 16000 / srcFormat.sampleRate) + 1
        let outputBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: targetFrames)!

        let srcBufSize: AVAudioFrameCount = 65536
        let srcBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: srcBufSize)!
        var allSamples: [Float] = []

        while audioFile.framePosition < srcLength {
            let remaining = AVAudioFrameCount(srcLength - audioFile.framePosition)
            let toRead = min(remaining, srcBufSize)
            try audioFile.read(into: srcBuf, frameCount: toRead)

            var inputFinished = false
            let status = converter.convert(to: outputBuf, error: nil) { _, outStatus in
                if inputFinished {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                inputFinished = true
                outStatus.pointee = .haveData
                return srcBuf
            }
            if status == .error { break }
            if let ptr = outputBuf.floatChannelData?[0] {
                allSamples.append(contentsOf: Array(UnsafeBufferPointer(start: ptr, count: Int(outputBuf.frameLength))))
            }
        }

        return (allSamples, durationSec)
    }
}
