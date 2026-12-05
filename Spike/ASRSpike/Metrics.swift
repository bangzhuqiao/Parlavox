// ASR Spike — 自动指标
// CER / RTF / 标点密度 / 热词命中率 / 首字延迟
import Foundation

/// 字符级前后缀重叠去重：找 a 的最长后缀与 b 的最长前缀的公共部分，
/// 返回去掉该重叠前缀后的 b（中文按字、英文按字母，天然兼容）。
/// 标点容错（P0-A.3）：匹配前剥离 a 尾部标点/空白，定位后输出保留 a 原文。
/// maxLookback：最多向前看的字符数（防止超长段误匹配）
func mergeOverlap(_ a: String, _ b: String, maxLookback: Int = 100) -> String {
    let bChars = Array(b)
    // 标点容错：剥离 a 尾部标点和空白，仅用于匹配定位，不改变输出
    let punctSet = CharacterSet.punctuationCharacters.union(.whitespaces)
    var aForMatch = Array(a)
    while let last = aForMatch.last, last.unicodeScalars.allSatisfy({ punctSet.contains($0) }) {
        aForMatch.removeLast()
    }
    let lookback = min(maxLookback, aForMatch.count, bChars.count)
    guard lookback > 0 else { return b }
    var bestLen = 0
    for len in 1...lookback {
        if aForMatch[(aForMatch.count - len)...] == bChars[..<len] {
            bestLen = len
        }
    }
    return String(bChars.dropFirst(bestLen))
}

/// 字符级编辑距离 / 参考长度（字符 CER）
func cerDistance(ref: String, hyp: String) -> Double {
    let r = Array(ref), h = Array(hyp)
    guard !r.isEmpty else { return h.isEmpty ? 0 : 1 }
    var dp = Array(0...h.count)
    for i in 1...r.count {
        var prev = dp
        dp[0] = i
        for j in 1...h.count {
            dp[j] = r[i-1] == h[j-1]
                ? prev[j-1]
                : 1 + min(prev[j-1], prev[j], dp[j-1])
        }
        prev = dp
    }
    return Double(dp[h.count]) / Double(r.count)
}

/// 标点密度（标点字符数 / 总字符数）
func punctuationDensity(_ text: String) -> Double {
    guard !text.isEmpty else { return 0 }
    let punct = CharacterSet.punctuationCharacters.union(.symbols)
    let count = text.unicodeScalars.filter { punct.contains($0) }.count
    return Double(count) / Double(text.count)
}

/// 热词命中率（hotwords.txt 中词在转写中出现的比例）
func hotwordHitRate(text: String, hotwords: [String]) -> Double {
    guard !hotwords.isEmpty else { return 0 }
    let lower = text.lowercased()
    let hit = hotwords.filter { lower.contains($0.lowercased()) }.count
    return Double(hit) / Double(hotwords.count)
}

/// 加载热词文件（每行一词，# 开头为注释）
func loadHotwords(from path: String) -> [String] {
    guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
    return content.split(separator: "\n").compactMap { line -> String? in
        let w = line.trimmingCharacters(in: .whitespaces)
        return w.isEmpty || w.hasPrefix("#") ? nil : w
    }
}

struct EngineReport: Codable {
    var engine: String
    var modelPath: String       // 实际加载的模型绝对路径（C3: 红线 4）
    var audioDuration: Double   // 秒
    var elapsed: Double         // 秒
    var rtf: Double             // elapsed / audioDuration
    var segments: Int
    var punctuationDensity: Double
    var hotwordHitRate: Double
    var firstTokenLatencyMs: Double  // Zipformer 专用，其他引擎为 -1
    var text: String

    var reportLine: String {
        String(format: """
        engine=%@ model=%@ dur=%.1fs elapsed=%.1fs RTF=%.3f segs=%d punct=%.3f hw=%.2f lat=%.0fms
        """,
        engine, (modelPath as NSString).lastPathComponent,
        audioDuration, elapsed, rtf, segments,
        punctuationDensity, hotwordHitRate,
        firstTokenLatencyMs)
    }
}
