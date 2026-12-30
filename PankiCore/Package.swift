// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PankiCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PankiCore", targets: ["PankiCore"])
    ],
    targets: [
        .target(name: "PankiCore"),
        .testTarget(name: "PankiCoreTests", dependencies: ["PankiCore"]),
    ]
)
