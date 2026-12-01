import Foundation

// llama.cpp 进程封装已被 OllamaTranslationEngine 取代（使用 qwen3.5:9b via Ollama REST API）
// 保留此文件仅作参考，不再使用。

final class LlamaCppEngine: TranslationEngine, @unchecked Sendable {
    let engineName = "llama.cpp[Qwen3-8B]"
    private let modelPath: URL
    private let llamaCliPath: URL

    init?(modelPath: URL? = nil, llamaCliPath: URL? = nil) {
        // Default paths
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.modelPath = modelPath ?? home
            .appendingPathComponent("models/qwen3-8b/Qwen3-8B-Q4_K_M.gguf")
        self.llamaCliPath = llamaCliPath ?? home
            .appendingPathComponent("dev/llama.cpp/build/bin/llama-cli")

        guard FileManager.default.fileExists(atPath: self.llamaCliPath.path) else {
            print("[LlamaCppEngine] llama-cli not found at \(self.llamaCliPath.path)")
            return nil
        }
    }

    func isAvailable() -> Bool {
        FileManager.default.fileExists(atPath: modelPath.path) &&
        FileManager.default.fileExists(atPath: llamaCliPath.path)
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResponse {
        guard isAvailable() else {
            return TranslationResponse(
                segmentId: request.segmentId,
                translatedText: "[翻译引擎未就绪，请先下载 Qwen3-8B 模型]",
                engine: engineName
            )
        }

        let prompt = buildPrompt(request)
        let output = try await runLlamaCli(prompt: prompt)
        let translated = parseOutput(output, request: request)

        return TranslationResponse(
            segmentId: request.segmentId,
            translatedText: translated,
            engine: engineName
        )
    }

    private func buildPrompt(_ request: TranslationRequest) -> String {
        let direction = "\(request.sourceLanguage.uppercased()) to \(request.targetLanguage.uppercased())"
        return """
        <|im_start|>system
        You are a professional conference interpreter. Translate the following \(direction). Output ONLY the translation, nothing else. Keep proper nouns and technical terms accurate.
        <|im_end|>
        <|im_start|>user
        \(request.text)
        <|im_end|>
        <|im_start|>assistant
        """
    }

    private func runLlamaCli(prompt: String) async throws -> String {
        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = llamaCliPath
            process.arguments = [
                "-m", modelPath.path,
                "-p", prompt,
                "--n-predict", "256",
                "--ctx-size", "4096",
                "-ngl", "99",        // GPU layer offload (Metal)
                "--threads", "4",
                "--temp", "0.1",     // Low temperature for translation accuracy
                "--no-display-prompt",
                "--log-disable"
            ]

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe() // suppress stderr

            process.terminationHandler = { _ in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8) ?? ""
                continuation.resume(returning: output)
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    private func parseOutput(_ output: String, request: TranslationRequest) -> String {
        // Clean up llama.cpp output
        var result = output.trimmingCharacters(in: .whitespacesAndNewlines)
        // Remove any trailing special tokens
        for token in ["<|im_end|>", "<|endoftext|>", "</s>"] {
            result = result.replacingOccurrences(of: token, with: "")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
