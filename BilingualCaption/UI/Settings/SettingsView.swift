// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import SwiftUI
import AppKit
import AVFoundation
import Speech

// MARK: - Navigation

final class SettingsNavState: ObservableObject {
    @Published var selected: SettingsSectionItem = .recognition
}

enum SettingsSectionItem: String, CaseIterable, Hashable {
    case recognition = "语音识别"
    case translation = "翻译"
    case insight     = "客户洞察"
    case subtitle    = "悬浮字幕"
    case vad = "语音活动检测"
    case privacy = "隐私与数据"
    case shortcuts = "快捷键"
    case permissions = "权限"
    case dictionary = "词典"
    case meeting = "会议检测"
    case about = "关于"

    var icon: String {
        switch self {
        case .recognition: return "waveform.and.mic"
        case .translation: return "globe"
        case .insight:     return "person.text.rectangle"
        case .subtitle:    return "rectangle.on.rectangle"
        case .vad: return "waveform"
        case .privacy: return "lock.shield"
        case .shortcuts: return "keyboard"
        case .permissions: return "checkmark.shield"
        case .dictionary: return "character.book.closed"
        case .meeting: return "video.circle"
        case .about: return "info.circle"
        }
    }
}

// MARK: - Root

struct SettingsView: View {
    @StateObject private var navState = SettingsNavState()

    var body: some View {
        NavigationSplitView {
            List(SettingsSectionItem.allCases, id: \.self, selection: $navState.selected) { section in
                Label(section.rawValue, systemImage: section.icon).tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            Group {
                switch navState.selected {
                case .recognition: RecognitionSettingsView()
                case .translation: TranslationSettingsView()
                case .insight:     InsightSettingsView()
                case .subtitle:    SubtitleSettingsView()
                case .vad: VADSettingsView()
                case .privacy: PrivacySettingsView()
                case .shortcuts: ShortcutsSettingsView()
                case .permissions: PermissionsSettingsView()
                case .dictionary: DictionaryView()
                case .meeting: MeetingDetectorSettingsView()
                case .about: AboutSettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 720, minHeight: 520)
    }
}

// MARK: - Recognition

final class RecognitionSettingsState: ObservableObject {
    @Published var speakerIdentification: Bool
    @Published var echoCancellation: Bool
    init() {
        // 没设置过时默认开，和 ASREngineManager 的默认值保持一致
        speakerIdentification = UserDefaults.standard.object(forKey: SettingsKey.speakerIdentification.rawValue) as? Bool ?? true
        echoCancellation = UserDefaults.standard.bool(forKey: SettingsKey.echoCancellation.rawValue)
    }
}

struct RecognitionSettingsView: View {
    @StateObject private var state = RecognitionSettingsState()
    // @AppStorage 监听 UserDefaults 变化，点击"设为默认"后视图立即更新
    @AppStorage("whisperModelId") private var selectedModelId: String = ModelAutoUpgrade.bundledModelId

    // 真实 WhisperKit 模型 ID → 显示信息
    struct WhisperModel: Identifiable {
        let id: String          // WhisperKit 模型名（精确匹配仓库）
        let displayName: String
        let size: String
        var isBest: Bool = false
        var memoryNote: String? = nil   // 内存警告（nil = 无需警告）
    }

    private let availableModels: [WhisperModel] = [
        WhisperModel(id: "openai_whisper-small",
                     displayName: "Whisper Small", size: "~220 MB"),
        WhisperModel(id: "openai_whisper-large-v3-v20240930_turbo_632MB",
                     displayName: "Whisper Large-v3-turbo（精简）", size: "~632 MB", isBest: true),
        WhisperModel(id: "openai_whisper-large-v3_turbo",
                     displayName: "Whisper Large-v3-turbo（完整）", size: "~954 MB",
                     memoryNote: "建议 32GB+ 内存（与翻译模型共存约需 8GB）"),
        WhisperModel(id: "openai_whisper-large-v3-v20240930_626MB",
                     displayName: "Whisper Large-v3（精简）", size: "~626 MB"),
        WhisperModel(id: "openai_whisper-large-v3",
                     displayName: "Whisper Large-v3（完整）", size: "~1.5 GB",
                     memoryNote: "建议 32GB+ 内存，16GB 机器可能出现内存压力"),
    ]

    // WhisperKit 实际下载路径：~/Documents/huggingface/models/argmaxinc/whisperkit-coreml/{modelId}/
    static let whisperKitModelBase: URL = {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("huggingface/models/argmaxinc/whisperkit-coreml")
    }()

    private func isCached(_ modelId: String) -> Bool {
        // 1. 先查 UserDefaults 记录（已下载过的，快速返回）
        let saved = UserDefaults.standard.stringArray(forKey: SettingsKey.downloadedWhisperModels.rawValue) ?? []
        if saved.contains(modelId) { return true }

        // 2. 检查实际文件是否存在（Documents/huggingface/models/argmaxinc/whisperkit-coreml/{modelId}/）
        let modelDir = Self.whisperKitModelBase.appendingPathComponent(modelId)
        guard FileManager.default.fileExists(atPath: modelDir.path) else { return false }

        // 3. 确认有关键模型文件（AudioEncoder.mlmodelc 是必须的）
        let hasEncoder = FileManager.default.fileExists(
            atPath: modelDir.appendingPathComponent("AudioEncoder.mlmodelc").path
        )
        if hasEncoder {
            // 记录到 UserDefaults 避免重复扫描
            var list = saved; list.append(modelId)
            UserDefaults.standard.set(list, forKey: SettingsKey.downloadedWhisperModels.rawValue)
        }
        return hasEncoder
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                AppSettingsSection(title: "识别引擎", description: "语音转文字使用双引擎架构") {
                    AppSettingsRow(title: "预览引擎", detail: "SFSpeechRecognizer（系统内置，低延迟）")
                    AppSettingsRow(title: "精确引擎", detail: "WhisperKit（高精度，说完后生效）")
                }

                // ── 下载源（国内用户关键设置）
                AppSettingsSection(title: "模型下载源", description: "国内用户建议选择 hf-mirror.com，无需代理即可下载模型") {
                    MirrorPickerView()
                }

                AppSettingsSection(title: "Whisper 模型", description: "选择精确引擎使用的模型，点击下载后首次录音时自动加载") {
                    ForEach(Array(availableModels.enumerated()), id: \.element.id) { index, model in
                        WhisperModelRow(model: model,
                                        isCached: isCached(model.id),
                                        isActive: selectedModelId == model.id)
                        if index < availableModels.count - 1 { Divider() }
                    }
                }

                AppSettingsSection(title: "识别选项") {
                    AppSettingsToggleRow(title: "识别并标记发言者",
                        description: "关闭后转写仅显示你和其他人",
                        isOn: $state.speakerIdentification)
                    Divider()
                    AppSettingsToggleRow(title: "会议回声消除",
                        description: "消除泄漏到麦克风中的会议音频。使用耳机时请关闭",
                        isOn: $state.echoCancellation)
                }

                AppSettingsSection(title: "说话人分离引擎") {
                    DiarizationBackendPicker()
                }
            }
            .padding()
        }
        .navigationTitle("语音识别")
    }
}

// MARK: - Translation

final class TranslationSettingsState: ObservableObject {
    @Published var testInput  = ""
    @Published var testOutput = ""
    @Published var direction  = "en→zh"
    @Published var isTesting  = false
    @Published var textCleanup: Bool {
        didSet { UserDefaults.standard.set(textCleanup, forKey: SettingsKey.textCleanup.rawValue) }
    }
    init() { textCleanup = UserDefaults.standard.bool(forKey: SettingsKey.textCleanup.rawValue) }

