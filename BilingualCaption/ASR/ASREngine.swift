// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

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


@preconcurrency
protocol ASREngine: AnyObject, Sendable {
    var engineName: String { get }
    var channel: ChannelType { get }

    func start() async throws
    func stop() async
    func feed(audioBuffer: AVAudioPCMBuffer, absoluteStartMs: Int64) async
    func setResultHandler(_ handler: @escaping @Sendable (ASRResult) -> Void)
}
