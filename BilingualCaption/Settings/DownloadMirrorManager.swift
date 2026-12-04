// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Winson Qiao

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
        get { UserDefaults.standard.string(forKey: SettingsKey.hfMirrorURL.rawValue) ?? "https://hf-mirror.com" }
        set {
            UserDefaults.standard.set(newValue, forKey: SettingsKey.hfMirrorURL.rawValue)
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

    /// 随 App 打包的内置模型（Resources/WhisperModels/<id>），也是全局默认模型
    static let bundledModelId = "openai_whisper-tiny"

    @Published var smallState: ModelDownloadState = .notStarted

    private let smallModelId = "openai_whisper-small"
    private var hfCacheDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("huggingface/models/argmaxinc/whisperkit-coreml")
    }

    var isSmallDownloaded: Bool {
        isModelAvailable(smallModelId)
    }

    /// 模型是否已在本地可用（内置 or HF 缓存已下载）——状态栏菜单标注"已下载/未下载"用
    func isModelAvailable(_ modelId: String) -> Bool {
        if modelId == Self.bundledModelId {
            // 内置模型以 App 包内资源为准（资源缺失时诚实返回 false）
            return Bundle.main.url(forResource: modelId, withExtension: nil,
                                   subdirectory: "WhisperModels") != nil
        }
        return FileManager.default.fileExists(atPath: hfCacheDir.appendingPathComponent(modelId).path)
    }

    /// 状态栏菜单选择"未下载"的模型时调用：先下载，完成后设为默认并热切换。
    /// 直接切设置会让 ensureWhisperLoaded 静默拉一个近 1GB 的下载，用户以为已切换。
    func downloadAndSwitch(_ modelId: String) {
        Task {
            // 状态栏进度条的分母要跟下载目标一致
            WhisperDownloadMonitor.shared.monitoredModelId = modelId
            do {
                // load:false = 只下载不占内存；完成后再交给管理器热加载
                let config = WhisperKitConfig(
                    model: modelId,
                    modelEndpoint: DownloadMirrorManager.shared.selectedURL,
                    verbose: false,
                    logLevel: .error,
                    load: false,
                    download: true
                )
                _ = try await WhisperKit(config)
                UserDefaults.standard.set(modelId, forKey: SettingsKey.whisperModelId.rawValue)
                NotificationCenter.default.post(name: .whisperModelUpgraded, object: nil)
            } catch {
                NSLog("⚠️ 模型 \(modelId) 下载失败: \(error.localizedDescription)")
            }
        }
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
        WhisperDownloadMonitor.shared.monitoredModelId = smallModelId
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
                UserDefaults.standard.set(self.smallModelId, forKey: SettingsKey.whisperModelId.rawValue)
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

/// 模型显示名（底部状态栏 / 日志用）
func whisperDisplayName(_ id: String) -> String {
    if id.contains("tiny")  { return "Tiny（内置）" }
    if id.contains("small") { return "Small" }
    if id.contains("turbo") { return "Large-v3 Turbo" }
    if id.contains("large") { return "Large-v3" }
    return id
}
