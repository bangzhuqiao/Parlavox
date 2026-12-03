import Foundation
import Darwin  // for setenv
import WhisperKit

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

// MARK: - 三层模型策略支撑

enum ModelDownloadState: Equatable {
    case notStarted
    case downloading
    case downloaded
    case failed(String)
}

extension Notification.Name {
    static let whisperModelUpgraded = Notification.Name("whisperModelUpgraded")
}

/// 后台静默下载 Small 模型（load:false，不占双份内存），下完后通知 ASREngineManager 热切换。
@MainActor
final class ModelAutoUpgrade: ObservableObject {
    static let shared = ModelAutoUpgrade()

    @Published var smallState: ModelDownloadState = .notStarted

    private let smallModelId = "openai_whisper-small"
    private var hfCacheDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("huggingface/models/argmaxinc/whisperkit-coreml")
    }

    var isSmallDownloaded: Bool {
        FileManager.default.fileExists(atPath: hfCacheDir.appendingPathComponent(smallModelId).path)
    }

    /// 启动时调用：若 small 未下载就后台静默下载。
    func startIfNeeded() {
        guard !isSmallDownloaded else { smallState = .downloaded; return }
        guard smallState == .notStarted else { return }
        smallState = .downloading
        Task.detached(priority: .background) { [weak self] in
            await self?.download()
        }
    }

    private func download() async {
        do {
            // load:false = 只下载，不加载进内存（不影响当前正在用的引擎）
            let config = WhisperKitConfig(
                model: smallModelId,
                modelEndpoint: DownloadMirrorManager.shared.selectedURL,
                verbose: false,
                logLevel: .error,
                load: false,
                download: true
            )
            _ = try await WhisperKit(config)
            await MainActor.run {
                self.smallState = .downloaded
                // 下载完成 → 设为默认模型 → 通知热加载
                UserDefaults.standard.set(self.smallModelId, forKey: "whisperModelId")
                NotificationCenter.default.post(name: .whisperModelUpgraded, object: nil)
            }
        } catch {
            await MainActor.run {
                self.smallState = .failed(error.localizedDescription)
            }
        }
    }

    private init() {}
}
