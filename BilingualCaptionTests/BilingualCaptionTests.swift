import Testing
import Foundation

// NOTE: These tests cover pure-Swift model logic that has no dependency on
// AppKit / AVFoundation / WhisperKit. UI-layer and ASR tests require manual
// or integration testing with real microphone input.

// MARK: - NoteModels (copied types for isolation)

// Mirror NoteFolder / NoteSegment / AppNote here so the test target compiles
// independently of the main executable target.

private struct TFolder: Equatable {
    let id: UUID; var name: String; var parentId: UUID?; var isDefault: Bool; var sortOrder: Int
    static let meetingsId = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let defaults: [TFolder] = [
        TFolder(id: meetingsId,  name: "会议录音", parentId: nil, isDefault: true, sortOrder: 0),
        TFolder(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, name: "听写记录", parentId: nil, isDefault: true, sortOrder: 1),
        TFolder(id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!, name: "文件转写", parentId: nil, isDefault: true, sortOrder: 2),
    ]
}

private struct TSegment {
    let timestampMs: Int64; let speaker: String; let original: String; let translated: String?
    var displayTimestamp: String {
        let s = Int(max(0, timestampMs) / 1000); return String(format: "%02d:%02d", s/60, s%60)
    }
}

private struct TNote {
    let id: UUID; var title: String; let date: Date
    var folderId: UUID?; var segments: [TSegment]
    var aiSummary: String?; var durationSeconds: Int; var languageMode: String

    var snippet: String { segments.first?.original ?? "" }

    func toMarkdown() -> String {
        var md = "# \(title)\n\n"
        md += "**语言：** \(languageMode)  |  **时长：** \(durationSeconds/60):\(String(format: "%02d", durationSeconds%60))\n\n"
        if let s = aiSummary { md += "## AI 总结\n\n\(s)\n\n" }
        md += "---\n\n"
        for seg in segments {
            md += "### \(seg.displayTimestamp) — \(seg.speaker)\n\n"
            md += "> **原文：** \(seg.original)\n"
            if let t = seg.translated { md += "> **译文：** \(t)\n" }
            md += "\n"
        }
        return md
    }
}

// MARK: - Tests

struct NoteSegmentTimestampTests {
    @Test("65 seconds formats as 01:05")
    func timestamp65() {
        let seg = TSegment(timestampMs: 65_000, speaker: "A", original: "x", translated: nil)
        #expect(seg.displayTimestamp == "01:05")
    }

    @Test("0 ms formats as 00:00")
    func timestampZero() {
        let seg = TSegment(timestampMs: 0, speaker: "A", original: "x", translated: nil)
        #expect(seg.displayTimestamp == "00:00")
    }

    @Test("3600 seconds formats as 60:00")
    func timestamp3600() {
        let seg = TSegment(timestampMs: 3_600_000, speaker: "A", original: "x", translated: nil)
        #expect(seg.displayTimestamp == "60:00")
    }
}

struct NoteMarkdownTests {
    @Test("Markdown contains title, speaker, original and translated text")
    func bilingualMarkdown() {
        let seg = TSegment(timestampMs: 65_000, speaker: "Speaker A", original: "Hello world", translated: "你好世界")
        let note = TNote(id: UUID(), title: "Test Meeting", date: Date(), folderId: nil,
                         segments: [seg], aiSummary: "My summary", durationSeconds: 125, languageMode: "en→zh")
        let md = note.toMarkdown()
        #expect(md.contains("Test Meeting"))
        #expect(md.contains("Hello world"))
        #expect(md.contains("你好世界"))
        #expect(md.contains("Speaker A"))
        #expect(md.contains("01:05"))
        #expect(md.contains("My summary"))
        #expect(md.contains("en→zh"))
    }

    @Test("Markdown without translation omits 译文 line")
    func noTranslation() {
        let seg = TSegment(timestampMs: 1_000, speaker: "A", original: "Only original", translated: nil)
        let note = TNote(id: UUID(), title: "T", date: Date(), folderId: nil,
                         segments: [seg], aiSummary: nil, durationSeconds: 10, languageMode: "en→zh")
        let md = note.toMarkdown()
        #expect(md.contains("Only original"))
        #expect(!md.contains("译文"))
    }

    @Test("Note with no segments still has title")
    func emptyNote() {
        let note = TNote(id: UUID(), title: "Empty", date: Date(), folderId: nil,
                         segments: [], aiSummary: nil, durationSeconds: 0, languageMode: "en→zh")
        let md = note.toMarkdown()
        #expect(md.contains("Empty"))
    }
}

struct NoteSnippetTests {
    @Test("snippet returns first segment original text")
    func snippetFirst() {
        let segs = [
            TSegment(timestampMs: 0, speaker: "A", original: "First", translated: nil),
            TSegment(timestampMs: 1000, speaker: "B", original: "Second", translated: nil),
        ]
        let note = TNote(id: UUID(), title: "T", date: Date(), folderId: nil,
                         segments: segs, aiSummary: nil, durationSeconds: 5, languageMode: "en→zh")
        #expect(note.snippet == "First")
    }

    @Test("snippet is empty for note with no segments")
    func snippetEmpty() {
        let note = TNote(id: UUID(), title: "T", date: Date(), folderId: nil,
                         segments: [], aiSummary: nil, durationSeconds: 0, languageMode: "en→zh")
        #expect(note.snippet == "")
    }
}

struct FolderTests {
    @Test("Default folders: count=3, all isDefault, first name is 会议录音")
    func defaultFolders() {
        #expect(TFolder.defaults.count == 3)
        #expect(TFolder.defaults.allSatisfy { $0.isDefault })
        #expect(TFolder.defaults.first?.name == "会议录音")
    }

    @Test("Meetings folder has stable fixed UUID")
    func meetingsUUID() {
        #expect(TFolder.defaults[0].id == TFolder.meetingsId)
    }

    @Test("Child folder has parent's id as parentId")
    func parentChild() {
        let parentId = UUID()
        let parent = TFolder(id: parentId, name: "Parent", parentId: nil, isDefault: false, sortOrder: 0)
        let child  = TFolder(id: UUID(), name: "Child", parentId: parentId, isDefault: false, sortOrder: 0)
        #expect(parent.parentId == nil)
        #expect(child.parentId == parentId)
    }
}

struct DurationFormattingTests {
    private func fmt(_ sec: Int) -> String {
        sec < 3600
            ? String(format: "%d分%02d秒", sec/60, sec%60)
            : String(format: "%d时%02d分", sec/3600, (sec%3600)/60)
    }

    @Test("125s formats as 2分05秒")
    func duration125() { #expect(fmt(125) == "2分05秒") }

    @Test("3661s formats as 1时01分")
    func duration3661() { #expect(fmt(3661) == "1时01分") }

    @Test("0s formats as 0分00秒")
    func duration0() { #expect(fmt(0) == "0分00秒") }
}
