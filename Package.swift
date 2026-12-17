// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Downlord",
    platforms: [.macOS("15.0")],
    targets: [
        .target(name: "DownlordKit"),
        .executableTarget(name: "Downlord", dependencies: ["DownlordKit"]),
        .testTarget(name: "DownlordKitTests", dependencies: ["DownlordKit"]),
        // The app's own code: the update check and the shared SelfUpdater. SwiftPM renames the app's entry point
        // when tests link it, so @main stays.
        .testTarget(name: "DownlordTests", dependencies: ["Downlord"]),
    ]
)
