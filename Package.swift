// swift-tools-version: 6.3
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "gitmetal",
    platforms: [
        .macOS(.v26),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        .executableTarget(
            name: "gitmetal",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            resources: [
                // The shader is compiled from source at runtime. Embedding it keeps the
                // executable self-contained and avoids needing the Metal Toolchain to build.
                .embedInCode("Resources/SHA1PrefixSearch.metal"),
            ]
        ),
        .testTarget(
            name: "gitmetalTests",
            dependencies: ["gitmetal"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
