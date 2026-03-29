// swift-tools-version: 6.3
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "gitmetal",
    platforms: [
        .macOS(.v13),
    ],
    targets: [
        .executableTarget(
            name: "gitmetal",
            resources: [
                .process("Resources"),
            ]
        ),
        .testTarget(
            name: "gitmetalTests",
            dependencies: ["gitmetal"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
