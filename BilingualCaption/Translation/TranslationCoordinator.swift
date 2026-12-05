// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

// MARK: - 翻译方向纯函数（R1 mirror 测试覆盖）

/// 按预设方向分发：zh2en 固定 zh→en；perSegment 按段 CJK 比例动态判向。
/// 输入：preset=translationDirection，text=原文，detectedLang=引擎返回语言码。
func resolveTranslationDirection(preset: TranslationDirection, text: String, detectedLang: String?) -> String {
    if case .zhToEn = preset { return "zh→en" }   // 固定方向，跳过 CJK 检测
    // .perSegment：CJK>25%→zh→en，否则→en→zh（旧 bilingual/english 实际行为，C2 实证）
    let lang = detectedLang ?? ""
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

    // MARK: - Partial 实时翻译状态

    /// 单飞：上一个 partial 翻译没回来之前不发新的（16GB 机器 qwen 与 ASR 并发，必须保守）
    private var partialInFlight = false
    private var lastPartialAt = Date.distantPast
    /// 代次计数：final 派发或新 partial 派发都会使在途旧 partial 结果失效，防止旧译文覆盖新内容
    private var partialGen = 0
    // R1: 预设翻译方向（prepare(for:) 时注入），zh2en 预设固定 zh→en，其余按段动态
    private var presetDirection: TranslationDirection = .perSegment

    // MARK: - Lifecycle

    /// 真实探测：发一条极短测试翻译，通过才算可用。
    /// "Ollama 在线"不代表模型已安装，更不代表能出译文（思考模型超时等），
    /// 这就是为什么之前"检查了可用"但英文字幕一直没有中文。
    @discardableResult
    func prepare(for preset: ScenarioProfile) async -> Bool {
        presetDirection = preset.translationDirection   // R1: 存入方向，translationDirection() 消费
        guard preset.needsTranslation else {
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
        isEnabled || UserDefaults.standard.bool(forKey: SettingsKey.textCleanup.rawValue)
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
        partialGen += 1   // final 派发使在途 partial 译文失效，防止迟到的旧译文覆盖 final

        let direction = translationDirection(text: text, detectedLang: detectedLang)
        let doCleanup = UserDefaults.standard.bool(forKey: SettingsKey.textCleanup.rawValue)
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

    /// partial 实时翻译：英文会议不用等整句定稿就有中文字幕（之前翻译只挂 final，SF 预览逐字
    /// 刷新但中文要等 final + qwen 推理 2-5s，体感就是"一直没有实时中文字幕"）。
    /// 三重保护：≥2s 节流、单飞、代次失效；失败静默（final 路径已有失败上报，partial 不刷日志）。
    func dispatchPartial(
        text: String,
        detectedLang: String?,
        segmentId: UUID,
        onUpdate: @escaping @MainActor (UUID, String) -> Void
    ) {
        guard isEnabled, !partialInFlight else { return }
        let now = Date()
        guard now.timeIntervalSince(lastPartialAt) >= 2.0 else { return }
        guard text.count >= 16 else { return }   // 太短翻了没意义，还白占算力
        partialInFlight = true
        lastPartialAt = now
        partialGen += 1
        let gen = partialGen
        let direction = translationDirection(text: text, detectedLang: detectedLang)
        Task {
            let translated = await self.engine.translate(text, direction: direction)
            await MainActor.run {
                self.partialInFlight = false
                // 代次已变（来了新 partial 或该句已 final）→ 结果是旧的，丢弃
                guard gen == self.partialGen, let translated, !translated.isEmpty else { return }
                onUpdate(segmentId, translated)
            }
        }
    }

    // MARK: - Direction

    /// 翻译方向：WhisperKit 返回 ISO 语言码时直接使用，
    /// SF 引擎返回 locale identifier（非实际语言）时退化为 CJK 比例兜底。
    func translationDirection(text: String, detectedLang: String?) -> String {
        resolveTranslationDirection(preset: presetDirection, text: text, detectedLang: detectedLang)
    }
}
