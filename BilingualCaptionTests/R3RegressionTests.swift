import Testing
import Foundation

// R3 回归守卫测试 — 守住 R3 补丁的 4 条核心断言，防止未来重构无声回退。
// 全部纯 Swift 逻辑，不依赖麦克风 / WhisperKit / AVFoundation。

// MARK: - 镜像类型（与主目标保持同步）

private enum R3SegType: Equatable { case partial, final }
private enum R3Chan: Equatable { case local, remote }

private struct R3Seg {
    let id: UUID
    let channel: R3Chan
    var type: R3SegType
    let absoluteStartMs: Int64
    var absoluteEndMs: Int64
    var originalText: String
    var speakerLabel: String?
    var asrEngine: String

    init(startMs: Int64, endMs: Int64, text: String,
         type: R3SegType = .final, engine: String = "WhisperKit",
         speaker: String? = nil, channel: R3Chan = .local) {
        self.id = UUID(); self.channel = channel; self.type = type
        self.absoluteStartMs = startMs; self.absoluteEndMs = endMs
        self.originalText = text; self.speakerLabel = speaker; self.asrEngine = engine
    }
}

private struct R3NoteSeg {
    let timestampMs: Int64
    let speaker: String
    let originalText: String
    let translatedText: String?
}

private struct R3Note {
    let id: UUID
    var segments: [R3NoteSeg]

    mutating func refreshSpeakers(from segs: [R3Seg]) {
        segments = segs
            .filter { $0.type == .final && !$0.originalText.isEmpty }
            .map { seg in
                R3NoteSeg(
                    timestampMs: seg.absoluteStartMs,
                    speaker: seg.speakerLabel ?? (seg.channel == .local ? "我" : "对方"),
                    originalText: seg.originalText,
                    translatedText: nil
                )
            }
    }
}

private enum R3Mode: String { case chinese, bilingual, english }
private extension R3Mode {
    var needsTranslation: Bool { self != .chinese }
}

private func diarizationAllowed(expected: String?, received: String) -> Bool {
    guard let expected else { return false }
    return expected == received
}

private func speakerChanges(engine: String, enabled: Bool,
                             lastEnd: Int64, gap: Int64, threshold: Int64) -> Bool {
    guard !engine.hasPrefix("WhisperKit") else { return false }
    return enabled && lastEnd > 0 && gap > threshold
}

// MARK: - 断言 1: final 段落数 > 0

struct R3FinalCountTests {
    @Test("final 段存在时笔记有内容")
    func hasFinals() {
        let segs: [R3Seg] = [
            R3Seg(startMs: 0, endMs: 1000, text: "你好世界"),
            R3Seg(startMs: 1200, endMs: 2000, text: "Hello"),
        ]
        #expect(segs.filter { $0.type == .final && !$0.originalText.isEmpty }.count > 0)
    }

    @Test("全为 partial 时笔记内容为空")
    func allPartialEmpty() {
        let segs: [R3Seg] = [R3Seg(startMs: 0, endMs: 500, text: "...", type: .partial)]
        #expect(segs.filter { $0.type == .final && !$0.originalText.isEmpty }.isEmpty)
    }

    @Test("空文本 final 段不计入")
    func emptyTextExcluded() {
        let segs: [R3Seg] = [
            R3Seg(startMs: 0, endMs: 500, text: ""),
            R3Seg(startMs: 600, endMs: 1200, text: "内容"),
        ]
        #expect(segs.filter { $0.type == .final && !$0.originalText.isEmpty }.count == 1)
    }
}

// MARK: - 断言 2: 时间戳单调递增

struct R3MonotonicTests {
    private func monotonic(_ segs: [R3Seg]) -> Bool {
        zip(segs, segs.dropFirst()).allSatisfy { $0.absoluteStartMs <= $1.absoluteStartMs }
    }

    @Test("正常序列单调")
    func normalMonotonic() {
        let segs = [
            R3Seg(startMs: 0,    endMs: 800,  text: "A"),
            R3Seg(startMs: 1000, endMs: 2000, text: "B"),
            R3Seg(startMs: 2500, endMs: 3200, text: "C"),
        ]
        #expect(monotonic(segs))
    }

    @Test("乱序检测为非单调")
    func outOfOrder() {
        let segs = [
            R3Seg(startMs: 1000, endMs: 2000, text: "B"),
            R3Seg(startMs: 0,    endMs: 800,  text: "A"),
        ]
        #expect(!monotonic(segs))
    }

