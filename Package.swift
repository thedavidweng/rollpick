// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Rollpick",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "RollpickCore", targets: ["RollpickCore"]),
        .executable(name: "rollpick", targets: ["RollpickCLI"]),
        .executable(name: "RollpickApp", targets: ["RollpickApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2")
    ],
    targets: [
        .target(
            name: "RollpickCore",
            dependencies: [],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "RollpickCLIKit",
            dependencies: [
                "RollpickCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(
            name: "RollpickCLI",
            dependencies: ["RollpickCLIKit"]
        ),
        .executableTarget(
            name: "RollpickApp",
            dependencies: ["RollpickCore"]
        ),
        .testTarget(
            name: "RollpickCoreTests",
            dependencies: ["RollpickCore"]
        ),
        .testTarget(
            name: "RollpickCLITests",
            dependencies: [
                "RollpickCLIKit",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
    ]
)
