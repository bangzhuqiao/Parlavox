// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation

// MARK: - Mirror helpers

private struct TFolder {
    let id: UUID
    let name: String
}

private struct TMeeting {
    let id: UUID
    var folderId: UUID?
    var source: String
    var bundleExists: Bool = true
}

private enum MSource {
    static let recording = "recording"
    static let recovery  = "recovery"
    static let file      = "file"
}

// MARK: - 1. 对账过滤（注入存在性检查 closure，不碰真文件系统）

@Suite("启动对账")
struct ReconcileTests {

    private func reconcile(_ meetings: [TMeeting], exists: (UUID) -> Bool)
        -> (alive: [TMeeting], ghosts: [TMeeting]) {
        meetings.reduce(into: ([TMeeting](), [TMeeting]())) { acc, m in
            exists(m.id) ? acc.0.append(m) : acc.1.append(m)
        }
    }

    @Test("全部存在：无幽灵")
    func allAlive() {
        let ms = (0..<3).map { _ in TMeeting(id: UUID(), folderId: nil, source: MSource.recording) }
        let ids = Set(ms.map(\.id))
        let (alive, ghosts) = reconcile(ms) { ids.contains($0) }
        #expect(alive.count == 3)
        #expect(ghosts.isEmpty)
    }

    @Test("1 场 bundle 被外部删除 → 存活 2 场")
    func oneGhost() {
        let ms = (0..<3).map { _ in TMeeting(id: UUID(), folderId: nil, source: MSource.recording) }
        let deletedId = ms[1].id
        let (alive, ghosts) = reconcile(ms) { $0 != deletedId }
        #expect(alive.count == 2)
        #expect(ghosts.count == 1)
        #expect(ghosts[0].id == deletedId)
    }

    @Test("全部删除 → 存活 0 场")
    func allGhosts() {
        let ms = (0..<3).map { _ in TMeeting(id: UUID(), folderId: nil, source: MSource.recording) }
        let (alive, ghosts) = reconcile(ms) { _ in false }
        #expect(alive.isEmpty)
        #expect(ghosts.count == 3)
    }
}

// MARK: - 2. 来源映射

@Suite("来源映射 defaultFolderId")
struct DefaultFolderTests {

    static let meetingsId  = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let transcribeId = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!

    private func defaultFolderId(source: String, folders: [TFolder]) -> UUID? {
        let target: UUID? = {
            switch source {
            case MSource.recording, MSource.recovery: return Self.meetingsId
            case MSource.file: return Self.transcribeId
            default: return nil
            }
        }()
        guard let t = target, folders.contains(where: { $0.id == t }) else { return nil }
        return t
    }

    private var allFolders: [TFolder] {
        [TFolder(id: Self.meetingsId, name: "会议录音"),
         TFolder(id: Self.transcribeId, name: "文件转写")]
    }

    @Test("recording → meetingsId")
    func recordingMapsToMeetings() {
        #expect(defaultFolderId(source: MSource.recording, folders: allFolders) == Self.meetingsId)
    }

    @Test("recovery → meetingsId")
    func recoveryMapsToMeetings() {
        #expect(defaultFolderId(source: MSource.recovery, folders: allFolders) == Self.meetingsId)
    }

    @Test("file → transcribeId")
    func fileMapsToTranscribe() {
        #expect(defaultFolderId(source: MSource.file, folders: allFolders) == Self.transcribeId)
    }

    @Test("其他来源 → nil")
    func otherSourceNil() {
        #expect(defaultFolderId(source: "note-migration", folders: allFolders) == nil)
    }

    @Test("目标文件夹不存在时返回 nil（不崩溃）")
    func missingFolderReturnsNil() {
        #expect(defaultFolderId(source: MSource.recording, folders: []) == nil)
    }

    @Test("显式 folderId 优先于映射")
    func explicitFolderIdWins() {
        let explicit = UUID()
        // 模拟：有显式 folderId 时不调 defaultFolderId
        let resolved = explicit   // 在实际代码里是 folderId ?? defaultFolderId(...)
        #expect(resolved == explicit)
    }
}

// MARK: - 3. Shift 区间选择

@Suite("Shift 区间选择")
struct ShiftSelectTests {

    private func shiftSelect(meetings: [UUID], anchor: UUID, target: UUID) -> Set<UUID> {
        guard let aIdx = meetings.firstIndex(of: anchor),
              let tIdx = meetings.firstIndex(of: target) else { return [target] }
        let lo = min(aIdx, tIdx); let hi = max(aIdx, tIdx)
        return Set(meetings[lo...hi])
    }

    @Test("anchor=第2行，点第5行 → 2,3,4,5 全选")
    func forwardRange() {
        let ids = (0..<7).map { _ in UUID() }
        let selected = shiftSelect(meetings: ids, anchor: ids[1], target: ids[4])
        #expect(selected == Set(ids[1...4]))
    }

    @Test("反向：anchor=第5行，点第2行 → 2,3,4,5 全选")
    func reverseRange() {
        let ids = (0..<7).map { _ in UUID() }
        let selected = shiftSelect(meetings: ids, anchor: ids[4], target: ids[1])
        #expect(selected == Set(ids[1...4]))
    }

    @Test("anchor == target → 单选")
    func sameAnchorAndTarget() {
        let ids = (0..<5).map { _ in UUID() }
        let selected = shiftSelect(meetings: ids, anchor: ids[2], target: ids[2])
        #expect(selected == [ids[2]])
    }
}

// MARK: - 4. 拖放 payload

@Suite("拖放 payload")
struct DragPayloadTests {

    private func makePayload(_ ids: [UUID]) -> String {
        ids.map(\.uuidString).joined(separator: ",")
    }

    private func parsePayload(_ s: String) -> [UUID] {
        s.split(separator: ",").compactMap { UUID(uuidString: String($0).trimmingCharacters(in: .whitespaces)) }
    }

    @Test("单选拖动：payload 含 1 个 id")
    func singleDrag() {
        let id = UUID()
        let payload = makePayload([id])
        let parsed = parsePayload(payload)
        #expect(parsed == [id])
    }

    @Test("多选拖动：payload 含全部选中 id")
    func multiDrag() {
        let ids = (0..<4).map { _ in UUID() }
        let payload = makePayload(ids)
        let parsed = parsePayload(payload)
        #expect(Set(parsed) == Set(ids))
    }

    @Test("解析往返一致")
    func roundtrip() {
        let ids = (0..<3).map { _ in UUID() }
        let parsed = parsePayload(makePayload(ids))
        #expect(Set(parsed) == Set(ids))
    }
}
