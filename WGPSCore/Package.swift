// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WGPSCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "WGPSCore",
            targets: ["WGPSCore"]
        ),
    ],
    targets: [
        .target(
            name: "WGPSCore",
            path: "Sources/WGPSCore"
        ),
        .testTarget(
            name: "WGPSCoreTests",
            dependencies: ["WGPSCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
