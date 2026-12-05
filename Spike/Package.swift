// swift-tools-version: 5.9
// Spike 独立包：与主 Package.swift 完全隔离，主链路构建不受影响。
// 运行: swift run --package-path Spike ASRSpike <audio.wav> --engine sensevoice ...
// 测试: swift test --package-path Spike --filter ASRSpikeTests

import PackageDescription

let package = Package(
    name: "ASRSpike",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(url: "https://github.com/k2-fsa/sherpa-onnx", from: "2.0.3"),
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "0.9.0"),
    ],
    targets: [
        .executableTarget(
            name: "ASRSpike",
            dependencies: [
                .product(name: "sherpa-onnx", package: "sherpa-onnx"),
                .product(name: "WhisperKit",   package: "WhisperKit"),
            ],
            path: "ASRSpike",
        ),
        .testTarget(
            name: "ASRSpikeTests",
            dependencies: ["ASRSpike"],
            path: "ASRSpikeTests",
        ),
    ]
)
