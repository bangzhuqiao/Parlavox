import Foundation

/// 翻译协调器：封装翻译方向判断、cleanup 与翻译的并发 dispatch。
/// @MainActor——读写 segments 与 ASREngineManager 在同一 actor 上。
@MainActor
final class TranslationCoordinator {

    private let engine = OllamaTranslationEngine()
    private(set) var isEnabled = false

    // MARK: - Lifecycle

    /// 检查 Ollama 可用性，更新 isEnabled。返回是否可用。
    @discardableResult
    func prepare(for mode: MeetingMode) async -> Bool {
        guard mode.needsTranslation else {
            isEnabled = false
            return false
        }
        let available = await engine.checkAvailability()
        isEnabled = available
        return available
    }

    func disable() { isEnabled = false }

    var shouldDispatch: Bool {
        isEnabled || UserDefaults.standard.bool(forKey: "textCleanup")
    }

    // MARK: - Dispatch

    /// 对 final 段异步发起翻译/cleanup，完成后调用 onUpdate 回写 segments。
    /// onUpdate(segmentId, cleanedOriginal?, translatedText?)
    func dispatch(
        text: String,
        detectedLang: String?,
        segmentId: UUID,
        onUpdate: @escaping @MainActor (UUID, String?, String?) -> Void
    ) {
        guard shouldDispatch, !text.isEmpty else { return }

        let direction = translationDirection(text: text, detectedLang: detectedLang)
        let doCleanup = UserDefaults.standard.bool(forKey: "textCleanup")
        let doTranslate = isEnabled

        Task {
            if doCleanup && doTranslate {
                async let cleanTask = self.engine.translate(text, direction: "cleanup")
                async let transTask = self.engine.translate(text, direction: direction)
                let (cleaned, translated) = await (cleanTask, transTask)
                await MainActor.run { onUpdate(segmentId, cleaned, translated) }
            } else if doCleanup {
                let cleaned = await self.engine.translate(text, direction: "cleanup")
                await MainActor.run { onUpdate(segmentId, cleaned, nil) }
            } else {
                let translated = await self.engine.translate(text, direction: direction)
                await MainActor.run { onUpdate(segmentId, nil, translated) }
            }
        }
    }

    // MARK: - Direction

    /// 翻译方向：WhisperKit 返回 ISO 语言码时直接使用，
    /// SF 引擎返回 locale identifier（非实际语言）时退化为 CJK 比例兜底。
    func translationDirection(text: String, detectedLang: String?) -> String {
        let lang = detectedLang ?? ""
        // SF 引擎以 locale.identifier 形式返回（如 zh-CN），不代表实际语言
        let isSFLocale = lang == "zh-CN" || lang == "zh_CN" || lang == "en-US"
        if !isSFLocale && (lang.hasPrefix("zh") || lang.hasPrefix("cmn")) {
            return "zh→en"
        } else if !isSFLocale && !lang.isEmpty {
            return "en→zh"
        } else {
            let cjk = text.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
            return (Double(cjk) / Double(max(text.count, 1)) > 0.25) ? "zh→en" : "en→zh"
        }
    }
}
