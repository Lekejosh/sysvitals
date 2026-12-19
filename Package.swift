// swift-tools-version: 5.9
//
//  Package.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Frameworks are linked here, once — see the comments below for what each
//  one is needed for. This is the single source of truth for that; other
//  files intentionally don't repeat it.
//

import PackageDescription

let package = Package(
    name: "SysVitals",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "SysVitals",
            path: "Sources/SysVitals",
            linkerSettings: [
                .linkedFramework("IOKit"),             // SMC temperature reads
                .linkedFramework("SystemConfiguration"), // friendly network interface names
                .linkedFramework("CoreWLAN"),          // current Wi-Fi SSID lookup
                .linkedFramework("CoreLocation"),      // authorization gate for SSID lookup
                .linkedFramework("UserNotifications"), // threshold alerts
                .linkedFramework("Charts"),            // sparkline + long-term history views
                .linkedLibrary("sqlite3"),             // long-term history store (system libsqlite3)
            ]
        ),
        .testTarget(
            name: "SysVitalsTests",
            dependencies: ["SysVitals"],
            path: "Tests/SysVitalsTests"
        )
    ]
)