    func runTest() async {
        guard !testInput.isEmpty else { return }
        await MainActor.run { isTesting = true; testOutput = "" }
        let engine = OllamaTranslationEngine()
        if let result = await engine.translate(testInput, direction: direction) {
            await MainActor.run { testOutput = result; isTesting = false }
        } else {
            await MainActor.run { testOutput = "翻译失败，请检查连接配置"; isTesting = false }
        }
    }
}

struct TranslationSettingsView: View {
    @StateObject private var state  = TranslationSettingsState()
    @ObservedObject private var ollama = OllamaSettingsManager.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {

                // ── 1. 端点配置 ──
                AppSettingsSection(title: "本地 Ollama 服务",
                                   description: "支持 Ollama、LM Studio、vLLM 等兼容 OpenAI API 格式的本地服务") {
                    // URL 行
                    VStack(alignment: .leading, spacing: 6) {
                        Text("端点 URL").fontWeight(.medium)
                        HStack {
                            TextField("http://localhost:11434", text: $ollama.endpointURL)
                                .textFieldStyle(.roundedBorder)
                            Button(ollama.isRefreshing ? "检测中…" : "测试连接") {
                                Task { await ollama.testAndRefresh() }
                            }
                            .buttonStyle(.bordered)
                            .disabled(ollama.isRefreshing)
                        }
                        // 状态指示
                        HStack(spacing: 6) {
                            if ollama.isRefreshing {
                                ProgressView().scaleEffect(0.6)
                                Text("连接中…").font(.caption).foregroundColor(.secondary)
                            } else {
                                Circle().fill(statusColor).frame(width: 7, height: 7)
                                Text(ollama.connectionStatus.label)
                                    .font(.caption).foregroundColor(statusColor)
                                if case .error = ollama.connectionStatus {
                                    Button("重试") { Task { await ollama.testAndRefresh() } }
                                        .font(.caption).buttonStyle(.plain).foregroundColor(.accentColor)
                                }
                            }
                        }
                        Text("可指向任何兼容 OpenAI API 的本地服务").font(.caption2).foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)

                    Divider()

                    // API Key
                    VStack(alignment: .leading, spacing: 4) {
                        Text("API Key（可选）").fontWeight(.medium)
                        SecureField("输入 API Key", text: $ollama.apiKey)
                            .textFieldStyle(.roundedBorder)
                        Text("作为 Bearer token。大多数本地 Ollama 无需填写。").font(.caption2).foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                // ── 2. 可用模型 ──
                AppSettingsSection(title: "可用模型") {
                    HStack {
                        Group {
                            if case .connected(let n) = ollama.connectionStatus {
                                Text("\(n) 个模型").font(.caption).foregroundColor(.secondary)
                            } else {
                                Text("连接后自动获取模型列表").font(.caption).foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        Button(action: { Task { await ollama.testAndRefresh() } }) {
                            HStack(spacing: 4) {
                                if ollama.isRefreshing { ProgressView().scaleEffect(0.6) }
                                Text("刷新")
                            }
                        }
                        .buttonStyle(.bordered).controlSize(.small).disabled(ollama.isRefreshing)
                    }

                    if ollama.availableModels.isEmpty {
                        Text("（未连接）").font(.caption).foregroundColor(.secondary).padding(.vertical, 4)
                    } else {
                        ForEach(ollama.availableModels) { model in
                            HStack {
                                Image(systemName: ollama.selectedModel == model.name
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(ollama.selectedModel == model.name ? .accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(model.name)
                                        .fontWeight(ollama.selectedModel == model.name ? .semibold : .regular)
                                    Text(model.displaySize).font(.caption).foregroundColor(.secondary)
                                }
                                Spacer()
                                if ollama.selectedModel == model.name {
                                    Text("已选择").font(.caption2)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Capsule().fill(Color.accentColor))
                                        .foregroundColor(.white)
                                } else {
                                    Button("选择") { ollama.selectedModel = model.name }
                                        .buttonStyle(.bordered).controlSize(.mini)
                                }
                            }
                            .padding(.vertical, 3)
                            if model.id != ollama.availableModels.last?.id { Divider() }
                        }
                    }
                }

                // ── 3. 输出选项 ──
                AppSettingsSection(title: "输出选项") {
                    AppSettingsToggleRow(
                        title: "禁用思考输出",
                        description: "跳过 <think>…</think> 推理令牌，输出更简洁。推荐用于翻译场景（Qwen3 思考模式）。",
                        isOn: $ollama.disableThinking
                    )
                    Divider()
                    AppSettingsToggleRow(
                        title: "启用文本整理",
                        description: "AI 去除嗯、啊、那个、就是等语气词，修正语法和标点。",
                        isOn: $state.textCleanup
                    )
                }

                // ── 4. 翻译测试 ──
                AppSettingsSection(title: "翻译测试", description: "验证当前配置是否正常工作") {
                    Picker("方向", selection: $state.direction) {
                        Text("英文 → 中文").tag("en→zh")
                        Text("中文 → 英文").tag("zh→en")
                    }.pickerStyle(.segmented)

                    Text("原文").font(.caption).foregroundColor(.secondary).padding(.top, 4)
                    TextEditor(text: $state.testInput)
                        .frame(height: 72)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))

                    Button(action: { Task { await state.runTest() } }) {
                        if state.isTesting { Label("翻译中…", systemImage: "arrow.clockwise") }
                        else { Label("测试翻译", systemImage: "play.fill") }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ollama.connectionStatus.isConnected || state.testInput.isEmpty || state.isTesting)

                    if !state.testOutput.isEmpty {
                        Text("翻译结果").font(.caption).foregroundColor(.secondary).padding(.top, 4)
                        Text(state.testOutput)
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                            .textSelection(.enabled)
                    }
                }
            }
            .padding()
        }
        .navigationTitle("翻译")
        .task { await ollama.testAndRefresh() }
    }

