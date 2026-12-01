import Foundation

final class Session: Codable, Identifiable {
    var id: UUID
    var title: String
    var date: Date
    var durationSeconds: Int
    var languageMode: String
    var asrFinalModel: String
    var llmModel: String
    var channelMode: String  // "single" or "dual"
    var audioTotalSizeMB: Double
    var source: String       // "live_recording" or "file_transcription"
    var dataMode: String     // "strict_offline" or "cloud_summary_enabled"
    var flaggedSegments: Int
    var totalSegments: Int

    init(
        id: UUID = UUID(),
        title: String = "新录音",
        date: Date = Date(),
        durationSeconds: Int = 0,
        languageMode: String = "auto",
        asrFinalModel: String = "whisper-large-v3",
        llmModel: String = "qwen3-8b",
        channelMode: String = "single",
        audioTotalSizeMB: Double = 0,
        source: String = "live_recording",
        dataMode: String = "strict_offline"
    ) {
        self.id = id
        self.title = title
        self.date = date
        self.durationSeconds = durationSeconds
        self.languageMode = languageMode
        self.asrFinalModel = asrFinalModel
        self.llmModel = llmModel
        self.channelMode = channelMode
        self.audioTotalSizeMB = audioTotalSizeMB
        self.source = source
        self.dataMode = dataMode
        self.flaggedSegments = 0
        self.totalSegments = 0
    }
}

final class Note: Codable, Identifiable {
    var id: UUID
    var sessionId: UUID
    var title: String
    var content: String       // Markdown
    var tags: [String]
    var group: String
    var isStarred: Bool
    var createdAt: Date
    var updatedAt: Date

    init(sessionId: UUID, title: String, content: String = "") {
        self.id = UUID()
        self.sessionId = sessionId
        self.title = title
        self.content = content
        self.tags = []
        self.group = "未分组"
        self.isStarred = false
        self.createdAt = Date()
        self.updatedAt = Date()
    }
}
