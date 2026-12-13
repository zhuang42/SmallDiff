// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SmallDiffCore",
    platforms: [
        .macOS(.v14),
        .iOS(.v18)
    ],
    products: [
        .library(
            name: "SmallDiffCore",
            targets: ["SmallDiffCore"]
        ),
        .executable(
            name: "SmallDiffEval",
            targets: ["SmallDiffEval"]
        )
    ],
    targets: [
        .target(
            name: "SmallDiffCore",
            path: "Sources/SmallDiffCore"
        ),
        .executableTarget(
            name: "SmallDiffEval",
            dependencies: ["SmallDiffCore"],
            path: "Sources/SmallDiffEval"
        ),
        .testTarget(
            name: "SmallDiffCoreTests",
            dependencies: ["SmallDiffCore"],
            path: "Tests/SmallDiffCoreTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