    private var statusColor: Color {
        switch ollama.connectionStatus {
        case .connected:  return .green
        case .error:      return .red
        case .connecting: return .orange
        default:          return .secondary
        }
    }
}

// MARK: - VAD

final class VADSettingsState: ObservableObject {
    @Published var vadEnabled = true
    @Published var vadThreshold: Double
    @Published var minSpeechMs: Double
    @Published var silenceMs: Double
    @Published var maxSpeechSec: Double
    @Published var speechPaddingMs: Double
    @Published var confidenceFilter: Double

    init() {
        vadThreshold    = UD.d("vadThreshold")    ?? 0.5
        minSpeechMs     = UD.d("minSpeechMs")     ?? 250
        silenceMs       = UD.d("silenceMs")       ?? 800
        maxSpeechSec    = UD.d("maxSpeechSec")    ?? 30
        speechPaddingMs = UD.d("speechPaddingMs") ?? 100
        confidenceFilter = UD.d("confidenceFilter") ?? 0.65
    }

    func save() {
        UserDefaults.standard.set(vadThreshold, forKey: SettingsKey.vadThreshold.rawValue)
        UserDefaults.standard.set(minSpeechMs, forKey: SettingsKey.minSpeechMs.rawValue)
        UserDefaults.standard.set(silenceMs, forKey: SettingsKey.silenceMs.rawValue)
        UserDefaults.standard.set(maxSpeechSec, forKey: SettingsKey.maxSpeechSec.rawValue)
        UserDefaults.standard.set(speechPaddingMs, forKey: SettingsKey.speechPaddingMs.rawValue)
        UserDefaults.standard.set(confidenceFilter, forKey: SettingsKey.confidenceFilter.rawValue)
    }
}

private enum UD {
    static func d(_ key: String) -> Double? {
        let v = UserDefaults.standard.double(forKey: key)
        return v == 0 ? nil : v
    }
}

struct VADSettingsView: View {
    @StateObject private var s = VADSettingsState()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                AppSettingsSection(title: "语音活动检测", description: "配置 VAD 如何检测并切分语音") {
                    AppSettingsToggleRow(title: "听写使用 VAD", description: "为听写功能启用语音活动检测", isOn: $s.vadEnabled)
                    Divider()
                    AppSettingsToggleRow(title: "会议录音使用 VAD", description: "为会议录音启用语音活动检测", isOn: $s.vadEnabled)
                }

