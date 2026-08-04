// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SysVitals",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "SysVitals",
            path: "Sources/SysVitals",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("CoreWLAN"),        // SSID lookup
                .linkedFramework("CoreLocation"),    // authorization gate for SSID lookup
                .linkedFramework("UserNotifications"), // threshold alerts
                .linkedFramework("Charts"),          // sparkline history views
            ]
        ),
        .testTarget(
            name: "SysVitalsTests",
            dependencies: ["SysVitals"],
            path: "Tests/SysVitalsTests"
        )
    ]
)
