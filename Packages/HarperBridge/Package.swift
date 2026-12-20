// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HarperBridge",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "HarperBridge", targets: ["HarperBridge"]),
    ],
    targets: [
        .binaryTarget(
            name: "HarperBridgeFFI",
            path: "HarperBridge.xcframework"
        ),
        .target(
            name: "HarperBridge",
            dependencies: ["HarperBridgeFFI"],
            path: "Sources/HarperBridge"
        ),
    ]
)