                AppSettingsSection(title: "精细参数") {
                    VADParamRow(label: "VAD 阈值", description: "语音检测置信度（0.3-0.7）",
                                value: $s.vadThreshold, in: 0.3...0.7, step: 0.05, fmt: "%.2f")
                    Divider()
                    VADParamRow(label: "最小语音时长 (ms)", description: "短于此时长的语音被忽略",
                                value: $s.minSpeechMs, in: 100...500, step: 50, fmt: "%.0f")
                    Divider()
                    VADParamRow(label: "最小静音时长 (ms)", description: "此静音后触发句末识别",
                                value: $s.silenceMs, in: 300...2000, step: 100, fmt: "%.0f")
                    Divider()
                    VADParamRow(label: "最大语音时长 (s)", description: "超过此时长强制切分",
                                value: $s.maxSpeechSec, in: 10...60, step: 5, fmt: "%.0f")
                    Divider()
                    VADParamRow(label: "语音填充 (ms)", description: "语音段前后填充的静音",
                                value: $s.speechPaddingMs, in: 0...300, step: 50, fmt: "%.0f")
                    Divider()
                    VADParamRow(label: "置信度过滤", description: "低于此值的识别结果不显示",
                                value: $s.confidenceFilter, in: 0.4...0.9, step: 0.05, fmt: "%.0f%%", scale: 100)
                }

                Button("保存设置") { s.save() }.buttonStyle(.borderedProminent).padding(.leading)
            }
            .padding()
        }
        .navigationTitle("语音活动检测")
    }
}

struct VADParamRow: View {
    let label: String; let description: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double; let fmt: String; var scale: Double = 1.0

    init(label: String, description: String, value: Binding<Double>,
         in range: ClosedRange<Double>, step: Double, fmt: String, scale: Double = 1.0) {
        self.label = label; self.description = description; _value = value
        self.range = range; self.step = step; self.fmt = fmt; self.scale = scale
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).fontWeight(.medium)
                    Text(description).font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Text(String(format: fmt, value * scale))
                    .font(.system(.body, design: .monospaced)).foregroundColor(.accentColor)
                    .frame(width: 64, alignment: .trailing)
            }
            Slider(value: $value, in: range, step: step)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Privacy

final class PrivacySettingsState: ObservableObject {
    @Published var audioRetentionDays: Int
    @Published var dataRetention: Bool
    @Published var storageUsedMB: Double = 0

    private var appDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BilingualCaption")
    }

    init() {
        let days = UserDefaults.standard.integer(forKey: SettingsKey.audioRetentionDays.rawValue)
        audioRetentionDays = days == 0 ? 30 : days
        dataRetention = UserDefaults.standard.bool(forKey: SettingsKey.dataRetention.rawValue)
        calcStorage()
    }

    func calcStorage() {
        var total: Double = 0
        if let e = FileManager.default.enumerator(at: appDir, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let u as URL in e {
                total += Double((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        storageUsedMB = total / 1024 / 1024
    }

    func clearAudio() {
        let sessions = appDir.appendingPathComponent("sessions")
        try? FileManager.default.removeItem(at: sessions)
        try? FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        calcStorage()
    }

    var appDataPath: String { appDir.path }
}

struct PrivacySettingsView: View {
    @StateObject private var state = PrivacySettingsState()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                AppSettingsSection(title: "音频保留", description: "在本地存储录音音频以便重新转录") {
                    HStack {
                        Text("音频保留期限")
                        Spacer()
                        Picker("", selection: $state.audioRetentionDays) {
                            Text("7 天").tag(7)
                            Text("30 天").tag(30)
                            Text("90 天").tag(90)
                            Text("永久").tag(0)
                        }.pickerStyle(.menu).frame(width: 100)
                            .onChange(of: state.audioRetentionDays) { _, v in
                                UserDefaults.standard.set(v, forKey: SettingsKey.audioRetentionDays.rawValue)
                            }
                    }
                    Divider()
                    HStack {
                        VStack(alignment: .leading) {
                            Text("存储用量")
                            Text(String(format: "%.1f MB", state.storageUsedMB))
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("清除所有音频") { state.clearAudio() }
                            .buttonStyle(.bordered).controlSize(.small).foregroundColor(.red)
                    }
                }

                AppSettingsSection(title: "数据管理") {
                    AppSettingsToggleRow(title: "数据保留",
                        description: "将转录和音频本地保存到历史记录中",
                        isOn: $state.dataRetention)
                    Divider()
                    HStack {
                        VStack(alignment: .leading) {
                            Text("应用数据路径")
                            Text(state.appDataPath).font(.caption).foregroundColor(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("打开") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: state.appDataPath))
                        }.buttonStyle(.bordered).controlSize(.small)
                    }
                    Divider()
                    HStack {
                        VStack(alignment: .leading) {
                            Text("重置应用数据").foregroundColor(.red)
                            Text("永久删除所有本地转录、音频、设置").font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("重置") {
                            let a = NSAlert()
                            a.messageText = "确认重置？"
                            a.informativeText = "这将删除所有本地数据，且无法恢复。"
                            a.addButton(withTitle: "重置").bezelColor = .red
                            a.addButton(withTitle: "取消")
                            if a.runModal() == .alertFirstButtonReturn {
                                try? FileManager.default.removeItem(atPath: state.appDataPath)
                            }
                        }.buttonStyle(.bordered).controlSize(.small).foregroundColor(.red)
                    }
                }
            }
            .padding()
        }
        .navigationTitle("隐私与数据")
    }
}

// MARK: - Shortcuts

struct ShortcutsSettingsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                AppSettingsSection(title: "全局快捷键", description: "在任意应用中均可使用") {
                    ShortcutRow(keys: "⌘ ⇧ Space", action: "开始/停止听写", detail: "说完后自动粘贴到光标")
                    Divider()
                    ShortcutRow(keys: "⌘ ⇧ T", action: "听写 + 翻译", detail: "说中文，英文粘贴到光标")
                }
                AppSettingsSection(title: "应用内快捷键") {
                    ShortcutRow(keys: "⌘ R", action: "开始录制", detail: "")
                    Divider()
                    ShortcutRow(keys: "⌘ .", action: "停止录制", detail: "")
                }
                AppSettingsSection(title: "会议库") {
                    ShortcutRow(keys: "Delete", action: "移入垃圾箱", detail: "选中会议后按下")
                    Divider()
                    ShortcutRow(keys: "Return", action: "重命名", detail: "选中会议/文件夹后按下")
                    Divider()
                    ShortcutRow(keys: "Esc", action: "取消重命名", detail: "")
                }
                Text("要更改快捷键，请前往系统设置 → 键盘 → 键盘快捷键")
                    .font(.caption).foregroundColor(.secondary).padding(.leading)
            }
            .padding()
        }
        .navigationTitle("快捷键")
    }
}

