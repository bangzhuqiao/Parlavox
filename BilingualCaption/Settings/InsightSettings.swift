// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

// MARK: - 模板模型

struct InsightTemplate: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var body: String

    static let factoryId = UUID(uuidString: "00000000-0000-0000-0000-0000000000F1")!
    static let factoryBody = """
    以下是客户【{客户}】历次会议的总结摘要。请跨会议聚合输出四节：
    **历次关键诉求** / **未解决异议** / **我方承诺** / **下次跟进建议**。
    只输出这四节，中文。

    ---

    {输入}
    """
}

// MARK: - 洞察设置单例

@MainActor
final class InsightSettings: ObservableObject {
    static let shared = InsightSettings()

    @Published var templates: [InsightTemplate] = []  // 恒 ≥ 1
    @Published var activeTemplateId: String = "" {
        didSet { UserDefaults.standard.set(activeTemplateId, forKey: SettingsKey.insightActiveTemplateId.rawValue) }
    }
    @Published var perMeetingCap: Int = 3000 {
        didSet { UserDefaults.standard.set(perMeetingCap, forKey: SettingsKey.insightPerMeetingCap.rawValue) }
    }
    @Published var maxChars: Int = 12000 {
        didSet { UserDefaults.standard.set(maxChars, forKey: SettingsKey.insightMaxChars.rawValue) }
    }
    @Published var numPredict: Int = 1200 {
        didSet { UserDefaults.standard.set(numPredict, forKey: SettingsKey.insightNumPredict.rawValue) }
    }
    @Published var modelOverride: String = "" {
        didSet { UserDefaults.standard.set(modelOverride, forKey: SettingsKey.insightModelOverride.rawValue) }
    }

    var activeTemplate: InsightTemplate {
        templates.first { $0.id.uuidString == activeTemplateId } ?? templates[0]
    }
    var effectiveModel: String? { modelOverride.isEmpty ? nil : modelOverride }

    private let fileURL: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BilingualCaption", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("insightTemplates.json")

        // 读标量参数
        let ud = UserDefaults.standard
        activeTemplateId = ud.string(forKey: SettingsKey.insightActiveTemplateId.rawValue) ?? ""
        if let v = ud.object(forKey: SettingsKey.insightPerMeetingCap.rawValue) as? Int { perMeetingCap = v }
        if let v = ud.object(forKey: SettingsKey.insightMaxChars.rawValue)    as? Int { maxChars = v }
        if let v = ud.object(forKey: SettingsKey.insightNumPredict.rawValue)  as? Int { numPredict = v }
        modelOverride = ud.string(forKey: SettingsKey.insightModelOverride.rawValue) ?? ""

        loadTemplates()
    }

    // MARK: - 读写

    private func loadTemplates() {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                templates = try JSONDecoder().decode([InsightTemplate].self, from: Data(contentsOf: fileURL))
            } catch {
                NSLog("[InsightSettings] load failed: %@", error.localizedDescription)
            }
        }
        if templates.isEmpty {
            templates = [InsightTemplate(id: InsightTemplate.factoryId, name: "默认四节",
                                         body: InsightTemplate.factoryBody)]
            saveTemplates()
        }
    }

    private func saveTemplates() {
        do {
            try JSONEncoder().encode(templates).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("[InsightSettings] saveTemplates failed: %@", error.localizedDescription)
        }
    }

    // MARK: - 模板 CRUD

    @discardableResult
    func addTemplate(name: String) -> InsightTemplate {
        let tpl = InsightTemplate(id: UUID(), name: name, body: activeTemplate.body)  // C2: 底稿为当前选中模板
        templates.append(tpl)
        activeTemplateId = tpl.id.uuidString
        saveTemplates()
        return tpl
    }

    func renameTemplate(_ template: InsightTemplate, to name: String) {
        guard let idx = templates.firstIndex(where: { $0.id == template.id }) else { return }
        templates[idx].name = name
        saveTemplates()
    }

    func updateTemplateBody(_ template: InsightTemplate, body: String) {
        guard let idx = templates.firstIndex(where: { $0.id == template.id }) else { return }
        templates[idx].body = body
        saveTemplates()
    }

    func deleteTemplate(_ template: InsightTemplate) {
        guard templates.count > 1 else { return }  // 恒 ≥ 1
        let wasActive = activeTemplateId == template.id.uuidString
        templates.removeAll { $0.id == template.id }
        if wasActive { activeTemplateId = templates[0].id.uuidString }
        saveTemplates()
    }
}
