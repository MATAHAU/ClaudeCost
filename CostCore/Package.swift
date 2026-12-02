// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CostCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "CostCore", targets: ["CostCore"])],
    targets: [
        .target(name: "CostCore"),
        .testTarget(name: "CostCoreTests", dependencies: ["CostCore"]),
    ]
)
