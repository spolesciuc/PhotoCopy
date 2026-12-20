// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PhotoCopy",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PhotoCore", resources: [.process("Localization")]),
        .executableTarget(name: "PhotoCopy", dependencies: ["PhotoCore"]),
        .testTarget(name: "PhotoCoreTests", dependencies: ["PhotoCore"])
    ]
)
