import Foundation

/// 翻译协调器：封装翻译方向判断、cleanup 与翻译的并发 dispatch。
/// @MainActor——读写 segments 与 ASREngineManager 在同一 actor 上。
@MainActor
final class TranslationCoordinator {

    private let engine = OllamaTranslationEngine()
    private(set) var isEnabled = false
    /// 翻译状态原文（"就绪：qwen3:4b" / 具体失败原因）——状态栏与日志展示真实状态用
    private(set) var statusText = "未启用"
    /// 状态/失败上达（manager 接到日志区，用户可见，不再只进控制台）
    var onLog: (@MainActor (String) -> Void)?
    private var lastFailLogAt = Date.distantPast

    // MARK: - Lifecycle

    /// 真实探测：发一条极短测试翻译，通过才算可用。
    /// "Ollama 在线"不代表模型已安装，更不代表能出译文（思考模型超时等），
    /// 这就是为什么之前"检查了可用"但英文字幕一直没有中文。
    @discardableResult
    func prepare(for mode: MeetingMode) async -> Bool {
        guard mode.needsTranslation else {
            isEnabled = false
            statusText = "未启用"
            return false
        }
        let result = await engine.probe()
        let model = await MainActor.run { OllamaSettingsManager.shared.selectedModel }
        switch result {
        case .ok:
            isEnabled = true
            statusText = "就绪：\(model)"
            onLog?("翻译 ✅ 就绪（\(model)，探测翻译通过）")
        case .serviceDown:
            isEnabled = false
            statusText = "Ollama 未运行（请先执行 ollama serve）"
            onLog?("翻译 ❌ Ollama 未运行 → 请先执行 ollama serve")
        case .modelMissing(let installed):
            isEnabled = false
            statusText = "模型 \(model) 未安装"
            onLog?("翻译 ❌ 模型 \(model) 未安装 → 请执行: ollama pull \(model)；已安装: \(installed.joined(separator: ", "))")
        case .timeout:
            isEnabled = false
            statusText = "探测超时（可能是思考模型未关 thinking，请升级 Ollama 至最新版）"
            onLog?("翻译 ❌ 探测超时 → 若模型是 qwen3 等思考模型，请升级 Ollama（think:false 需要较新版本）")
        case .failure(let detail):
            isEnabled = false
            statusText = "不可用：\(detail)"
            onLog?("翻译 ❌ \(detail)")
        }
        return isEnabled
    }

    func disable() {
        isEnabled = false
        statusText = "未启用"
    }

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
                if translated == nil { self.reportTranslateFailure() }
                await MainActor.run { onUpdate(segmentId, cleaned, translated) }
            } else if doCleanup {
                let cleaned = await self.engine.translate(text, direction: "cleanup")
                await MainActor.run { onUpdate(segmentId, cleaned, nil) }
            } else {
                let translated = await self.engine.translate(text, direction: direction)
                if translated == nil { self.reportTranslateFailure() }
                await MainActor.run { onUpdate(segmentId, nil, translated) }
            }
        }
    }

    /// 翻译失败上达日志（30s 限频，避免刷屏）；连续失败时提示用户检查状态栏
    private func reportTranslateFailure() {
        guard Date().timeIntervalSince(lastFailLogAt) > 30 else { return }
        lastFailLogAt = Date()
        onLog?("翻译失败（可能是模型被卸载或服务中断）→ 点底部状态栏的翻译模型重新选择以重探")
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
