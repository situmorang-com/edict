// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Edict",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Edict", targets: ["Edict"]),
        .library(name: "EdictKit", targets: ["EdictKit"]),
        // The read-only `edict` command. Named edict-cli because `Edict` and `edict` are one file
        // name on the usual case-insensitive disk; the build script installs it as `edict`.
        .executable(name: "edict-cli", targets: ["EdictCLI"]),
    ],
    targets: [
        // Thin launcher. Everything real lives in EdictKit so it can be unit tested.
        .executableTarget(
            name: "Edict",
            dependencies: ["EdictKit"],
            path: "Sources/Edict"
        ),
        .executableTarget(
            name: "EdictCLI",
            dependencies: ["EdictKit"],
            path: "Sources/EdictCLI"
        ),
        .target(
            name: "EdictKit",
            path: "Sources/EdictKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "EdictKitTests",
            dependencies: ["EdictKit"],
            path: "Tests/EdictKitTests"
        ),
    ]
)
