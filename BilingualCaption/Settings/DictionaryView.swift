// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI

final class DictionaryViewState: ObservableObject {
    @Published var newWord = ""
    @Published var showPresets = false
}

struct DictionaryView: View {
    @ObservedObject var manager = DictionaryManager.shared
    @StateObject private var viewState = DictionaryViewState()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Add word
            HStack {
                TextField("添加专有名词（如：MUFG、OpenShift）", text: $viewState.newWord)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addWord() }
                Button("添加") { addWord() }
                    .disabled(viewState.newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            // Custom words list
            if !manager.customWords.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("自定义词汇（\(manager.customWords.count) 个）")
                        .font(.caption).foregroundColor(.secondary)
                    List {
                        ForEach(manager.customWords, id: \.self) { word in
                            HStack {
                                Text(word)
                                Spacer()
                                Button {
                                    manager.removeWord(word)
                                } label: {
                                    Image(systemName: "minus.circle.fill").foregroundColor(.red)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .onDelete { manager.removeWords(at: $0) }
                    }
                    .frame(height: 120)
                    .listStyle(.bordered)
                }
            }

            // Preset words (collapsible)
            DisclosureGroup("预置专业词汇（\(manager.presetWords.count) 个）",
                            isExpanded: $viewState.showPresets) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 6) {
                    ForEach(manager.presetWords, id: \.self) { word in
                        Text(word)
                            .font(.caption)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor.opacity(0.1)))
                    }
                }
                .padding(.top, 4)
            }

            Text("词典词汇作为语音识别提示词，可提升专有名词识别准确率。")
                .font(.caption2).foregroundColor(.secondary)
        }
    }

    private func addWord() {
        manager.addWord(viewState.newWord)
        viewState.newWord = ""
    }
}
