// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "LiveCaption",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "Vendor/SpeechSwift"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", from: "3.32.3"),
        .package(url: "https://github.com/huggingface/swift-huggingface", from: "1.0.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.4.0"),
    ],
    targets: [
        .executableTarget(
            name: "LiveCaption",
            dependencies: [
                .product(name: "NemotronStreamingASR", package: "SpeechSwift"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXHuggingFace", package: "mlx-swift-lm"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ],
            path: "Sources/LiveCaption",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "LiveCaptionTests",
            dependencies: ["LiveCaption"],
            path: "Tests/LiveCaptionTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
