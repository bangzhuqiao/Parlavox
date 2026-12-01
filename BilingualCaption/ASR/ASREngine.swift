import Foundation
import AVFoundation

struct ASRResult: Sendable {
    let text: String
    let startMs: Int64
    let endMs: Int64
    let isPartial: Bool           // true = partial，false = final
    let confidence: Float?
    let detectedLanguage: String? // "en", "zh", etc.
    let engine: String
    let channel: ChannelType
}

enum LanguageMode: String, CaseIterable {
    case auto = "auto"               // 前 20s 探测后归入
    case chinesePrimary = "zh"       // 中文优先
    case englishPrimary = "en"       // 英文优先
    case bilingual = "bilingual"     // 双语混说
    case fast = "fast"               // 快速模式（仅 small）
    case fallback = "fallback"       // 降级模式

    var displayName: String {
        switch self {
        case .auto: return "自动检测"
        case .chinesePrimary: return "中文优先"
        case .englishPrimary: return "英文优先"
        case .bilingual: return "双语混说"
        case .fast: return "快速模式"
        case .fallback: return "降级模式"
        }
    }

    // 工具栏状态标签
    var engineLabel: String {
        switch self {
        case .auto: return "🔍 Auto (en-US 起步)"
        case .chinesePrimary: return "🇨🇳 zh-CN"
        case .englishPrimary: return "🇺🇸 en-US"
        case .bilingual: return "🌐 双语"
        case .fast: return "⚡ 快速"
        case .fallback: return "⬇ 降级"
        }
    }
}

@preconcurrency
protocol ASREngine: AnyObject, Sendable {
    var engineName: String { get }
    var channel: ChannelType { get }

    func start() async throws
    func stop() async
    func feed(audioBuffer: AVAudioPCMBuffer, absoluteStartMs: Int64) async
    func setResultHandler(_ handler: @escaping @Sendable (ASRResult) -> Void)
}
