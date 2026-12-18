// swift-tools-version: 6.0
import PackageDescription

// Catalyst uses the iOS HomeKit SDK and the Mac deployment floor.
let package = Package(
    name: "NilesCore",
    platforms: [.iOS(.v17), .macOS(.v14), .macCatalyst(.v17)],
    products: [
        .library(name: "NilesCore", type: .static, targets: ["NilesCore"]),
    ],
    targets: [
        .target(name: "NilesCore"),
        .testTarget(name: "NilesCoreTests", dependencies: ["NilesCore"]),
    ]
)
