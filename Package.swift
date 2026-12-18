// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ScheduleStatsCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "ScheduleCore",
            targets: ["ScheduleCore"]
        )
    ],
    targets: [
        .target(
            name: "ScheduleCore",
            path: "Sources/ScheduleCore"
        ),
        .testTarget(
            name: "ScheduleCoreTests",
            dependencies: ["ScheduleCore"],
            path: "Tests/ScheduleCoreTests"
        )
    ]
)
