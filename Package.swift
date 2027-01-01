// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacModes",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ModeCore", targets: ["ModeCore"]),
        .executable(name: "MacModes", targets: ["MacModes"]),
    ],
    targets: [
        .target(name: "ModeCore"),
        .executableTarget(name: "MacModes", dependencies: ["ModeCore"]),
        .testTarget(name: "ModeCoreTests", dependencies: ["ModeCore"]),
    ]
)
