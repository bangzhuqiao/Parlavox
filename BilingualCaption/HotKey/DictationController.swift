// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation
import AppKit
import AVFoundation
import Carbon.HIToolbox

@MainActor
final class DictationController: ObservableObject {
    static let shared = DictationController()

    @Published var isDictating = false
    @Published var statusMessage = ""

    private var engine: SpeechAnalyzerEngine?
    private var collectedText = ""
    private var dictAudioEngine = AVAudioEngine()
    private var recordingStartMs: Int64 = 0
    private let translator = OllamaTranslationEngine()

    private init() {}

    func setup() {
        GlobalHotkeyManager.shared.onDictate = { [weak self] in
            Task { @MainActor in
                if self?.isDictating == true {
                    await self?.stopAndPaste(translate: false)
                } else {
                    self?.startDictation(translateAfter: false)
                }
            }
        }
        GlobalHotkeyManager.shared.onDictateTranslate = { [weak self] in
            Task { @MainActor in
                if self?.isDictating == true {
                    await self?.stopAndPaste(translate: true)
                } else {
                    self?.startDictation(translateAfter: true)
                }
            }
        }
        GlobalHotkeyManager.shared.register()
    }

    func startDictation(translateAfter: Bool) {
        guard !isDictating else { return }
        isDictating = true
        collectedText = ""
        statusMessage = translateAfter ? "🌐 听写中（翻译后粘贴）…" : "🎤 听写中…"

        recordingStartMs = Int64(Date().timeIntervalSince1970 * 1000)
        // 翻译听写固定说中文；普通听写跟随设置（dictationLocale），没设就跟系统首选语言
        let systemIsChinese = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
        let plainLocale = UserDefaults.standard.string(forKey: SettingsKey.dictationLocale.rawValue)
            ?? (systemIsChinese ? "zh-CN" : "en-US")
        let locale = Locale(identifier: translateAfter ? "zh-CN" : plainLocale)
        let eng = SpeechAnalyzerEngine(locale: locale, channel: .local,
                                        recordingStartMs: recordingStartMs)
        eng.setResultHandler { [weak self] result in
            Task { @MainActor in
                if result.isPartial {
                    self?.statusMessage = "🎤 \(result.text)"
                } else {
                    // 停顿会切出多个 final，要累加，不能后一句覆盖前一句
                    guard let self else { return }
                    let isCJK = (result.text.unicodeScalars.first?.value ?? 0) > 0x2E80
                    self.collectedText += (self.collectedText.isEmpty || isCJK ? "" : " ") + result.text
                }
            }
        }
        self.engine = eng

        Task {
            try? await eng.start()
            await MainActor.run { self.startMicCapture() }
        }
    }

    private func startMicCapture() {
        let inputNode = dictAudioEngine.inputNode
        let inFmt = inputNode.outputFormat(forBus: 0)
        guard let tgtFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                          sampleRate: 16000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inFmt, to: tgtFmt) else { return }

        inputNode.installTap(onBus: 0, bufferSize: 4096, format: inFmt) { [weak self] buf, _ in
            guard let conv = AudioResampler.convert(buf, using: converter, to: tgtFmt) else { return }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            Task { [weak self] in await self?.engine?.feed(audioBuffer: conv, absoluteStartMs: nowMs) }
        }
        try? dictAudioEngine.start()
    }

    func stopAndPaste(translate: Bool) async {
        guard isDictating else { return }
        isDictating = false
        statusMessage = "⏳ 处理中…"

        dictAudioEngine.inputNode.removeTap(onBus: 0)
        dictAudioEngine.stop()
        await engine?.stop()
        engine = nil
        // 最后一句的 final 是经 Task{@MainActor} 回来的，让它先落到 collectedText
        try? await Task.sleep(nanoseconds: 80_000_000)

        var text = collectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { statusMessage = ""; return }

        if translate {
            statusMessage = "🌐 翻译中…"
            if let t = await translator.translate(text, direction: "zh→en") { text = t }
        }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)

        try? await Task.sleep(nanoseconds: 100_000_000)
        pasteAtCursor()

        let preview = String(text.prefix(30))
        statusMessage = "✅ 已粘贴：\(preview)\(text.count > 30 ? "…" : "")"
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        statusMessage = ""
    }

    private func pasteAtCursor() {
        guard AXIsProcessTrusted() else {
            statusMessage = "⚠️ 请授权辅助功能后手动按 ⌘V"
            return
        }
        let src = CGEventSource(stateID: .hidSystemState)
        let dn = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        dn?.flags = .maskCommand; up?.flags = .maskCommand
        dn?.post(tap: .cgAnnotatedSessionEventTap)
        up?.post(tap: .cgAnnotatedSessionEventTap)
    }
}
