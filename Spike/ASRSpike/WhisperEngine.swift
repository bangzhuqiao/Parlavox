// WhisperKit small 包装（Spike 用，不 import 主模块 BilingualCaption）
import Foundation
import WhisperKit

/// language: "en" / "zh" / "" (auto-detect)
func runWhisper(wav: WavFile, modelName: String, hotwords: [String], language: String = "en") async -> EngineReport {
    // WhisperKit 默认缓存路径
    let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("huggingface/models/argmaxinc/whisperkit-coreml")
    let modelDir = cacheDir.appendingPathComponent(modelName).path

    // C3: 红线 4 — 打印实际加载的模型路径与关键配置
    print("[Whisper] modelDir: \(modelDir)")
    print("[Whisper] model: \(modelName)")
    print("[Whisper] hotwords count: \(hotwords.count)")

    let pipe: WhisperKit
    do {
        pipe = try await WhisperKit(modelFolder: modelDir)
    } catch {
        fatalError("[Whisper] Failed to load model from \(modelDir): \(error)")
    }

    let start = Date()
    var text = ""
    var segCount = 0

    do {
        // P0-A.4：按语言场景显式配置，禁止用英文 primer 处理中文/混说
        // 英文 primer 会把中文音频转写为英文翻译（Anthropic→Ansible 热词幻觉教训）
        let lang: String? = language.isEmpty ? nil : language
        var options = DecodingOptions(
            task: .transcribe,
            language: lang,
            detectLanguage: lang == nil
        )
        if !hotwords.isEmpty {
            if language == "en" {
                // 英文场景：注入英文引子 + 热词偏置（热词幻觉风险已知，见 P0-A.4 注释）
                var primer = "Good morning, everyone. Welcome to today's meeting! Let's get started, shall we?"
                primer += " Today's topics include: " + hotwords.prefix(24).joined(separator: ", ") + "."
                options.promptTokens = try pipe.tokenizer?.encode(text: primer)
            } else {
                // 中文/混说：用中文引子，不用英文开场白（防翻译）
                let words = hotwords.prefix(24).joined(separator: "，")
                let primer = "以下是一段会议录音，内容涉及：\(words)。"
                options.promptTokens = try pipe.tokenizer?.encode(text: primer)
            }
        }

        let results = try await pipe.transcribe(audioArray: wav.samples, decodeOptions: options)
        text = results.compactMap { $0.text }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        segCount = results.compactMap { $0.segments }.reduce(0) { $0 + $1.count }
    } catch {
        text = "[Error: \(error)]"
    }

    let elapsed = Date().timeIntervalSince(start)
    return EngineReport(
        engine: "whisper-\(modelName)",
        modelPath: modelDir,
        audioDuration: wav.durationSeconds,
        elapsed: elapsed,
        rtf: elapsed / wav.durationSeconds,
        segments: segCount,
        punctuationDensity: punctuationDensity(text),
        hotwordHitRate: hotwordHitRate(text: text, hotwords: hotwords),
        firstTokenLatencyMs: -1,
        text: text)
}
