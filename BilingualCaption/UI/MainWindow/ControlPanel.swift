import SwiftUI
import AppKit

final class ControlPanelState: ObservableObject {
    @Published var showFloatingPanel = false
    @Published var showDebug = false
}

struct ControlPanel: View {
    @EnvironmentObject var captureManager: AudioCaptureManager
    @EnvironmentObject var asrManager: ASREngineManager
    @ObservedObject var windowState: MainWindowState
    @StateObject private var panelState = ControlPanelState()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button(action: toggleRecording) {
                HStack {
                    Image(systemName: captureManager.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                        .font(.title2)
                        .foregroundColor(captureManager.isRecording ? .red : .accentColor)
                    Text(captureManager.isRecording ? "停止录制" : "开始录制")
                        .fontWeight(.medium)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(captureManager.isRecording
                              ? Color.red.opacity(0.1)
                              : Color.accentColor.opacity(0.1))
                )
            }
            .buttonStyle(.plain)

            if captureManager.isRecording {
                HStack {
                    Circle().fill(.red).frame(width: 8, height: 8)
                    Text(formatDuration(captureManager.recordingDuration))
                        .font(.system(.body, design: .monospaced))
                        .foregroundColor(.red)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("识别语言").font(.caption).foregroundColor(.secondary)
                Picker("", selection: $windowState.selectedMode) {
                    ForEach(LanguageMode.allCases.filter { $0 != .fast && $0 != .fallback }, id: \.self) {
                        Text($0.displayName).tag($0)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: windowState.selectedMode) { _, mode in
                    asrManager.switchLanguageMode(mode)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("字幕字号").font(.caption).foregroundColor(.secondary)
                HStack {
                    Button("A-") { }
                    Text("16")
                        .frame(width: 30)
                        .font(.caption)
                    Button("A+") { }
                }
            }

            // 說話人切換按鈕（2 秒停頓自動切，也可手動）
            if captureManager.isRecording {
                VStack(alignment: .leading, spacing: 4) {
                    Text("當前說話人").font(.caption).foregroundColor(.secondary)
                    HStack {
                        Text(asrManager.currentSpeaker)
                            .font(.system(.body, design: .rounded).bold())
                            .foregroundColor(.accentColor)
                        Spacer()
                        Button("換人") { asrManager.nextSpeaker() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }

            Divider()

            Toggle(isOn: $panelState.showFloatingPanel) {
                Label("悬浮字幕", systemImage: "rectangle.on.rectangle")
                    .font(.body)
            }
            .toggleStyle(.switch)
            .onChange(of: panelState.showFloatingPanel) { _, show in
                if show {
                    FloatingSubtitlePanel.shared.show()
                } else {
                    FloatingSubtitlePanel.shared.hide()
                }
            }

            // 导出按钮
            if !asrManager.segments.filter({ $0.type == .final }).isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("导出").font(.caption).foregroundColor(.secondary)
                    HStack(spacing: 4) {
                        exportBtn("MD",  ext: "md")
                        exportBtn("SRT", ext: "srt")
                        exportBtn("CSV", ext: "csv")
                    }
                }
            }

            Spacer()

            Text("\(asrManager.segments.filter { $0.type == .final }.count) 条字幕")
                .font(.caption)
                .foregroundColor(.secondary)

            // 保存为笔记（录制停止后出现）
            if !asrManager.segments.filter({ $0.type == .final }).isEmpty && !captureManager.isRecording {
                Button("📝 保存为笔记") {
                    let segs = asrManager.segments.filter { $0.type == .final && !$0.originalText.isEmpty }
                    if !segs.isEmpty {
                        NotesManager.shared.createNoteFromRecording(
                            segments: segs,
                            durationSeconds: Int(captureManager.recordingDuration),
                            languageMode: asrManager.currentLanguageMode == .chinesePrimary ? "zh→en" : "en→zh"
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .frame(maxWidth: .infinity)
            }

            // 调试面板（可折叠）
            Divider()
            Button(panelState.showDebug ? "▲ 隐藏日志" : "▼ 调试日志") {
                panelState.showDebug.toggle()
            }
            .font(.caption)
            .buttonStyle(.plain)
            .foregroundColor(.secondary)

            if panelState.showDebug {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(asrManager.debugLog.suffix(20), id: \.self) { line in
                            Text(line)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundColor(.primary.opacity(0.7))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(height: 150)
                .background(Color.black.opacity(0.08))
                .cornerRadius(6)
            }
        }
        .padding(12)
    }

    private func toggleRecording() {
        Task {
            if captureManager.isRecording {
                await captureManager.stopRecording()
            } else {
                try? await captureManager.startRecording()
            }
        }
    }

    @ViewBuilder
    private func exportBtn(_ label: String, ext: String) -> some View {
        Button(label) { doExport(ext: ext) }
            .buttonStyle(.bordered)
            .controlSize(.mini)
    }

    private func doExport(ext: String) {
        let title = "会议记录_\(DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .none).replacingOccurrences(of: "/", with: "-"))"
        let filename = "\(title).\(ext)"
        let content: String
        switch ext {
        case "md":  content = ExportManager.exportMarkdown(segments: asrManager.segments, sessionTitle: title)
        case "srt": content = ExportManager.exportSRT(segments: asrManager.segments)
        default:    content = ExportManager.exportCSV(segments: asrManager.segments)
        }
        guard let tmp = ExportManager.saveToTemp(content, name: filename) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename
        if panel.runModal() == .OK, let dest = panel.url {
            try? FileManager.default.copyItem(at: tmp, to: dest)
        }
    }

    private func formatDuration(_ t: TimeInterval) -> String {
        let h = Int(t) / 3600
        let m = (Int(t) % 3600) / 60
        let s = Int(t) % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
}
