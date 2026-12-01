import Foundation

actor OllamaTranslationEngine {

    init() {}

    func checkAvailability() async -> Bool {
        // OllamaSettingsManager is @MainActor; read its values on main actor first
        let (tagsURL, key) = await MainActor.run {
            (OllamaSettingsManager.shared.tagsEndpoint, OllamaSettingsManager.shared.apiKey)
        }
        guard let url = URL(string: tagsURL) else { return false }
        var req = URLRequest(url: url, timeoutInterval: 2)
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return (try? await URLSession.shared.data(for: req)) != nil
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

        let (selectedModel, chatEndpoint, apiKey, noThink) = await MainActor.run {
            let m = OllamaSettingsManager.shared
            return (m.selectedModel, m.chatEndpoint, m.apiKey, m.disableThinking)
        }

        let body: [String: Any] = [
            "model": selectedModel,
            "stream": false,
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

        guard let (resp, _) = try? await URLSession.shared.data(for: req),
              let json    = try? JSONSerialization.jsonObject(with: resp) as? [String: Any],
              let raw     = (json["message"] as? [String: Any])?["content"] as? String
        else { return nil }

        var content = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if noThink {
            // Strip <think>…</think>
            if let s = content.range(of: "<think>"),
               let e = content.range(of: "</think>") {
                content = String(content[e.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            // Strip [thinking]…[/thinking]
            if let s = content.range(of: "[thinking]"),
               let e = content.range(of: "[/thinking]") {
                content = String(content[e.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        return content.isEmpty ? nil : content
    }
}
