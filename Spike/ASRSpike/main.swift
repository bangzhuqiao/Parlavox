// ASR Spike CLI
// 用法: swift run ASRSpike <audio.wav> --engine whisper-small|sensevoice|zipformer
//        [--model-dir /path/to/model] [--hotwords /path/hotwords.txt]
//        [--json] [--sample-windows]
//
// --sample-windows: 输出 3 个随机 60s 窗口时间戳，供人工 CER 抽样（C2）

import Foundation

// MARK: - 参数解析

var audioPath     = ""
var engine        = ""
var modelDir      = ""
var hotwordsPath  = ""
var outputJson    = false
var sampleWindows = false

var args = CommandLine.arguments.dropFirst()
while !args.isEmpty {
    let arg = args.removeFirst()
    switch arg {
    case "--engine":        engine = args.removeFirst()
    case "--model-dir":     modelDir = args.removeFirst()
    case "--hotwords":      hotwordsPath = args.removeFirst()
    case "--json":          outputJson = true
    case "--sample-windows": sampleWindows = true
    case "--help", "-h":
        print("""
        ASR Spike — 三方对决工具
        用法: swift run ASRSpike <audio.wav> --engine <引擎> [选项]

        引擎：
          whisper-small   WhisperKit small 模型
          sensevoice      SenseVoice-Small 离线识别
          zipformer       流式 Zipformer transducer（双语中英）

        选项：
          --model-dir     模型目录（sensevoice/zipformer 必填）
          --hotwords      热词文件路径（每行一词，# 注释）
          --language      whisper 场景语言：en（默认）/ zh / ""（自动）
          --json          输出结构化 JSON（含全文 + 指标）
          --sample-windows 生成 3 个随机 60s 窗口时间戳，供人工 CER

        示例：
          swift run ASRSpike meeting.wav --engine sensevoice --model-dir ~/.cache/asr-spike/sensevoice
          swift run ASRSpike meeting.wav --engine whisper-small --hotwords Spike/fixtures/hotwords.txt --json
        """)
        exit(0)
    default:
        if audioPath.isEmpty { audioPath = arg }
    }
}

guard !audioPath.isEmpty, !engine.isEmpty else {
    fputs("Error: audio path and --engine are required. Use --help for usage.\n", stderr)
    exit(1)
}

// MARK: - 加载音频

print("[Spike] Loading: \(audioPath)")
let wav = loadWav(path: audioPath)
print("[Spike] Duration: \(String(format: "%.1f", wav.durationSeconds))s  Samples: \(wav.samples.count)")

// MARK: - C2: 抽样窗口生成器

if sampleWindows {
    let dur = wav.durationSeconds
    guard dur > 60 else {
        print("[Spike] Audio too short for 60s sampling windows (need > 60s)")
        exit(0)
    }
    srand48(Int(Date().timeIntervalSince1970))
    var windows: [Double] = []
    while windows.count < 3 {
        let start = drand48() * (dur - 60)
        if windows.allSatisfy({ abs($0 - start) > 60 }) {
            windows.append(start)
        }
    }
    windows.sort()
    print("\n[CER 抽样窗口] 随机生成 3 个 60s 窗口（人工数错字用）：")
    for (i, s) in windows.enumerated() {
        let mm1 = Int(s) / 60, ss1 = Int(s) % 60
        let e = s + 60
        let mm2 = Int(e) / 60, ss2 = Int(e) % 60
        print("  窗口\(i+1): \(mm1):\(String(format:"%02d",ss1)) → \(mm2):\(String(format:"%02d",ss2))")
    }
    print()
}

// MARK: - 加载热词

let hotwords = hotwordsPath.isEmpty ? [] : loadHotwords(from: hotwordsPath)
if !hotwords.isEmpty { print("[Spike] Hotwords: \(hotwords.count) words from \(hotwordsPath)") }

// MARK: - 运行引擎

var report: EngineReport

switch engine {
case "sensevoice":
    guard !modelDir.isEmpty else { fputs("Error: --model-dir required for sensevoice\n", stderr); exit(1) }
    report = runSenseVoice(wav: wav, modelDir: modelDir, hotwords: hotwords)

case "zipformer":
    guard !modelDir.isEmpty else { fputs("Error: --model-dir required for zipformer\n", stderr); exit(1) }
    let hwFile = hotwordsPath.isEmpty ? nil : hotwordsPath
    report = runZipformer(wav: wav, modelDir: modelDir, hotwordsFile: hwFile)

case "whisper-small":
    // language 通过 --language en/zh/"" 传入（默认 "en"，英文场景守擂；中文/混说需显式 --language zh）
    let allArgs = CommandLine.arguments
    let whisperLang: String = {
        if let i = allArgs.firstIndex(of: "--language"), i + 1 < allArgs.count {
            return allArgs[i + 1]
        }
        return "en"
    }()
    report = await runWhisper(wav: wav, modelName: "openai_whisper-small", hotwords: hotwords, language: whisperLang)

default:
    fputs("Error: unknown engine '\(engine)'. Use whisper-small|sensevoice|zipformer\n", stderr)
    exit(1)
}

// MARK: - 输出

print("\n── 转写全文 ──────────────────────────────")
print(report.text)
print("─────────────────────────────────────────")
print(report.reportLine)

if outputJson {
    if let data = try? JSONEncoder().encode(report),
       let str = String(data: data, encoding: .utf8) {
        print("\n── JSON ──────────────────────────────────")
        print(str)
    }
}
