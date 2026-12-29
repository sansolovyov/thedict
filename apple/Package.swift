// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TheDict",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "TheDictCore", targets: ["TheDictCore"]),
        .library(name: "TheDictUI", targets: ["TheDictUI"]),
        .library(name: "TheDictApp", targets: ["TheDictApp"]),
        .library(name: "TheDictShareExtension", targets: ["TheDictShareExtension"]),
        .executable(name: "TheDictMac", targets: ["TheDictMac"]),
    ],
    targets: [
        // Binary XCFramework built from `../core` by:
        // - macOS: `apple/scripts/build-xcframework.sh`
        // - Linux: `apple/scripts/build-ios-linux.sh` (using xtool's Darwin Swift SDK)
        .binaryTarget(
            name: "CTheDict",
            path: "Frameworks/TheDictCore.xcframework"
        ),
        .target(
            name: "TheDictCore",
            dependencies: ["CTheDict"]
        ),
        .target(
            name: "TheDictUI",
            dependencies: ["TheDictCore"]
        ),
        .target(
            name: "TheDictApp",
            dependencies: ["TheDictUI"]
        ),
        .target(
            name: "TheDictShareExtension",
            dependencies: []
        ),
        .executableTarget(
            name: "TheDictMac",
            dependencies: ["TheDictUI"]
        ),
    ]
)
