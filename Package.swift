// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Dernlerd",
    platforms: [.macOS("15.0")],
    targets: [
        .target(name: "DernlerdKit"),
        .executableTarget(name: "Dernlerd", dependencies: ["DernlerdKit"]),
        .testTarget(name: "DernlerdKitTests", dependencies: ["DernlerdKit"]),
    ]
)
