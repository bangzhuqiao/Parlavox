import Testing
import Foundation
import AVFoundation
@testable import BilingualCaption

// 音频流水线测试。
// - 重采样测试：纯计算，随 `make test` 一起跑。
// - 端到端测试：要下载 Whisper tiny 模型（约 75MB），只有设了 PARLAVOX_E2E=1 才跑：
//     PARLAVOX_E2E=1 swift test --filter ASRPipeline

private let target16k = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                      channels: 1, interleaved: false)!

@Suite("ASRPipeline")
struct ASRPipelineTests {

    /// 48kHz 440Hz 正弦波分块重采样后，长度应为 1/3，频率不变。
    /// 旧实现会把同一个输入 buffer 重复喂给转换器，这个测试会失败。
    @Test func resamplerKeepsLengthAndPitch() throws {
        let src = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        let converter = try #require(AVAudioConverter(from: src, to: target16k))
        var out: [Float] = []
        var phase = 0.0
        let chunks = 100
        for _ in 0..<chunks {
            let buf = try #require(AVAudioPCMBuffer(pcmFormat: src, frameCapacity: 4096))
            buf.frameLength = 4096
            for i in 0..<4096 {
                buf.floatChannelData![0][i] = Float(sin(phase))
                phase += 2 * .pi * 440 / 48_000
            }
            if let c = AudioResampler.convert(buf, using: converter, to: target16k) {
                out.append(contentsOf: UnsafeBufferPointer(start: c.floatChannelData![0], count: Int(c.frameLength)))
            }
        }
        let expected = Double(chunks * 4096) / 3
        #expect(abs(Double(out.count) - expected) / expected < 0.01)
        var crossings = 0
        for i in 1..<out.count where (out[i - 1] < 0) != (out[i] < 0) { crossings += 1 }
        let hz = Double(crossings) / 2 / (Double(out.count) / 16_000)
        #expect(abs(hz - 440) < 5)
    }

    /// TTS 生成「中文一句 + 停顿 + 英文一句」，按麦克风的方式分块喂进引擎，
    /// 自动语言模式下应得到两条 final，语言分别判为 zh / en。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PARLAVOX_E2E"] == "1"))
    func whisperProducesOneFinalPerUtterance() async throws {
        let env = ProcessInfo.processInfo.environment
        if let m = env["PARLAVOX_E2E_MIRROR"] {
            UserDefaults.standard.set(m, forKey: "hfMirrorURL")
        } else {
            UserDefaults.standard.removeObject(forKey: "hfMirrorURL")
        }
        defer { UserDefaults.standard.removeObject(forKey: "hfMirrorURL") }
        UserDefaults.standard.removeObject(forKey: "vadThreshold")
        let zh = try tts("今天下午三点我们开会讨论明年的销售计划。", voice: env["PARLAVOX_E2E_ZH_VOICE"] ?? "Tingting")
        let en = try tts("Please send me the quarterly report before Friday.", voice: "Samantha")

        // 故意用 en 预热，再用自动模式开会话：验证语言不会被预热时的值写死
        let engine = WhisperKitEngine(modelName: env["PARLAVOX_E2E_MODEL"] ?? "openai_whisper-tiny",
                                      language: "en", channel: .local)
        try await engine.start()
        let box = ResultBox()
        engine.setResultHandler { box.add($0) }
        engine.onError = { print("E2E engine error: \($0)") }
        func rms(_ a: [Float]) -> Float { (a.reduce(0) { $0 + $1 * $1 } / Float(max(a.count, 1))).squareRoot() }
        print("E2E audio: zh \(zh.count) samples rms \(rms(zh)), en \(en.count) samples rms \(rms(en))")

        let startMs = Int64(Date().timeIntervalSince1970 * 1000)
        engine.beginSession(language: "", recordingStartMs: startMs)

        let silence = [Float](repeating: 0, count: 16_000 * 2)
        let stream = silence + zh + silence + en + silence
        var offset = 0
        while offset < stream.count {
            let n = min(1365, stream.count - offset)
            let buf = AVAudioPCMBuffer(pcmFormat: target16k, frameCapacity: AVAudioFrameCount(n))!
            buf.frameLength = AVAudioFrameCount(n)
            stream.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress! + offset, count: n) }
            await engine.feed(audioBuffer: buf, absoluteStartMs: startMs + Int64(offset) / 16)
            offset += n
            try await Task.sleep(nanoseconds: 8_000_000)   // 约 10 倍速
        }
        await engine.flush()
        try await Task.sleep(nanoseconds: 200_000_000)

        let finals = box.all.filter { !$0.isPartial }
        for r in box.all {
            print("E2E \(r.isPartial ? "partial" : "FINAL  ") [\(r.detectedLanguage ?? "?")] \(r.startMs)-\(r.endMs)ms: \(r.text)")
        }
        #expect(finals.count == 2)
        #expect(finals.first?.detectedLanguage == "zh")
        #expect(finals.first?.text.contains("开会") == true)   // 简体，不是"開會"
        #expect(finals.last?.detectedLanguage == "en")
        #expect(finals.last?.text.lowercased().contains("report") == true)
        // 第一句在 2s 静音之后开始：时间戳应落在 1~3s 之间（保留 0.5s 前导）
        #expect((finals.first?.startMs ?? 0) > 1000 && (finals.first?.startMs ?? 0) < 3000)
    }

    private func tts(_ text: String, voice: String) throws -> [Float] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-v", voice, "-o", url.path, text]
        try p.run(); p.waitUntilExit()
        let file = try AVAudioFile(forReading: url)
        let converter = try #require(AVAudioConverter(from: file.processingFormat, to: target16k))
        var out: [Float] = []
        while file.framePosition < file.length {
            let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096)!
            try file.read(into: buf, frameCount: 4096)
            if let c = AudioResampler.convert(buf, using: converter, to: target16k) {
                out.append(contentsOf: UnsafeBufferPointer(start: c.floatChannelData![0], count: Int(c.frameLength)))
            }
        }
        return out
    }
}

private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ASRResult] = []
    func add(_ r: ASRResult) { lock.withLock { items.append(r) } }
    var all: [ASRResult] { lock.withLock { items } }
}
