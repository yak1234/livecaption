// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "LiveCaption",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "LiveCaption",
            path: "Sources/LiveCaption",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "LiveCaptionTests",
            dependencies: ["LiveCaption"],
            path: "Tests/LiveCaptionTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