struct ShortcutRow: View {
    let keys: String; let action: String; let detail: String
    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(action)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundColor(.secondary) }
            }
            Spacer()
            Text(keys).font(.system(.body, design: .monospaced))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15)))
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Permissions

final class PermissionsState: ObservableObject {
    @Published var microphoneOK = false
    @Published var accessibilityOK = false
    @Published var speechOK = false

    func refresh() {
        microphoneOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        accessibilityOK = AXIsProcessTrusted()
        speechOK = SFSpeechRecognizer.authorizationStatus() == .authorized
    }
    func requestMic() { AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in DispatchQueue.main.async { self?.refresh() } } }
    func requestSpeech() { SFSpeechRecognizer.requestAuthorization { [weak self] _ in DispatchQueue.main.async { self?.refresh() } } }
    func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeRetainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(opts)
    }
}

struct PermissionsSettingsView: View {
    @StateObject private var state = PermissionsState()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                AppSettingsSection(title: "权限", description: "测试和管理正常运行所需的系统权限") {
                    PermissionRow(title: "麦克风", detail: "录制您的声音用于听写和转录",
                                 isGranted: state.microphoneOK) { state.requestMic() }
                    Divider()
                    PermissionRow(title: "辅助功能", detail: "转录后自动粘贴到光标位置需要此权限",
                                 isGranted: state.accessibilityOK) { state.requestAccessibility() }
                    Divider()
                    PermissionRow(title: "语音识别", detail: "实时语音转文字（系统 API）",
                                 isGranted: state.speechOK) { state.requestSpeech() }
                }

                AppSettingsSection(title: "问题排查") {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("重置辅助功能权限")
                            Text("通过在系统设置中移除并重新添加来解决问题")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("排查问题") {
                            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(u)
                            }
                        }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            .padding()
        }
        .navigationTitle("权限")
        .onAppear { state.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.refresh()
        }
    }
}

struct PermissionRow: View {
    let title: String; let detail: String; let isGranted: Bool; let onRequest: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isGranted ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundColor(isGranted ? .green : .red).font(.title3)
            VStack(alignment: .leading) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            if !isGranted {
                Button("授权") { onRequest() }.buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - About

struct AboutSettingsView: View {
    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "mic.circle.fill").font(.system(size: 64)).foregroundColor(.accentColor)
            Text("Parlavox").font(.title.bold())
            Text("Parlavox").font(.title3).foregroundColor(.secondary)
            Text("版本 0.5.0").font(.body).foregroundColor(.secondary)
            Divider().padding(.horizontal, 60)
            VStack(spacing: 6) {
                Text("技术栈").font(.caption.bold()).foregroundColor(.secondary)
                Text("Swift · SwiftUI · WhisperKit · SherpaOnnx · Ollama · pyannote").font(.caption).foregroundColor(.secondary)
            }
            VStack(spacing: 4) {
                Text("开源署名").font(.caption.bold()).foregroundColor(.secondary)
                // FunASR License v1.1：商用须署名
                Text("SenseVoice 语音识别模型由 Alibaba / FunAudioLLM 提供\n（FunASR License v1.1，可商用）")
                    .font(.caption2).foregroundColor(.secondary).multilineTextAlignment(.center)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .navigationTitle("关于")
    }
}

// MARK: - Floating Subtitle Settings

struct SubtitleSettingsView: View {
    @ObservedObject private var settings = SettingsManager.shared

