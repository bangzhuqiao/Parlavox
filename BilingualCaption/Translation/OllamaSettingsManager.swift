// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

@MainActor
final class OllamaSettingsManager: ObservableObject {
    static let shared = OllamaSettingsManager()

    @Published var endpointURL: String {
        didSet { UserDefaults.standard.set(endpointURL, forKey: SettingsKey.ollamaEndpointURL.rawValue) }
    }
    @Published var apiKey: String {
        didSet { UserDefaults.standard.set(apiKey, forKey: SettingsKey.ollamaApiKey.rawValue) }
    }
    @Published var selectedModel: String {
        didSet { UserDefaults.standard.set(selectedModel, forKey: SettingsKey.ollamaSelectedModel.rawValue) }
    }
    @Published var disableThinking: Bool {
        didSet { UserDefaults.standard.set(disableThinking, forKey: SettingsKey.ollamaDisableThinking.rawValue) }
    }
    @Published var availableModels: [OllamaModel] = []
    @Published var connectionStatus: ConnectionStatus = .unknown
    @Published var isRefreshing = false

    struct OllamaModel: Identifiable, Codable {
        var id: String { name }
        let name: String
        let size: Int64

        var displaySize: String {
            let gb = Double(size) / 1_073_741_824
            if gb >= 1 { return String(format: "%.1f GB", gb) }
            let mb = Double(size) / 1_048_576
            return String(format: "%.0f MB", mb)
        }
    }

    enum ConnectionStatus: Equatable {
        case unknown
        case connecting
        case connected(modelCount: Int)
        case error(String)

        var isConnected: Bool {
            if case .connected = self { return true }
            return false
        }

        var label: String {
            switch self {
            case .unknown:               return "未检测"
            case .connecting:            return "连接中…"
            case .connected(let n):      return "已连接（\(n) 个模型）"
            case .error(let msg):        return msg
            }
        }
    }

    private init() {
        endpointURL   = UserDefaults.standard.string(forKey: SettingsKey.ollamaEndpointURL.rawValue)   ?? "http://localhost:11434"
        apiKey        = UserDefaults.standard.string(forKey: SettingsKey.ollamaApiKey.rawValue)         ?? ""
        // 默认 4B：逐句短翻译不需要 9B 能力，4B 速度快一倍且 16GB 内存友好
        // 32GB+ 用户可在设置页切换到 9B 获得更高质量
        selectedModel = UserDefaults.standard.string(forKey: SettingsKey.ollamaSelectedModel.rawValue) ?? "qwen3:4b"
        disableThinking = UserDefaults.standard.bool(forKey: SettingsKey.ollamaDisableThinking.rawValue)
    }

    var chatEndpoint: String { "\(endpointURL)/api/chat" }
    var tagsEndpoint: String { "\(endpointURL)/api/tags" }

    func testAndRefresh() async {
        isRefreshing = true
        connectionStatus = .connecting

        guard let url = URL(string: tagsEndpoint) else {
            connectionStatus = .error("无效的 URL 格式")
            isRefreshing = false
            return
        }

        var req = URLRequest(url: url, timeoutInterval: 5)
        if !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let modelList = json["models"] as? [[String: Any]] else {
                connectionStatus = .error("响应格式错误")
                isRefreshing = false
                return
            }

            let parsed = modelList.compactMap { m -> OllamaModel? in
                guard let name = m["name"] as? String else { return nil }
                let size = m["size"] as? Int64 ?? 0
                return OllamaModel(name: name, size: size)
            }.sorted { $0.name < $1.name }

            availableModels = parsed
            connectionStatus = .connected(modelCount: parsed.count)

            if !parsed.isEmpty && !parsed.contains(where: { $0.name == selectedModel }) {
                selectedModel = parsed[0].name
            }
        } catch {
            let nsErr = error as NSError
            let msg: String
            if nsErr.code == -1004 { msg = "服务未运行，请执行: ollama serve" }
            else if nsErr.code == -1009 { msg = "网络不可用" }
            else { msg = "连接失败：\(nsErr.localizedDescription)" }
            connectionStatus = .error(msg)
            availableModels = []
        }

        isRefreshing = false
    }
}
