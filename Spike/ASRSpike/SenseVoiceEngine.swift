// SenseVoice-Small offline recognizer（非流式）
// 分段策略：固定 30s 窗 + 5s 重叠词级去重（CER 报告中注明此去重可能影响绝对值）

import Foundation
import SherpaOnnx

func runSenseVoice(wav: WavFile, modelDir: String, hotwords: [String]) -> EngineReport {
    let modelPath    = modelDir + "/model.int8.onnx"
    let tokensPath   = modelDir + "/tokens.txt"

    // C3: 红线 4 — 打印实际加载的模型路径与关键配置
    print("[SenseVoice] model: \(modelPath)")
    print("[SenseVoice] tokens: \(tokensPath)")
    print("[SenseVoice] useInverseTextNormalization: true")

    let svConfig = sherpaOnnxOfflineSenseVoiceModelConfig(
        model: modelPath,
        useInverseTextNormalization: true)
    let modelConfig = sherpaOnnxOfflineModelConfig(tokens: tokensPath, senseVoice: svConfig)
    var config = sherpaOnnxOfflineRecognizerConfig(
        featConfig: sherpaOnnxFeatureConfig(sampleRate: 16000, featureDim: 80),
        modelConfig: modelConfig)
    let recognizer = SherpaOnnxOfflineRecognizer(config: &config)

    let windowSize = 30 * 16000  // 30s
    let overlapSize = 5 * 16000  // 5s

    let samples = wav.samples
    var accumulated = ""
    var segCount = 0
    let start = Date()

    var i = 0
    while i < samples.count {
        let end = min(i + windowSize, samples.count)
        let chunk = Array(samples[i..<end])
        let segText = recognizer.decode(samples: chunk, sampleRate: 16000).text

        if accumulated.isEmpty {
            accumulated = segText
        } else {
            // 字符级前后缀去重：中文按字、英文按字母，天然兼容（F1 修复）
            let deduped = mergeOverlap(accumulated, segText)
            accumulated += deduped
        }
        segCount += 1
        i += windowSize - overlapSize
    }

    let elapsed = Date().timeIntervalSince(start)
    let text = accumulated

    return EngineReport(
        engine: "sensevoice",
        modelPath: modelPath,
        audioDuration: wav.durationSeconds,
        elapsed: elapsed,
        rtf: elapsed / wav.durationSeconds,
        segments: segCount,
        punctuationDensity: punctuationDensity(text),
        hotwordHitRate: hotwordHitRate(text: text, hotwords: hotwords),
        firstTokenLatencyMs: -1,
        text: text)
}