    private let fontOptions: [(name: String, label: String)] = [
        ("",             "系统默认"),
        ("PingFang SC",  "苹方"),
        ("Songti SC",    "宋体"),
        ("Kaiti SC",     "楷体"),
        ("Menlo",        "等宽 Menlo"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                AppSettingsSection(title: "外观",
                    description: "调整浮动字幕的字号、行数与字体。重启应用前实时生效。") {
                    HStack {
                        Text("透明度").frame(width: 72, alignment: .trailing)
                        Slider(value: $settings.panelOpacity, in: 0.3...1.0, step: 0.05)
                        Text(String(format: "%.0f%%", settings.panelOpacity * 100))
                            .frame(width: 36).monospacedDigit()
                    }
                    HStack {
                        Text("字号").frame(width: 72, alignment: .trailing)
                        Slider(value: $settings.subtitleFontSize, in: 13...32, step: 1)
                        Text("\(Int(settings.subtitleFontSize)) pt").frame(width: 36).monospacedDigit()
                    }
                    HStack {
                        Text("显示行数").frame(width: 72, alignment: .trailing)
                        Stepper("\(Int(settings.subtitleRowCount)) 行 final",
                                value: $settings.subtitleRowCount, in: 1...5, step: 1)
                    }
                    HStack {
                        Text("字体").frame(width: 72, alignment: .trailing)
                        Picker("", selection: $settings.subtitleFontName) {
                            ForEach(fontOptions, id: \.name) { opt in
                                Text(opt.label).tag(opt.name)
                            }
                        }
                        .frame(width: 160).labelsHidden()
                    }
                }

                AppSettingsSection(title: "交互",
                    description: "锁定后不可拖动缩放；鼠标穿透开启后须回此处关闭。") {
                    Toggle("锁定位置", isOn: $settings.subtitleLocked)
                        .help("锁定后悬浮字幕不可拖动和调整大小")
                    Toggle("鼠标穿透", isOn: $settings.subtitleClickThrough)
                        .help("点击穿透到下层应用；开启后面板不响应鼠标，须回此处关闭")
                }
            }
            .padding(20)
        }
        .navigationTitle("悬浮字幕")
    }
}

// MARK: - Customer Insight Settings

final class InsightSettingsViewState: ObservableObject {
    @Published var editingTemplateId: String = ""
    @Published var showRenamePopover = false
    @Published var renameText = ""
}

struct InsightSettingsView: View {
    @ObservedObject private var settings = InsightSettings.shared
    @ObservedObject private var ollama = OllamaSettingsManager.shared
    @StateObject private var viewState = InsightSettingsViewState()

    private var editingTemplate: InsightTemplate {
        settings.templates.first { $0.id.uuidString == viewState.editingTemplateId }
            ?? settings.activeTemplate
    }
    private var isFactory: Bool { editingTemplate.id == InsightTemplate.factoryId }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 提示词模板库
                AppSettingsSection(title: "提示词模板",
                    description: "生成客户洞察用的聚合指令。{客户} 会被替换为客户名，{输入} 会被替换为会议总结输入（不含则自动追加）。可建多套预设，在客户页生成时下拉切换。") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Picker("编辑模板", selection: $viewState.editingTemplateId) {
                                ForEach(settings.templates) { tpl in
                                    Text(tpl.name).tag(tpl.id.uuidString)
                                }
                            }
                            .frame(width: 160)
                            Button("新建") {
                                let tpl = settings.addTemplate(name: "新模板")
                                viewState.editingTemplateId = tpl.id.uuidString
                            }
                            Button("重命名") {
                                viewState.renameText = editingTemplate.name
                                viewState.showRenamePopover = true
                            }
                            .popover(isPresented: $viewState.showRenamePopover) {
                                HStack(spacing: 8) {
                                    TextField("模板名称", text: $viewState.renameText)
                                        .frame(width: 150).textFieldStyle(.roundedBorder)
                                        .onSubmit {
                                            settings.renameTemplate(editingTemplate, to: viewState.renameText)
                                            viewState.showRenamePopover = false
                                        }
                                    Button("确定") {
                                        settings.renameTemplate(editingTemplate, to: viewState.renameText)
                                        viewState.showRenamePopover = false
                                    }
                                }.padding(12)
                            }
                            Button("删除", role: .destructive) {
                                settings.deleteTemplate(editingTemplate)
                                viewState.editingTemplateId = settings.activeTemplate.id.uuidString
                            }
                            .disabled(settings.templates.count <= 1)
                            if isFactory {
                                Button("恢复出厂内容") {
                                    settings.updateTemplateBody(editingTemplate, body: InsightTemplate.factoryBody)
                                }
                                .foregroundColor(.secondary).font(.caption)
                            }
                        }
                        TextEditor(text: Binding(
                            get: { editingTemplate.body },
                            set: { settings.updateTemplateBody(editingTemplate, body: $0) }
                        ))
                        .font(.body).scrollContentBackground(.hidden)
                        .frame(minHeight: 100)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
                    }
                }

                // 输入预算
                AppSettingsSection(title: "输入预算",
                    description: "历次总结按时间倒序装入，超预算从最旧会议开始丢弃（保最新）。") {
                    HStack {
                        Text("单场上限").frame(width: 80, alignment: .trailing)
                        Stepper("\(settings.perMeetingCap) 字", value: $settings.perMeetingCap,
                                in: 1000...6000, step: 500)
                    }
                    HStack {
                        Text("总计上限").frame(width: 80, alignment: .trailing)
                        Stepper("\(settings.maxChars) 字", value: $settings.maxChars,
                                in: 4000...24000, step: 1000)
                    }
                }

                // 生成参数
                AppSettingsSection(title: "生成参数",
                    description: "修改参数后到客户页点「刷新」生效；切换模板会自动提示「建议刷新」。") {
                    HStack {
                        Text("输出长度").frame(width: 80, alignment: .trailing)
                        Stepper("\(settings.numPredict) token", value: $settings.numPredict,
                                in: 400...4000, step: 200)
                    }
                    HStack {
                        Text("专用模型").frame(width: 80, alignment: .trailing)
                        Picker("", selection: $settings.modelOverride) {
                            Text("跟随全局翻译模型").tag("")
                            ForEach(ollama.availableModels) { m in
                                Text(m.name).tag(m.name)
                            }
                        }
                        .frame(width: 200).labelsHidden()
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("客户洞察")
        .onAppear {
            if viewState.editingTemplateId.isEmpty {
                viewState.editingTemplateId = settings.activeTemplate.id.uuidString
            }
        }
    }
}

