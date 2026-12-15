// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Iconkeeper",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "IconkeeperKit"),
        .executableTarget(
            name: "Iconkeeper",
            dependencies: ["IconkeeperKit"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(
            name: "IconkeeperHelper",
            dependencies: ["IconkeeperKit"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(name: "IconkeeperTool"),
        .testTarget(name: "IconkeeperKitTests", dependencies: ["IconkeeperKit"]),
    ]
)