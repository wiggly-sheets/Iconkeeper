// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Iconkeeper",
    platforms: [.macOS(.v26)],
    targets: [
        .target(
            name: "IconServicesBridge",
            path: "Sources/IconServicesBridge",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-fno-objc-arc"])],
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("Foundation")]
        ),
        .target(name: "IconkeeperKit", dependencies: ["IconServicesBridge"]),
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
