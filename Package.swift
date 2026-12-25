// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "mac-nerd",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MacNerd", targets: ["MacNerd"]),
    ],
    targets: [
        .target(
            name: "MacNerdCore",
            linkerSettings: [.linkedFramework("SystemConfiguration"), .linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "MacNerd",
            dependencies: ["MacNerdCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("EventKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "MacNerdCoreTests",
            dependencies: ["MacNerdCore"]
        ),
    ]
)
