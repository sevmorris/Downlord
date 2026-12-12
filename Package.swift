// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "DoggyBag",
    platforms: [.macOS("15.0")],
    targets: [
        .target(name: "DoggyBagKit"),
        .executableTarget(name: "DoggyBag", dependencies: ["DoggyBagKit"]),
        .testTarget(name: "DoggyBagKitTests", dependencies: ["DoggyBagKit"]),
    ]
)
