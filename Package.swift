// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Achroma",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BulbKit", targets: ["BulbKit"]),
        .executable(name: "Achroma", targets: ["Achroma"]),
        .executable(name: "achroma-cli", targets: ["achroma-cli"]),
    ],
    targets: [
        .target(name: "BulbKit"),
        .target(name: "AchromaUI", dependencies: ["BulbKit"]),
        .executableTarget(name: "Achroma", dependencies: ["AchromaUI"]),
        .executableTarget(name: "achroma-cli", dependencies: ["BulbKit"]),
        .testTarget(name: "BulbKitTests", dependencies: ["BulbKit"]),
        .testTarget(name: "AchromaUITests", dependencies: ["AchromaUI", "BulbKit"]),
    ]
)
