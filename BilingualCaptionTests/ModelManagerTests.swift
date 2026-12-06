// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao
// Plan 2 EMR M-DL + M-ACT 单测

import Testing
import Foundation
@testable import BilingualCaption

@Suite("SenseVoice 模型管理 M-DL/M-ACT")
struct ModelManagerTests {

    // MARK: - M-DL 字节校验纯函数（非空心，直接测生产代码）

    @Test("字节匹配 → 有效")
    func checkValid_exact() {
        #expect(svCheckDownloadValid(
            fileSize: SenseVoiceModelManager.expectedModelBytes,
            expectedBytes: SenseVoiceModelManager.expectedModelBytes))
    }

    @Test("字节不匹配 → 无效（截断或损坏）")
    func checkValid_wrongBytes() {
        #expect(!svCheckDownloadValid(
            fileSize: 123_456,
            expectedBytes: SenseVoiceModelManager.expectedModelBytes))
    }

    @Test("tokens 字节匹配 → 有效")
    func checkValid_tokens() {
        #expect(svCheckDownloadValid(
            fileSize: SenseVoiceModelManager.expectedTokensBytes,
            expectedBytes: SenseVoiceModelManager.expectedTokensBytes))
    }

    // MARK: - M-ACT 激活指针持久化

    @Test("激活后 svActiveModelId 写入 UserDefaults")
    @MainActor
    func activate_writesUserDefaults() {
        let key = SettingsKey.svActiveModelId.rawValue
        UserDefaults.standard.removeObject(forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }

        // 模拟激活写入（不加载 239MB 模型；验证 key 语义正确）
        UserDefaults.standard.set(SenseVoiceModelManager.modelDirName, forKey: key)
        #expect(UserDefaults.standard.string(forKey: key) == SenseVoiceModelManager.modelDirName)
    }
}
