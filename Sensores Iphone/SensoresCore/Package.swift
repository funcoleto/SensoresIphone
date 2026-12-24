// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "SensoresCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v13)
    ],
    products: [
        .library(name: "SensoresCore", targets: ["SensoresCore"])
    ],
    targets: [
        .target(name: "SensoresCore")
    ]
)
