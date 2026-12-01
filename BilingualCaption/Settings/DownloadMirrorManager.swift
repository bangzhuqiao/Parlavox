import Foundation
import Darwin  // for setenv

/// 管理 HuggingFace 下载镜像，解决国内无法直连的问题
final class DownloadMirrorManager {
    static let shared = DownloadMirrorManager()

    struct Mirror: Identifiable {
        let id: String       // URL
        let name: String
        let description: String
    }

    static let available: [Mirror] = [
        Mirror(id: "https://huggingface.co",
               name: "HuggingFace（官方）",
               description: "需要代理，国内直连很慢"),
        Mirror(id: "https://hf-mirror.com",
               name: "hf-mirror.com（国内镜像）",
               description: "国内直连，无需代理，速度快"),
    ]

    var selectedURL: String {
        get { UserDefaults.standard.string(forKey: "hfMirrorURL") ?? "https://huggingface.co" }
        set {
            UserDefaults.standard.set(newValue, forKey: "hfMirrorURL")
            apply(newValue)
        }
    }

    var selectedMirror: Mirror {
        Self.available.first { $0.id == selectedURL } ?? Self.available[0]
    }

    /// 把选择的镜像注入进程环境变量（在 WhisperKit 下载前调用）
    func apply(_ url: String? = nil) {
        let u = url ?? selectedURL
        setenv("HF_ENDPOINT", u, 1)  // 覆盖现有值
    }

    private init() {}
}
