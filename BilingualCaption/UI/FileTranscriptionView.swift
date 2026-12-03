import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

// MARK: - State

final class FileTranscriptionState: ObservableObject {
    @Published var selectedFile: URL?
    @Published var isTranscribing = false
    @Published var progress: Double = 0
    @Published var errorMessage: String?
    @Published var transcribedSegments: [TranscriptSegment] = []
    @Published var selectedLanguage: String = ""  // "" = auto
    @Published var savedToLibrary = false         // 本次转写是否已存入会议库（防重复入库）
    var transcribeTask: Task<Void, Never>?
}

// MARK: - View

struct FileTranscriptionView: View {
    @EnvironmentObject var asrManager: ASREngineManager
    @StateObject private var state = FileTranscriptionState()

    private let supportedTypes: [UTType] = [.audio, .movie, .wav, .mp3, .mpeg4Audio]

    private let languages: [(String, String)] = [
        ("", "自动检测"),
        ("zh", "中文"),
        ("en", "英文"),
        ("ja", "日语"),
        ("ko", "韩语"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            // 顶部控制栏
            HStack(spacing: 12) {
                Button("选择文件") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = supportedTypes
                    panel.begin { result in
                        if result == .OK { state.selectedFile = panel.url; state.transcribedSegments = []; state.savedToLibrary = false }
                    }
                }
                .buttonStyle(.bordered)

                Picker("语言", selection: $state.selectedLanguage) {
                    ForEach(languages, id: \.0) { code, name in
                        Text(name).tag(code)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 110)

                if state.isTranscribing {
                    Button("取消") {
                        state.transcribeTask?.cancel()
                        state.transcribeTask = nil
                        state.isTranscribing = false
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button("开始转写") {
                        if let file = state.selectedFile {
                            state.transcribeTask = Task { await startTranscription(file: file) }
                        }
                    }
                    .disabled(state.selectedFile == nil || !asrManager.whisperLoaded)
                    .buttonStyle(.borderedProminent)
                }

                if !asrManager.whisperLoaded {
                    Label("WhisperKit 加载中…", systemImage: "arrow.down.circle")
                        .font(.caption).foregroundColor(.orange)
                }

                Spacer()

                // 存入会议库：转写结果不再只导出了事——落成会议，进入统一的会议数据流
                if !state.transcribedSegments.isEmpty {
                    Button {
                        saveToLibrary()
                    } label: {
                        Label(state.savedToLibrary ? "已存入会议库" : "存入会议库",
                              systemImage: state.savedToLibrary ? "checkmark.circle.fill" : "tray.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .disabled(state.savedToLibrary)
                    .help("把转写结果保存为一场会议（转写 Tab 可编辑、可生成 AI 总结）")
                }

                // 导出按钮
                if !state.transcribedSegments.isEmpty {
                    Menu("导出") {
                        Button("Markdown (.md)") { exportSegments("md") }
                        Button("字幕 (.srt)") { exportSegments("srt") }
                        Button("表格 (.csv)") { exportSegments("csv") }
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 60)
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.06))

            Divider()

            // 文件拖放区 / 进度 / 结果
            if state.selectedFile == nil {
                dropZone
            } else if state.isTranscribing {
                transcribingView
            } else if !state.transcribedSegments.isEmpty {
                resultView
            } else {
                // 文件已选，等待开始
                VStack(spacing: 12) {
                    Image(systemName: "doc.badge.gearshape").font(.largeTitle).foregroundColor(.secondary)
                    Text(state.selectedFile?.lastPathComponent ?? "").font(.headline)
                    if let err = state.errorMessage {
                        Text(err).foregroundColor(.red).font(.caption)
                    } else {
                        Text("点击「开始转写」开始处理").foregroundColor(.secondary)
                        if !asrManager.whisperLoaded {
                            Text("需要 WhisperKit 加载完成（首次使用自动下载约 1.5GB）")
                                .font(.caption).foregroundColor(.orange)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("离线转写")
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            providers.first?.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                DispatchQueue.main.async {
                    state.selectedFile = url
                    state.transcribedSegments = []
                    state.errorMessage = nil
                    state.savedToLibrary = false
                }
            }
            return true
        }
    }

    private var dropZone: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.down.doc").font(.system(size: 48)).foregroundColor(.secondary)
            Text("拖入音视频文件").font(.headline).foregroundColor(.secondary)
            Text("支持 WAV · FLAC · MP3 · AAC · M4A · MP4")
                .font(.caption).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 2, dash: [8]))
                .padding(24)
        )
    }

    private var transcribingView: some View {
        VStack(spacing: 16) {
            ProgressView(value: state.progress) {
                Text("转写进度：\(Int(state.progress * 100))%")
            }
            .padding(.horizontal, 40)
            Text("正在使用 WhisperKit 转写，请稍候…")
                .font(.caption).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var resultView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(state.transcribedSegments) { seg in
                    HStack(alignment: .top, spacing: 8) {
                        Text(seg.displayTimestamp)
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                            .frame(width: 55, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(seg.originalText).font(.body)
                            if let t = seg.translatedText, !t.isEmpty {
                                Text(t).font(.body).foregroundColor(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .padding(.vertical, 8)
        }
    }

    // MARK: - Transcription

    private func startTranscription(file: URL) async {
        guard asrManager.whisperLoaded else {
            state.errorMessage = "WhisperKit 未加载，请先开始一次录音让其加载"
            return
        }
        state.isTranscribing = true
        state.progress = 0
        state.errorMessage = nil
        state.transcribedSegments = []
        state.savedToLibrary = false

        do {
            // Load and convert to 16kHz Float32 mono
            let (samples, totalSec) = try await loadAudioAs16kHz(url: file)

            // Chunk into 30-second segments
            let chunkSamples = Int(16000 * 30)
            let totalChunks = max(1, Int(ceil(Double(samples.count) / Double(chunkSamples))))
            var allSegments: [TranscriptSegment] = []

            for i in 0..<totalChunks {
                let startIdx = i * chunkSamples
                let endIdx = min(startIdx + chunkSamples, samples.count)
                let chunk = Array(samples[startIdx..<endIdx])
                let startSec = Double(startIdx) / 16000.0

                if let text = try await asrManager.transcribeFileChunk(chunk, language: state.selectedLanguage),
                   !text.isEmpty {
                    let startMs = Int64(startSec * 1000)
                    let endMs = Int64(min(startSec + 30, totalSec) * 1000)
                    var seg = TranscriptSegment(
                        channel: .local, type: .final,
                        absoluteStartMs: startMs, absoluteEndMs: endMs,
                        originalText: text, asrEngine: "WhisperKit[file]"
                    )
                    seg.speakerLabel = "Speaker A"
                    allSegments.append(seg)
                }
                let progress = Double(i + 1) / Double(totalChunks)
                await MainActor.run { state.progress = progress }
            }

            await MainActor.run {
                state.transcribedSegments = allSegments
                state.isTranscribing = false
                state.progress = 1.0
            }
        } catch {
            await MainActor.run {
                state.errorMessage = "转写失败: \(error.localizedDescription)"
                state.isTranscribing = false
            }
        }
    }

    /// Load audio file and resample to 16kHz Float32 mono using AVAudioEngine
    private func loadAudioAs16kHz(url: URL) async throws -> (samples: [Float], durationSec: Double) {
        let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

        let audioFile = try AVAudioFile(forReading: url)
        let srcFormat = audioFile.processingFormat
        let srcLength = audioFile.length
        let durationSec = Double(srcLength) / srcFormat.sampleRate

        // If already 16kHz mono, read directly
        if srcFormat.sampleRate == 16000 && srcFormat.channelCount == 1 {
            let buf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: AVAudioFrameCount(srcLength))!
            try audioFile.read(into: buf)
            let data = Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength)))
            return (data, durationSec)
        }

        // Otherwise convert using AVAudioConverter
        guard let converter = AVAudioConverter(from: srcFormat, to: targetFormat) else {
            throw NSError(domain: "FileTranscription", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法创建音频转换器"])
        }

        let targetFrames = AVAudioFrameCount(Double(srcLength) * 16000 / srcFormat.sampleRate) + 1
        let outputBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: targetFrames)!

        // Read source in chunks
        let srcBufSize: AVAudioFrameCount = 65536
        let srcBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: srcBufSize)!
        var allSamples: [Float] = []

        while audioFile.framePosition < srcLength {
            let remaining = AVAudioFrameCount(srcLength - audioFile.framePosition)
            let toRead = min(remaining, srcBufSize)
            try audioFile.read(into: srcBuf, frameCount: toRead)

            var inputFinished = false
            let status = converter.convert(to: outputBuf, error: nil) { _, outStatus in
                if inputFinished {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                inputFinished = true
                outStatus.pointee = .haveData
                return srcBuf
            }
            if status == .error { break }
            if let ptr = outputBuf.floatChannelData?[0] {
                allSamples.append(contentsOf: Array(UnsafeBufferPointer(start: ptr, count: Int(outputBuf.frameLength))))
            }
        }

        return (allSamples, durationSec)
    }

    // MARK: - Export

    @MainActor
    private func saveToLibrary() {
        let segs = state.transcribedSegments
        guard !segs.isEmpty, let file = state.selectedFile else { return }
        let dur = Int((segs.map(\.absoluteEndMs).max() ?? 0) / 1000)
        MeetingLibrary.shared.createMeetingFromFileTranscription(
            fileName: file.deletingPathExtension().lastPathComponent,
            segments: segs,
            durationSeconds: dur
        )
        state.savedToLibrary = true
    }

    private func exportSegments(_ ext: String) {
        let content: String
        switch ext {
        case "md":  content = ExportManager.exportMarkdown(segments: state.transcribedSegments, sessionTitle: state.selectedFile?.deletingPathExtension().lastPathComponent ?? "转写")
        case "srt": content = ExportManager.exportSRT(segments: state.transcribedSegments)
        default:    content = ExportManager.exportCSV(segments: state.transcribedSegments)
        }
        let name = (state.selectedFile?.deletingPathExtension().lastPathComponent ?? "转写") + ".\(ext)"
        if let url = ExportManager.saveToTemp(content, name: name) {
            NSWorkspace.shared.open(url)
        }
    }
}
