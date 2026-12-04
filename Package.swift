// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "StorageWatch",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "StorageWatch", targets: ["StorageWatch"])
    ],
    targets: [
        .executableTarget(
            name: "StorageWatch",
            path: "Sources/StorageWatch",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "StorageWatchTests",
            dependencies: ["StorageWatch"],
            path: "Tests/StorageWatchTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
    ]
)
