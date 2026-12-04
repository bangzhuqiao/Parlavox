// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

import Foundation

actor OllamaTranslationEngine {

    init() {}

    func checkAvailability() async -> Bool {
        let (tagsURL, selectedModel, key) = await MainActor.run {
            let m = OllamaSettingsManager.shared
            return (m.tagsEndpoint, m.selectedModel, m.apiKey)
        }
        guard let url = URL(string: tagsURL) else { return false }
        var req = URLRequest(url: url, timeoutInterval: 3)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }

        // 只检查 Ollama 是否运行（HTTP 任意响应 = 可用）
        // 不严格校验模型名——模型不存在时 translate() 会得到 Ollama 错误并打印
        guard let (data, _) = try? await URLSession.shared.data(for: req) else {
            print("[Translation] Ollama 未响应（\(tagsURL)），翻译停用")
            return false
        }

        // 附加信息：打印已安装模型列表，方便排查
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let models = json["models"] as? [[String: Any]] {
            let names = models.compactMap { ($0["name"] as? String) ?? ($0["model"] as? String) }
            let found = names.contains { $0 == selectedModel || $0.hasPrefix(selectedModel.components(separatedBy: ":").first ?? selectedModel) }
            if !found {
                print("[Translation] ⚠️ 当前选择的模型 '\(selectedModel)' 未在 Ollama 中找到，已安装: \(names)")
                print("[Translation] ℹ️ 仍会尝试翻译，若失败请在设置页或底部下拉切换到已安装的模型")
            } else {
                print("[Translation] ✅ 模型 '\(selectedModel)' 已就绪")
            }
        }
        return true   // Ollama 在线就算可用，让 translate() 自己处理模型错误
    }

    /// 探测结果：把"翻译为什么没工作"分类成用户可操作的明确原因
    enum ProbeResult {
        case ok
        case serviceDown                    // Ollama 进程没起
        case modelMissing(installed: [String])  // 服务在跑但模型没 pull
        case timeout                        // 典型：思考模型 think:false 未生效（Ollama 太旧）
        case failure(String)
    }

    /// 真实探测：先查 /api/tags 确认模型已安装，再发一条极短测试翻译。
    /// 只有真的能出译文才算可用——这是"英文会议没有中文字幕"的可靠判据。
    func probe() async -> ProbeResult {
        let (tagsURL, selectedModel, key) = await MainActor.run {
            let m = OllamaSettingsManager.shared
            return (m.tagsEndpoint, m.selectedModel, m.apiKey)
        }
        guard let url = URL(string: tagsURL) else { return .failure("endpoint 配置无效") }
        var req = URLRequest(url: url, timeoutInterval: 3)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }

        guard let (data, _) = try? await URLSession.shared.data(for: req) else {
            return .serviceDown
        }
        // 模型必须真的在已安装列表里——在线但没装模型是之前"静默无翻译"的头号原因
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let models = json["models"] as? [[String: Any]] {
            let names = models.compactMap { ($0["name"] as? String) ?? ($0["model"] as? String) }
            let found = names.contains {
                $0 == selectedModel || $0.hasPrefix(selectedModel.components(separatedBy: ":").first ?? selectedModel)
            }
            if !found { return .modelMissing(installed: names) }
        }
        // 真实翻译探测（短文本 + 短超时：翻译不出来说明 think/超时/配置有问题）
        guard let result = await probeTranslate() else { return .timeout }
        return result
    }

    private func probeTranslate() async -> ProbeResult? {
        let (selectedModel, chatEndpoint, apiKey) = await MainActor.run {
            let m = OllamaSettingsManager.shared
            return (m.selectedModel, m.chatEndpoint, m.apiKey)
        }
        let body: [String: Any] = [
            "model": selectedModel,
            "stream": false,
            "think": false,
            "messages": [
                ["role": "system", "content": "Translate English to Chinese. Output only the translation."],
                ["role": "user",   "content": "Hello."]
            ],
            "options": ["temperature": 0.1, "num_predict": 32]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let url = URL(string: chatEndpoint) else { return .failure("endpoint 配置无效") }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        req.httpBody = data

        do {
            let (resp, _) = try await URLSession.shared.data(for: req)
            if let json = try? JSONSerialization.jsonObject(with: resp) as? [String: Any] {
                if let err = json["error"] as? String { return .failure("Ollama: \(err)") }
                if let content = (json["message"] as? [String: Any])?["content"] as? String,
                   !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return .ok
                }
                return .failure("响应为空（思考额度吃掉了输出，请升级 Ollama）")
            }
            return .failure("响应格式错误")
        } catch let e as URLError where e.code == .timedOut {
            return nil   // → .timeout
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    /// direction: "en→zh", "zh→en", or "cleanup"
    func translate(_ text: String, direction: String) async -> String? {
        let system: String
        switch direction {
        case "en→zh":
            system = "You are a professional interpreter. Translate the following English text to Chinese. Output only the translation, no explanation."
        case "zh→en":
            system = "You are a professional interpreter. Translate the following Chinese text to English. Output only the translation, no explanation."
        case "cleanup":
            system = "你是文本清洗工具。去除填充词（嗯、啊、那个、就是、基本上、对吧），修正明显的标点和语法错误，保留原意和说话风格。只输出处理后的文本，不要解释。"
        default:
            system = "Translate accurately. Output only the translation."
        }

        let (selectedModel, chatEndpoint, apiKey) = await MainActor.run {
            let m = OllamaSettingsManager.shared
            return (m.selectedModel, m.chatEndpoint, m.apiKey)
        }

        let body: [String: Any] = [
            "model": selectedModel,
            "stream": false,
            // 实时字幕不需要思考：思考模型（qwen3 系）会把 num_predict 的额度全花在 <think> 上，
            // 导致正文为空 → 界面上一直没有译文
            "think": false,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user",   "content": text]
            ],
            "options": ["temperature": 0.1, "num_predict": 300]
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let url  = URL(string: chatEndpoint) else { return nil }

        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        req.httpBody = data

        guard let (resp, _) = try? await URLSession.shared.data(for: req) else {
            print("[Translation] 网络请求失败")
            return nil
        }
        guard let json = try? JSONSerialization.jsonObject(with: resp) as? [String: Any] else {
            print("[Translation] 响应解析失败: \(String(data: resp, encoding: .utf8)?.prefix(200) ?? "")")
            return nil
        }
        if let err = json["error"] as? String {
            print("[Translation] Ollama 错误: \(err)")
            return nil
        }
        guard let raw = (json["message"] as? [String: Any])?["content"] as? String else {
            print("[Translation] 响应无 message.content: \(json.keys.joined(separator: ","))")
            return nil
        }

        var content = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // 思考内容不该出现在字幕里——无条件剥离（即使服务端忽略了 "think": false）
        for (open, close) in [("<think>", "</think>"), ("[thinking]", "[/thinking]")] {
            if let e = content.range(of: close) {
                content = String(content[e.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if content.hasPrefix(open) {
                content = ""   // 思考没结束就被截断，没有可用正文
            }
        }

        return content.isEmpty ? nil : content
    }
}
