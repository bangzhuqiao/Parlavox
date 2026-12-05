// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

// MARK: - 客户洞察

struct CustomerInsight: Codable, Equatable {
    var signature: String     // 生成时的输入签名
    var content: String       // 洞察正文
    var generatedAt: Date
}

// MARK: - 客户实体

struct Customer: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var aliases: [String]   // P2-7 聚合匹配用，本轮无编辑 UI
    var hotwords: [String]  // P2-8 热词挂载用，本轮无编辑 UI
    var notes: String       // 备注，本轮无编辑 UI
    let createdAt: Date

    init(id: UUID = UUID(), name: String, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.aliases = []
        self.hotwords = []
        self.notes = ""
        self.createdAt = createdAt
    }

    // 自定义解码：aliases/hotwords/notes 是后加字段，旧数据用 decodeIfPresent 兜底
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id        = try c.decode(UUID.self, forKey: .id)
        name      = try c.decode(String.self, forKey: .name)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        aliases   = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        hotwords  = try c.decodeIfPresent([String].self, forKey: .hotwords) ?? []
        notes     = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }

    static func == (lhs: Customer, rhs: Customer) -> Bool { lhs.id == rhs.id }
}

// MARK: - CustomerLibrary 单例

@MainActor
final class CustomerLibrary: ObservableObject {
    static let shared = CustomerLibrary()

    @Published var customers: [Customer] = []
    @Published private(set) var insights: [UUID: CustomerInsight] = [:]

    private let fileURL: URL
    private let insightsFileURL: URL

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = appSupport.appendingPathComponent("BilingualCaption", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("customers.json")
        insightsFileURL = dir.appendingPathComponent("customerInsights.json")
        load()
        loadInsights()
    }

    // MARK: - 读盘

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            customers = try JSONDecoder().decode([Customer].self, from: data)
        } catch {
            NSLog("[CustomerLibrary] load failed: %@", error.localizedDescription)
            customers = []
        }
    }

    // MARK: - 洞察读写

    private func loadInsights() {
        guard FileManager.default.fileExists(atPath: insightsFileURL.path) else { return }
        do {
            let data = try Data(contentsOf: insightsFileURL)
            insights = try JSONDecoder().decode([UUID: CustomerInsight].self, from: data)
        } catch {
            NSLog("[CustomerLibrary] loadInsights failed: %@", error.localizedDescription)
        }
    }

    func saveInsight(_ insight: CustomerInsight, for customerId: UUID) {
        insights[customerId] = insight
        do {
            let data = try JSONEncoder().encode(insights)
            try data.write(to: insightsFileURL, options: .atomic)
        } catch {
            NSLog("[CustomerLibrary] saveInsight failed: %@", error.localizedDescription)
        }
    }

    // MARK: - 写盘

    private func save() {
        do {
            let data = try JSONEncoder().encode(customers)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("[CustomerLibrary] save failed: %@", error.localizedDescription)
        }
    }

    // MARK: - CRUD

    @discardableResult
    func addCustomer(name: String) -> Customer? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let customer = Customer(name: trimmed)
        customers.append(customer)
        save()
        return customer
    }

    func renameCustomer(_ customer: Customer, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let idx = customers.firstIndex(where: { $0.id == customer.id }) else { return }
        customers[idx].name = trimmed
        save()
    }

    func updateHotwords(_ customer: Customer, to words: [String]) {
        guard let idx = customers.firstIndex(where: { $0.id == customer.id }) else { return }
        customers[idx].hotwords = words
        save()
    }

    func deleteCustomer(_ customer: Customer) {
        MeetingLibrary.shared.unbindCustomerEverywhere(customer.id)
        customers.removeAll { $0.id == customer.id }
        insights.removeValue(forKey: customer.id)
        save()
    }
}
