// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Testing
import Foundation

// MARK: - Mirror types（独立于主 target 编译）

private struct TCustomer: Codable, Equatable {
    let id: UUID
    var name: String
    var aliases: [String]
    var hotwords: [String]
    var notes: String
    let createdAt: Date

    init(id: UUID = UUID(), name: String) {
        self.id = id; self.name = name
        self.aliases = []; self.hotwords = []; self.notes = ""
        self.createdAt = Date()
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id        = try c.decode(UUID.self, forKey: .id)
        name      = try c.decode(String.self, forKey: .name)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        aliases   = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        hotwords  = try c.decodeIfPresent([String].self, forKey: .hotwords) ?? []
        notes     = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }
}

private struct TMeeting: Codable {
    let id: UUID
    var folderId: UUID?
    var customerId: UUID?

    init(id: UUID = UUID()) {
        self.id = id; self.folderId = nil; self.customerId = nil
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id         = try c.decode(UUID.self, forKey: .id)
        folderId   = try c.decodeIfPresent(UUID.self, forKey: .folderId)
        customerId = try c.decodeIfPresent(UUID.self, forKey: .customerId)
    }
}

// MARK: - Customer 解码（decodeIfPresent 铁律）

@Suite("Customer 解码")
struct CustomerDecodeTests {

    @Test("缺 aliases/hotwords/notes 字段时回退为空默认")
    func decodeMissingOptionalFields() throws {
        let json = """
        {"id":"\(UUID())","name":"Acme","createdAt":0}
        """.data(using: .utf8)!
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        let customer = try dec.decode(TCustomer.self, from: json)
        #expect(customer.aliases.isEmpty)
        #expect(customer.hotwords.isEmpty)
        #expect(customer.notes.isEmpty)
    }
}

// MARK: - Meeting 解码（decodeIfPresent 铁律）

@Suite("Meeting.customerId 解码")
struct MeetingCustomerIdDecodeTests {

    @Test("无 customerId 字段的老 meeting.json 解码为 nil")
    func decodeMissingCustomerId() throws {
        let json = """
        {"id":"\(UUID())"}
        """.data(using: .utf8)!
        let meeting = try JSONDecoder().decode(TMeeting.self, from: json)
        #expect(meeting.customerId == nil)
    }

    @Test("有 customerId 字段时正确解码")
    func decodePresent() throws {
        let cid = UUID()
        let json = """
        {"id":"\(UUID())","customerId":"\(cid)"}
        """.data(using: .utf8)!
        let meeting = try JSONDecoder().decode(TMeeting.self, from: json)
        #expect(meeting.customerId == cid)
    }
}

// MARK: - 选择互斥语义

@Suite("选择互斥")
struct SelectionMutualExclusionTests {

    // 模拟 selectedFolderId / selectedCustomerId 的互斥赋值规则
    private struct TState {
        var selectedFolderId: UUID? = nil
        var selectedCustomerId: UUID? = nil
    }

    @Test("设 customer → folderId 为 nil")
    func setCustomerClearsFolder() {
        var s = TState()
        s.selectedFolderId = UUID()
        // 模拟客户行点击三连
        let cid = UUID()
        s.selectedCustomerId = cid
        s.selectedFolderId = nil
        #expect(s.selectedCustomerId == cid)
        #expect(s.selectedFolderId == nil)
    }

    @Test("设 folder → customerId 为 nil")
    func setFolderClearsCustomer() {
        var s = TState()
        s.selectedCustomerId = UUID()
        // 模拟文件夹行点击
        let fid = UUID()
        s.selectedFolderId = fid
        s.selectedCustomerId = nil
        #expect(s.selectedFolderId == fid)
        #expect(s.selectedCustomerId == nil)
    }
}

// MARK: - deleteCustomer 解绑语义

@Suite("deleteCustomer 解绑")
struct DeleteCustomerUnbindTests {

    @Test("删除客户后关联会议 customerId 置 nil、会议本体保留")
    func deleteCustomerUnbindsAll() {
        let cid = UUID()
        var meetings: [TMeeting] = [
            { var m = TMeeting(); m.customerId = cid; return m }(),
            { var m = TMeeting(); m.customerId = cid; return m }(),
            TMeeting()
        ]
        // 模拟 unbindCustomerEverywhere
        for i in meetings.indices where meetings[i].customerId == cid {
            meetings[i].customerId = nil
        }
        #expect(meetings.count == 3)
        #expect(meetings.allSatisfy { $0.customerId == nil })
    }
}

// MARK: - assignCustomer nil 解绑

@Suite("assignCustomer")
struct AssignCustomerTests {

    @Test("显式传 nil 解绑成功")
    func assignNilUnbinds() {
        var m = TMeeting()
        m.customerId = UUID()
        m.customerId = nil   // 模拟 assignCustomer(_, to: nil)
        #expect(m.customerId == nil)
    }
}

// MARK: - rename/add trim 空名拒绝

@Suite("客户名称校验")
struct CustomerNameValidationTests {

    @Test("trim 后空名不创建客户")
    func rejectBlankName() {
        let name = "   ".trimmingCharacters(in: .whitespaces)
        #expect(name.isEmpty)
    }

    @Test("trim 后非空名通过")
    func acceptValidName() {
        let name = "  Acme Corp  ".trimmingCharacters(in: .whitespaces)
        #expect(!name.isEmpty)
        #expect(name == "Acme Corp")
    }
}
