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

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json   = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else {
            print("[Translation] Ollama 未响应或返回格式异常")
            return false
        }

        // 检查选中模型是否已安装（前缀匹配，如 "qwen3:4b" 匹配 "qwen3:4b"）
        let baseName = selectedModel.components(separatedBy: ":").first ?? selectedModel
        let found = models.contains {
            let name = ($0["name"] as? String) ?? ($0["model"] as? String) ?? ""
            return name == selectedModel || name.hasPrefix(baseName + ":")
        }
        if !found {
            let available = models.compactMap { ($0["name"] as? String) ?? ($0["model"] as? String) }
            print("[Translation] 模型 \(selectedModel) 未安装，已安装: \(available)")
        }
        return found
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
