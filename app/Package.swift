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
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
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
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/LiveCaption",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                // Sparkle.framework is copied into LiveCaption.app/Contents/Frameworks by scripts/build-app.sh.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ],
        ),
        .testTarget(
            name: "LiveCaptionTests",
            dependencies: ["LiveCaption"],
            path: "Tests/LiveCaptionTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
