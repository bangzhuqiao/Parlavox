import Foundation

struct SpeakerTurn: Codable {
    let label: String
    let start: Double
    let end: Double
}

@MainActor
final class PyannoteService: ObservableObject {
    static let shared = PyannoteService()

    @Published var isReady = false
    @Published var statusMessage = "未启动"

    private var process: Process?
    private var inputPipe: Pipe?
    private var outputPipe: Pipe?
    private var readBuffer = Data()

    var onDiarizationResult: ((String, [SpeakerTurn]) -> Void)?

    private init() {}

    // MARK: - Lifecycle

    func start() {
        guard process == nil else { return }

        let pythonCandidates = ["/usr/bin/python3", "/usr/local/bin/python3",
                                "/opt/homebrew/bin/python3"]
        guard let pythonPath = pythonCandidates.first(where: {
            FileManager.default.fileExists(atPath: $0)
        }) else {
            statusMessage = "Python 未找到"
            return
        }

        let scriptPath = resolveScriptPath()
        guard FileManager.default.fileExists(atPath: scriptPath) else {
            statusMessage = "pyannote_server.py 未找到: \(scriptPath)"
            return
        }

        let proc = Process()
        let inPipe  = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()   // absorb stderr so it doesn't surface to user

        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments     = ["-u", scriptPath]
        proc.standardInput  = inPipe
        proc.standardOutput = outPipe
        proc.standardError  = errPipe
        proc.environment    = ProcessInfo.processInfo.environment

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { @MainActor in self?.handleOutput(data) }
        }

        statusMessage = "启动中…"
        try? proc.run()
        process    = proc
        inputPipe  = inPipe
        outputPipe = outPipe
    }

    func stop() {
        process?.terminate()
        process     = nil
        inputPipe   = nil
        outputPipe  = nil
        isReady     = false
        statusMessage = "已停止"
    }

    // MARK: - Requests

    func diarize(audioPath: String, numSpeakers: Int? = nil) {
        guard isReady, let pipe = inputPipe else { return }
        var msg: [String: Any] = ["action": "diarize", "audio_path": audioPath]
        if let n = numSpeakers { msg["num_speakers"] = n }
        guard let data = try? JSONSerialization.data(withJSONObject: msg),
              let line = String(data: data, encoding: .utf8) else { return }
        pipe.fileHandleForWriting.write((line + "\n").data(using: .utf8)!)
    }

    // MARK: - Private

    private func resolveScriptPath() -> String {
        // Bundled app
        if let p = Bundle.main.path(forResource: "pyannote_server", ofType: "py") {
            return p
        }
        // Dev build: script sits in project/Resources/
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Diarization/
            .deletingLastPathComponent()   // BilingualCaption/
            .deletingLastPathComponent()   // project root
            .appendingPathComponent("Resources/pyannote_server.py")
            .path
    }

    private func handleOutput(_ data: Data) {
        readBuffer.append(data)
        let newline = "\n".data(using: .utf8)!
        while let range = readBuffer.range(of: newline) {
            let lineData = readBuffer.subdata(in: readBuffer.startIndex..<range.lowerBound)
            readBuffer.removeSubrange(readBuffer.startIndex...range.lowerBound)
            parseLine(lineData)
        }
    }

    private func parseLine(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        if let status = json["status"] as? String {
            switch status {
            case "ready":    isReady = true;  statusMessage = "pyannote ✅ 就绪"
            case "starting": statusMessage = "pyannote 加载中…（首次需下载模型）"
            case "error":    statusMessage = "pyannote ❌: \(json["message"] ?? "unknown")"
            default: break
            }
        } else if let rawSpeakers = json["speakers"] as? [[String: Any]],
                  let path = json["audio_path"] as? String {
            let turns = rawSpeakers.compactMap { d -> SpeakerTurn? in
                guard let label = d["label"] as? String,
                      let start = d["start"] as? Double,
                      let end   = d["end"]   as? Double else { return nil }
                return SpeakerTurn(label: label, start: start, end: end)
            }
            onDiarizationResult?(path, turns)
        }
    }
}