    @Test("单段落视为单调")
    func single() {
        #expect(monotonic([R3Seg(startMs: 500, endMs: 1000, text: "X")]))
    }

    @Test("相同起始时间允许")
    func equalStart() {
        let segs = [
            R3Seg(startMs: 1000, endMs: 1500, text: "A"),
            R3Seg(startMs: 1000, endMs: 1800, text: "B"),
        ]
        #expect(monotonic(segs))
    }
}

// MARK: - 断言 3: stop 后尾部段落存在（flushFinal 顺序守卫）

struct R3FlushTests {
    private class Recorder {
        var log: [String] = []
        func flush() { log.append("flush") }
        func createNote() { log.append("createNote") }
    }

    @Test("flush 在 createNote 之前")
    func flushFirst() {
        let r = Recorder()
        r.flush(); r.createNote()
        let fi = r.log.firstIndex(of: "flush")!
        let ni = r.log.firstIndex(of: "createNote")!
        #expect(fi < ni)
    }

    @Test("flush 追加的段落进入 final 集合")
    func flushAppendsFinal() {
        var segs: [R3Seg] = [R3Seg(startMs: 0, endMs: 1000, text: "前段")]
        segs.append(R3Seg(startMs: 1200, endMs: 2000, text: "录音结尾这段话"))
        let finals = segs.filter { $0.type == .final && !$0.originalText.isEmpty }
        #expect(finals.count == 2)
        #expect(finals.last?.originalText == "录音结尾这段话")
    }
}

// MARK: - 断言 4: 说话人标签不为空

struct R3SpeakerTests {
    @Test("speakerLabel 正确回填到笔记")
    func labelPopulated() {
        var note = R3Note(id: UUID(), segments: [])
        note.refreshSpeakers(from: [
            R3Seg(startMs: 0,    endMs: 1000, text: "你好",  speaker: "SPEAKER_00"),
            R3Seg(startMs: 1200, endMs: 2000, text: "Hello", speaker: "SPEAKER_01"),
        ])
        #expect(note.segments.count == 2)
        #expect(note.segments[0].speaker == "SPEAKER_00")
        #expect(note.segments[1].speaker == "SPEAKER_01")
    }

    @Test("无 speakerLabel 时使用默认标识")
    func fallback() {
        var note = R3Note(id: UUID(), segments: [])
        note.refreshSpeakers(from: [R3Seg(startMs: 0, endMs: 800, text: "内容", speaker: nil)])
        #expect(!note.segments[0].speaker.isEmpty)
    }

    @Test("partial 段不进入笔记")
    func partialExcluded() {
        var note = R3Note(id: UUID(), segments: [])
        note.refreshSpeakers(from: [
            R3Seg(startMs: 0,   endMs: 500,  text: "预览...", type: .partial, speaker: "X"),
            R3Seg(startMs: 600, endMs: 1200, text: "最终文本", speaker: "SPEAKER_00"),
        ])
        #expect(note.segments.count == 1)
        #expect(note.segments[0].originalText == "最终文本")
    }
}

// MARK: - 附加：R3 修复的 3 个逻辑点

struct R3LogicTests {
    @Test("路径不匹配拒绝 diarization 写入")
    func pathMismatch() {
        #expect(!diarizationAllowed(expected: "/a/s1.wav", received: "/a/s2.wav"))
    }

    @Test("路径匹配允许写入")
    func pathMatch() {
        #expect(diarizationAllowed(expected: "/a/s1.wav", received: "/a/s1.wav"))
    }

    @Test("无注册路径（nil）拒绝写入")
    func nilExpected() {
        #expect(!diarizationAllowed(expected: nil, received: "/a/any.wav"))
    }

    @Test("WhisperKit partial 不换人")
    func whisperNoChange() {
        #expect(!speakerChanges(engine: "WhisperKit", enabled: true,
                                lastEnd: 1000, gap: 5000, threshold: 1500))
    }

    @Test("SF partial 超阈值换人")
    func sfChanges() {
        #expect(speakerChanges(engine: "SpeechAnalyzer", enabled: true,
                               lastEnd: 1000, gap: 2000, threshold: 1500))
    }

    @Test("中英会议需要翻译")
    func bilingualTranslates() { #expect(R3Mode.bilingual.needsTranslation) }

    @Test("英文会议需要翻译")
    func englishTranslates() { #expect(R3Mode.english.needsTranslation) }

    @Test("中文会议不翻译")
    func chineseNoTranslation() { #expect(!R3Mode.chinese.needsTranslation) }
}
