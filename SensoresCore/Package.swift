// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SensoresCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "SensoresCore",
            targets: ["SensoresCore"]
        )
    ],
    targets: [
        .target(
            name: "SensoresCore"
        ),
        .testTarget(
            name: "SensoresCoreTests",
            dependencies: ["SensoresCore"]
        )
    ]
)
