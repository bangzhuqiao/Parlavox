import AVFoundation
import Foundation

// 会话音频录制器（WAV 格式，libFLAC 在 Phase 2 替换）
final class AudioFileRecorder {
    private var audioFile: AVAudioFile?
    private let recordingDir: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        recordingDir = support.appendingPathComponent("BilingualCaption/sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: recordingDir, withIntermediateDirectories: true)
    }

    private(set) var currentSessionDir: URL?

    func startSession(title: String) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let safe = title.prefix(20).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: " ", with: "_")
        let name = "\(formatter.string(from: Date()))_\(safe)"
        let dir = recordingDir.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        currentSessionDir = dir
        return dir
    }

    func appendRaw(buffer: AVAudioPCMBuffer) {
        guard let dir = currentSessionDir else { return }
        let url = dir.appendingPathComponent("audio_raw.wav")
        if audioFile == nil {
            audioFile = try? AVAudioFile(forWriting: url, settings: buffer.format.settings)
        }
        try? audioFile?.write(from: buffer)
    }

    func stopSession() {
        audioFile = nil
    }

    func sessionAudioURL() -> URL? {
        currentSessionDir?.appendingPathComponent("audio_raw.wav")
    }
}
