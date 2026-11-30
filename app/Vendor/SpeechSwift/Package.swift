// swift-tools-version: 5.10
import PackageDescription

// Trimmed copy of soniqo/speech-swift at a57702e: only the Nemotron targets.
// Upstream's package pins mlx-swift-lm to an exact version older than the one
// Hy-MT2 needs, and SwiftPM can't override that from a dependent package.
let package = Package(
    name: "SpeechSwift",
    platforms: [.macOS("15.0")],
    products: [.library(name: "NemotronStreamingASR", targets: ["NemotronStreamingASR"])],
    dependencies: [
        .package(url: "https://github.com/ml-explore/mlx-swift", from: "0.30.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.4.0"),
    ],
    targets: [
        .target(name: "AudioCommon", dependencies: [.product(name: "Hub", package: "swift-transformers")]),
        .target(name: "MLXCommon", dependencies: [
            "AudioCommon",
            .product(name: "MLX", package: "mlx-swift"),
            .product(name: "MLXNN", package: "mlx-swift"),
            .product(name: "MLXFast", package: "mlx-swift"),
            .product(name: "MLXFFT", package: "mlx-swift"),
        ]),
        .target(name: "NemotronStreamingASR", dependencies: [
            "AudioCommon", "MLXCommon",
            .product(name: "MLX", package: "mlx-swift"),
            .product(name: "MLXNN", package: "mlx-swift"),
            .product(name: "MLXFast", package: "mlx-swift"),
        ]),
    ]
)