// MARK: - Shared Components

struct AppSettingsSection<Content: View>: View {
    let title: String; var description: String = ""
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if !description.isEmpty {
                    Text(description).font(.caption).foregroundColor(.secondary)
                }
            }
            VStack(spacing: 0) { content() }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.06)))
        }
    }
}

struct AppSettingsRow: View {
    let title: String; let detail: String
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(detail).foregroundColor(.secondary).font(.caption)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Whisper 模型下载行

final class WhisperModelRowState: ObservableObject {
    @Published var isDownloading = false
    @Published var progress: Double = 0
    @Published var error: String? = nil
    @Published var isCachedLocal: Bool

    init(isCached: Bool) { isCachedLocal = isCached }
}

struct WhisperModelRow: View {
    let model: RecognitionSettingsView.WhisperModel
    let isCached: Bool
    let isActive: Bool
    @StateObject private var rowState: WhisperModelRowState

    init(model: RecognitionSettingsView.WhisperModel, isCached: Bool, isActive: Bool) {
        self.model = model
        self.isCached = isCached
        self.isActive = isActive
        _rowState = StateObject(wrappedValue: WhisperModelRowState(isCached: isCached))
    }

    var body: some View {
        HStack(spacing: 10) {
            // 状态圆点
            Circle()
                .fill(isActive ? Color.green : (rowState.isCachedLocal ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.3)))
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.displayName).fontWeight(isActive ? .semibold : .regular)
                    if model.isBest {
                        Text("推荐").font(.caption2)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                            .foregroundColor(.accentColor)
                    }
                    if isActive {
                        Text("已激活").font(.caption2)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.green))
                            .foregroundColor(.white)
                    }
                }
                HStack(spacing: 4) {
                    Text(model.size).font(.caption2).foregroundColor(.secondary)
                    if let note = model.memoryNote {
                        Text("· \(note)").font(.caption2).foregroundStyle(.orange)
                    }
                }
                if let err = rowState.error {
                    Text("⚠️ \(err)").font(.caption2).foregroundColor(.red)
                } else if rowState.isDownloading {
                    HStack(spacing: 6) {
                        ProgressView(value: rowState.progress).frame(width: 100)
                        Text("\(Int(rowState.progress * 100))%").font(.caption2.monospaced()).foregroundColor(.secondary)
                    }
                } else if rowState.isCachedLocal {
                    Text("已下载，录音时自动加载").font(.caption2).foregroundColor(.secondary)
                }
            }

            Spacer()

            // 操作按钮
            if rowState.isDownloading {
                ProgressView().scaleEffect(0.7)
            } else if !rowState.isCachedLocal {
                Button("下载") {
                    downloadModel()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else if !isActive {
                Button("设为默认") {
                    UserDefaults.standard.set(model.id, forKey: SettingsKey.whisperModelId.rawValue)
                    // 立即热加载，不等下次录音
                    NotificationCenter.default.post(name: .whisperModelUpgraded, object: nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private func downloadModel() {
        rowState.isDownloading = true
        rowState.error = nil
        rowState.progress = 0

        Task {
            // 进度动画（估算）
            let progressTask = Task {
                let start = Date()
                let estimatedSec = 180.0  // 3分钟估算
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    let elapsed = Date().timeIntervalSince(start)
                    await MainActor.run {
                        rowState.progress = min(0.9, elapsed / estimatedSec)
                    }
                }
            }

            // 实际下载：用 WhisperKitEngine 触发下载
            let engine = WhisperKitEngine(
                modelName: model.id,
                language: "auto", channel: .local
            )
            do {
                try await engine.start()
                await engine.stop()
                progressTask.cancel()
                await MainActor.run {
                    rowState.progress = 1.0
                    rowState.isCachedLocal = true
                    rowState.isDownloading = false
                    // 自动设为默认 + 立即热加载（正在录音会即刻接管，不用等下次录音）
                    UserDefaults.standard.set(model.id, forKey: SettingsKey.whisperModelId.rawValue)
                    NotificationCenter.default.post(name: .whisperModelUpgraded, object: nil)
                }
            } catch {
                progressTask.cancel()
                await MainActor.run {
                    rowState.isDownloading = false
                    rowState.error = error.localizedDescription
                }
            }
        }
    }
}

struct AppSettingsToggleRow: View {
    let title: String; let description: String; @Binding var isOn: Bool
    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(description).font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Toggle("", isOn: $isOn).labelsHidden()
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 下载源选择

final class MirrorPickerState: ObservableObject {
    @Published var selectedURL: String {
        didSet { DownloadMirrorManager.shared.selectedURL = selectedURL }
    }
    init() { selectedURL = DownloadMirrorManager.shared.selectedURL }
}

struct MirrorPickerView: View {
    @StateObject private var state = MirrorPickerState()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(DownloadMirrorManager.available) { mirror in
                HStack(spacing: 10) {
                    Button(action: {
                        state.selectedURL = mirror.id
                    }) {
                        Image(systemName: state.selectedURL == mirror.id
                              ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(state.selectedURL == mirror.id ? .accentColor : .secondary)
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(mirror.name).fontWeight(state.selectedURL == mirror.id ? .semibold : .regular)
                        Text(mirror.description).font(.caption).foregroundColor(.secondary)
                    }

                    Spacer()

                    if state.selectedURL == mirror.id {
                        Text("当前").font(.caption2)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                            .foregroundColor(.accentColor)
                    }
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
                .onTapGesture { state.selectedURL = mirror.id }
            }
        }
    }
}

// MARK: - 说话人分离后端选择

struct DiarizationBackendPicker: View {
    @AppStorage("diarizationBackend") private var backend: String = "speakerkit"
    @ObservedObject private var pyannote = PyannoteService.shared
    @ObservedObject private var speakerKit = SpeakerKitService.shared

    private struct Backend {
        let id: String
        let name: String
        let detail: String
        let recommended: Bool
    }
    private let backends: [Backend] = [
        Backend(id: "speakerkit", name: "SpeakerKit（CoreML 原生）",
                detail: "纯 Swift，运行在 Apple ANE，无需 Python，内存 ~200MB",
                recommended: true),
        Backend(id: "pyannote",   name: "pyannote（Python 进程）",
                detail: "需要系统 Python + pyannote 包，内存 1.5-3GB",
                recommended: false),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(backends, id: \.id) { b in
                let isActive = backend == b.id
                HStack(spacing: 10) {
                    Circle()
                        .fill(isActive ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: 8, height: 8)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(b.name).fontWeight(isActive ? .semibold : .regular)
                            if b.recommended {
                                Text("推荐").font(.caption2)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                                    .foregroundColor(.accentColor)
                            }
                        }
                        Text(b.detail).font(.caption2).foregroundColor(.secondary)

                        // 状态：只在当前激活的后端显示实时状态
                        if isActive {
                            if b.id == "pyannote" {
                                PyannoteStatusView(service: pyannote)
                            } else {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(speakerKit.isReady ? Color.green : Color.orange)
                                        .frame(width: 5, height: 5)
                                    Text(speakerKit.statusMessage).font(.caption2).foregroundColor(.secondary)
                                }
                            }
                        } else {
                            Text("未启动（选择后激活）")
                                .font(.caption2).foregroundColor(Color.secondary.opacity(0.6))
                        }
                    }
                    Spacer()
                    if isActive {
                        Image(systemName: "checkmark").foregroundColor(.accentColor).font(.caption)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    backend = b.id
                    if b.id == "speakerkit" {
                        SpeakerKitService.shared.prepare()
                        PyannoteService.shared.stop()
                    } else {
                        PyannoteService.shared.start()
                        SpeakerKitService.shared.stop()
                    }
                }
                if b.id != backends.last?.id { Divider() }
            }

            HStack(spacing: 6) {
                Image(systemName: "info.circle").foregroundStyle(.secondary).font(.caption2)
                Text("两种引擎均使用 pyannote 算法核心。SpeakerKit 在 Apple ANE 运行，速度快无依赖；pyannote Python 版精度略高但需要额外环境。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.top, 4)
        }
    }
}

// pyannote 状态视图：根据不同错误类型显示对应的操作指引
struct PyannoteStatusView: View {
    @ObservedObject var service: PyannoteService

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch service.setupState {
            case .notStarted, .loading:
                HStack(spacing: 4) {
                    ProgressView().scaleEffect(0.5).frame(width: 10, height: 10)
                    Text(service.statusMessage).font(.caption2).foregroundColor(.secondary)
                }

            case .ready:
                HStack(spacing: 4) {
                    Circle().fill(Color.green).frame(width: 5, height: 5)
                    Text("pyannote ✅ 就绪").font(.caption2).foregroundColor(.secondary)
                }

            case .needsInstall:
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption2)
                        Text("pyannote.audio 未安装").font(.caption2).foregroundColor(.orange)
                    }
                    Text("在终端运行以下命令安装：").font(.caption2).foregroundColor(.secondary)
                    HStack(spacing: 6) {
                        Text("pip install pyannote.audio")
                            .font(.caption2.monospaced())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.1)))
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("pip install pyannote.audio", forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc").font(.caption2)
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("复制安装命令")
                    }
                    Text("安装后点击\"重试\"").font(.caption2).foregroundColor(.secondary)
                    Button("重试") { PyannoteService.shared.stop(); PyannoteService.shared.start() }
                        .font(.caption2).buttonStyle(.bordered).controlSize(.mini)
                }

            case .needsToken:
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Image(systemName: "key.fill").foregroundStyle(.orange).font(.caption2)
                        Text("需要 HuggingFace Token").font(.caption2).foregroundColor(.orange)
                    }
                    Text("pyannote 模型需要 HF 账号授权：").font(.caption2).foregroundColor(.secondary)
                    Text("1. 访问 huggingface.co/pyannote 接受协议").font(.caption2).foregroundColor(.secondary)
                    Text("2. 在设置页\"下载镜像\"中配置 HF Token").font(.caption2).foregroundColor(.secondary)
                    Button("重试") { PyannoteService.shared.stop(); PyannoteService.shared.start() }
                        .font(.caption2).buttonStyle(.bordered).controlSize(.mini)
                }

            case .error(let msg):
                HStack(spacing: 4) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red).font(.caption2)
                    Text(msg).font(.caption2).foregroundColor(.secondary).lineLimit(2)
                }
                Button("重试") { PyannoteService.shared.stop(); PyannoteService.shared.start() }
                    .font(.caption2).buttonStyle(.bordered).controlSize(.mini)
            }
        }
    }
}
