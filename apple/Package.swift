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
    ],
    targets: [
        // Binary XCFramework built by `apple/scripts/build-xcframework.sh` from `../core`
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
    ]
)
