// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var captureManager: AudioCaptureManager
    @EnvironmentObject var asrManager: ASREngineManager
    @ObservedObject var dictation: DictationController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack {
                Image(systemName: captureManager.isRecording ? "waveform.circle.fill" : "mic.circle.fill")
                    .foregroundColor(captureManager.isRecording ? .red : .accentColor)
                    .imageScale(.large)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Parlavox").fontWeight(.semibold)
                    if captureManager.isRecording {
                        Text(captureManager.recordingDuration.durationString)
                            .font(.caption2).foregroundColor(.red)
                        // R2b: 实际引擎真态显示（SV 启动失败回落 WhisperKit 时这里即为 WhisperKit）
                        if !asrManager.actualFinalEngine.isEmpty {
                            Text(asrManager.actualFinalEngine)
                                .font(.caption2).foregroundColor(.secondary)
                        }
                    }
                }
                Spacer()
            }

            Divider()

            // 会议模式选择（非录制中可选）
            if !captureManager.isRecording {
                Picker("", selection: $asrManager.currentPreset) {
                    ForEach(ScenarioProfile.presets) { mode in
                        Label(mode.displayName, systemImage: mode.icon).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            // 录制按钮
            Button(action: {
                Task {
                    if captureManager.isRecording { await captureManager.stopRecording() }
                    else { try? await captureManager.startRecording() }
                }
            }) {
                HStack {
                    Image(systemName: captureManager.isRecording ? "stop.circle" : "record.circle")
                    Text(captureManager.isRecording ? "停止录制" : "开始录制")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.vertical, 2)

            // 听写状态
            if !dictation.statusMessage.isEmpty {
                Text(dictation.statusMessage)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("⌘⇧Space  听写").font(.caption2).foregroundColor(.secondary)
                    Text("⌘⇧T  听写并翻译").font(.caption2).foregroundColor(.secondary)
                }
            }

            // 最近字幕
            let recent = asrManager.segments.filter { $0.type == .final }.suffix(3)
            if !recent.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("最近字幕").font(.caption2).foregroundColor(.secondary)
                    ForEach(Array(recent)) { seg in
                        Text(seg.originalText)
                            .font(.caption)
                            .lineLimit(1)
                            .foregroundColor(.primary.opacity(0.8))
                    }
                }
            }

            Divider()

            Button("打开主窗口") {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.windows.first?.makeKeyAndOrderFront(nil)
            }
            .buttonStyle(.plain)

            Button("退出") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
        }
        .padding(14)
        .frame(width: 260)
    }
}
