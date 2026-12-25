// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "mac-stats",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MacStats", targets: ["MacStats"]),
    ],
    targets: [
        .target(
            name: "MacStatsCore",
            linkerSettings: [.linkedFramework("SystemConfiguration"), .linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "MacStats",
            dependencies: ["MacStatsCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("EventKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "MacStatsCoreTests",
            dependencies: ["MacStatsCore"]
        ),
    ]
)
