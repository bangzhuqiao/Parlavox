// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BilingualCaption",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "0.9.0"),
        // sherpa-onnx：SenseVoice final 引擎。artifact 需手工放置（见 CLAUDE.md 依赖安装）
        .package(url: "https://github.com/k2-fsa/sherpa-onnx", from: "2.0.3"),
    ],
    targets: [
        .executableTarget(
            name: "BilingualCaption",
            dependencies: [
                .product(name: "WhisperKit",  package: "WhisperKit"),
                .product(name: "SpeakerKit",  package: "WhisperKit"),
                .product(name: "sherpa-onnx", package: "sherpa-onnx"),
            ],
            path: "BilingualCaption",
            exclude: [
                "Resources",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "BilingualCaptionTests",
            dependencies: ["BilingualCaption"],
            path: "BilingualCaptionTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        // 独立 target：避免与 BilingualCaptionTests 的宏 plugin 阈值冲突
        // 运行: swift test --filter ASRPipeline
        // 端到端: PARLAVOX_E2E=1 swift test --filter ASRPipeline
        .testTarget(
            name: "ASRPipelineTests",
            dependencies: [
                "BilingualCaption",
                .product(name: "WhisperKit", package: "WhisperKit"),
            ],
            path: "ASRPipelineTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
    ]
)
