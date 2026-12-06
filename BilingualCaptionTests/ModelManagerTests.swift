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

    @Test("svWriteActiveModel 写入正确 key 和 modelDirName（隔离 key，不污染生产 UserDefaults）")
    func writeActiveModel_setsCorrectValue() {
        let isolatedKey = "test.svActiveModelId.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: isolatedKey) }

        // 调用生产函数，注入隔离 key（activate() 内部走同一函数）
        svWriteActiveModel(SenseVoiceModelManager.modelDirName, to: isolatedKey)
        #expect(UserDefaults.standard.string(forKey: isolatedKey) == SenseVoiceModelManager.modelDirName)
    }
}
