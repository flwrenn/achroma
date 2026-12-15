// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Achroma",
    platforms: [.macOS(.v27)],
    products: [
        .library(name: "BulbKit", targets: ["BulbKit"]),
        .executable(name: "Achroma", targets: ["Achroma"]),
        .executable(name: "achroma-cli", targets: ["achroma-cli"]),
        .executable(name: "achroma-probe", targets: ["achroma-probe"]),
    ],
    targets: [
        .target(name: "BulbKit"),
        .target(name: "AchromaUI", dependencies: ["BulbKit"]),
        .executableTarget(name: "Achroma", dependencies: ["AchromaUI"]),
        .executableTarget(name: "achroma-cli", dependencies: ["BulbKit"]),
        .executableTarget(name: "achroma-probe", dependencies: ["BulbKit"]),
        .testTarget(name: "BulbKitTests", dependencies: ["BulbKit"]),
        .testTarget(name: "AchromaUITests", dependencies: ["AchromaUI", "BulbKit"]),
    ]
)
