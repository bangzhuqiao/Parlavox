import Foundation

struct TranslationRequest: Sendable {
    let segmentId: UUID
    let text: String
    let sourceLanguage: String  // "en", "zh"
    let targetLanguage: String
    let channel: ChannelType
    let priority: Int           // 1 = local (high), 2 = remote (low)
}

struct TranslationResponse: Sendable {
    let segmentId: UUID
    let translatedText: String
    let engine: String
}

protocol TranslationEngine: AnyObject, Sendable {
    var engineName: String { get }
    func translate(_ request: TranslationRequest) async throws -> TranslationResponse
    func isAvailable() -> Bool
}

// 翻译策略
enum TranslationStrategy: String, CaseIterable {
    case fast = "fast"       // Qwen3-1.7B（Phase 1 TODO）
    case quality = "quality" // Qwen3-8B
    case dual = "dual"       // 两者双轨（先显示 fast，后台 quality 覆盖）

    var displayName: String {
        switch self {
        case .fast: return "快速模式"
        case .quality: return "质量模式"
        case .dual: return "双轨模式（推荐）"
        }
    }
}
