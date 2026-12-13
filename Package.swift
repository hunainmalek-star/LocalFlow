// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LocalFlow",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "LocalFlow", targets: ["LocalFlow"]),
    ],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.7", traits: []),
    ],
    targets: [
        .target(
            name: "FlowEngine",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "LocalFlow",
            dependencies: ["FlowEngine"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
