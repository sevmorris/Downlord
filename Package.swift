// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Downlord",
    platforms: [.macOS("15.0")],
    targets: [
        .target(name: "DownlordKit"),
        .executableTarget(name: "Downlord", dependencies: ["DownlordKit"]),
        .testTarget(name: "DownlordKitTests", dependencies: ["DownlordKit"]),
    ]
)
