// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PlantlogKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "Domain", targets: ["Domain"]),
        .library(name: "Store", targets: ["Store"]),
        .library(name: "GitHubSync", targets: ["GitHubSync"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.11.1"),
    ],
    targets: [
        .target(name: "Domain"),
        .target(
            name: "Store",
            dependencies: ["Domain", .product(name: "GRDB", package: "GRDB.swift")]
        ),
        .target(name: "GitHubSync", dependencies: ["Domain", "Store"]),
        .testTarget(
            name: "DomainTests",
            dependencies: ["Domain"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "StoreTests", dependencies: ["Store"]),
        .testTarget(name: "GitHubSyncTests", dependencies: ["GitHubSync"]),
    ]
)
