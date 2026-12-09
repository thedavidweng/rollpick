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
    targets: [
        .target(
            name: "RollpickCore",
            dependencies: [],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "RollpickCLI",
            dependencies: ["RollpickCore"]
        ),
        .executableTarget(
            name: "RollpickApp",
            dependencies: ["RollpickCore"]
        ),
        .testTarget(
            name: "RollpickCoreTests",
            dependencies: ["RollpickCore"]
        ),
    ]
)
