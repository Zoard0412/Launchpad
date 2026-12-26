// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Launchpad",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Launchpad",
            path: "Sources/Launchpad",
            linkerSettings: [.linkedLibrary("sqlite3")]
        )
    ]
)
