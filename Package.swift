// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HeadlessHub",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HeadlessHubCore", targets: ["HeadlessHubCore"]),
        .executable(name: "HeadlessHubApp", targets: ["HeadlessHubApp"]),
        .executable(name: "HeadlessHubSelfTest", targets: ["HeadlessHubSelfTest"])
    ],
    targets: [
        .target(name: "HeadlessHubCore"),
        .executableTarget(name: "HeadlessHubApp", dependencies: ["HeadlessHubCore"]),
        .executableTarget(name: "HeadlessHubSelfTest", dependencies: ["HeadlessHubCore"])
    ]
)
