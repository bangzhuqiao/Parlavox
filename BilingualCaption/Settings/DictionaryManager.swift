// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

final class DictionaryManager: ObservableObject {
    static let shared = DictionaryManager()

    @Published var customWords: [String] = [] {
        didSet {
            UserDefaults.standard.set(customWords, forKey: SettingsKey.customDictionary.rawValue)
            NotificationCenter.default.post(name: .customDictionaryChanged, object: nil)
        }
    }

    let presetWords: [String] = [
        "OpenShift", "Kubernetes", "VMware", "RedHat", "Ansible",
        "API", "SDK", "LLM", "AI", "ML", "TCO", "ROI", "POC", "SOW", "SLA",
        "MUFG", "Nanjing", "Beijing", "Shanghai", "Guangzhou", "Shenzhen", "Hangzhou",
        "OVE", "ODF", "RHEL", "RHACM", "vSAN", "KPI", "CRM", "ERP",
    ]

    var allWords: [String] { Array(Set(presetWords + customWords)).sorted() }

    private init() {
        customWords = UserDefaults.standard.stringArray(forKey: SettingsKey.customDictionary.rawValue) ?? []
    }

    func addWord(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty && !customWords.contains(trimmed) else { return }
        customWords.append(trimmed)
    }

    func removeWords(at offsets: IndexSet) {
        customWords.remove(atOffsets: offsets)
    }

    func removeWord(_ word: String) {
        customWords.removeAll { $0 == word }
    }
}

extension Notification.Name {
    static let customDictionaryChanged = Notification.Name("customDictionaryChanged")
}
