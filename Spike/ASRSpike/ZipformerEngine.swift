// Zipformer transducer 流式识别（C1: 用 transducer 而非 CTC，才支持 hotwords）
// 模型：sherpa-onnx-streaming-zipformer-bilingual-zh-en-2023-02-20（transducer 版）
// hotwords 通过 modified_beam_search + hotwordsFile 注入（CTC 不支持此参数）

import Foundation
import SherpaOnnx

func runZipformer(wav: WavFile, modelDir: String, hotwordsFile: String?) -> EngineReport {
    let encoderPath = modelDir + "/encoder-epoch-99-avg-1.int8.onnx"
    let decoderPath = modelDir + "/decoder-epoch-99-avg-1.int8.onnx"
    let joinerPath  = modelDir + "/joiner-epoch-99-avg-1.int8.onnx"
    let tokensPath  = modelDir + "/tokens.txt"

    // C3: 红线 4 — 打印实际加载的模型路径与关键配置
    print("[Zipformer] encoder: \(encoderPath)")
    print("[Zipformer] decoder: \(decoderPath)")
    print("[Zipformer] joiner:  \(joinerPath)")
    print("[Zipformer] tokens:  \(tokensPath)")
    print("[Zipformer] decoding: modified_beam_search, hotwordsFile: \(hotwordsFile ?? "none")")

    let transducerConfig = sherpaOnnxOnlineTransducerModelConfig(
        encoder: encoderPath,
        decoder: decoderPath,
        joiner:  joinerPath)
    let modelConfig = sherpaOnnxOnlineModelConfig(tokens: tokensPath, transducer: transducerConfig)
    var config = sherpaOnnxOnlineRecognizerConfig(
        featConfig: sherpaOnnxFeatureConfig(sampleRate: 16000, featureDim: 80),
        modelConfig: modelConfig,
        decodingMethod: "modified_beam_search",
        maxActivePaths: 4,
        hotwordsFile: hotwordsFile ?? "",
        hotwordsScore: 1.5)
    let recognizer = SherpaOnnxRecognizer(config: &config)

    let samples = wav.samples
    let chunkSize = 1600  // 100ms @ 16kHz
    var firstTokenMs: Double = -1
    let start = Date()
    var i = 0

    while i < samples.count {
        let end = min(i + chunkSize, samples.count)
        let chunk = Array(samples[i..<end])
        recognizer.acceptWaveform(samples: chunk, sampleRate: 16000)
        while recognizer.isReady() { recognizer.decode() }
        if firstTokenMs < 0 {
            let partial = recognizer.getResult().text
            if !partial.trimmingCharacters(in: .whitespaces).isEmpty {
                firstTokenMs = Date().timeIntervalSince(start) * 1000
            }
        }
        i += chunkSize
    }
    // tail padding flush
    let tailPad = [Float](repeating: 0, count: 3200)
    recognizer.acceptWaveform(samples: tailPad, sampleRate: 16000)
    recognizer.inputFinished()
    while recognizer.isReady() { recognizer.decode() }

    let elapsed = Date().timeIntervalSince(start)
    let text = recognizer.getResult().text

    let hotwords = hotwordsFile.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
        .map { $0.split(separator: "\n").compactMap { l -> String? in
            let w = l.trimmingCharacters(in: .whitespaces)
            return w.isEmpty || w.hasPrefix("#") ? nil : w
        }} ?? []

    return EngineReport(
        engine: "zipformer",
        modelPath: encoderPath,
        audioDuration: wav.durationSeconds,
        elapsed: elapsed,
        rtf: elapsed / wav.durationSeconds,
        segments: samples.count / chunkSize,
        punctuationDensity: punctuationDensity(text),
        hotwordHitRate: hotwordHitRate(text: text, hotwords: hotwords),
        firstTokenLatencyMs: firstTokenMs,
        text: text)
}
