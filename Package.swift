// swift-tools-version: 6.1
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "rlottie",
    platforms: [
        .iOS(.v15),
        .macOS(.v12)
    ],
    products: [
        .library(
            name: "rlottie",
            targets: ["RLottieRender"]
        ),
    ],
    targets: [
        .binaryTarget(
            name: "rlottie",
            path: "rlottie.xcframework"
        ),
        .target(
            name: "RLottieRender",
            dependencies: ["rlottie"],
            path: "Sources/RLottieRender",
            publicHeadersPath:"include"
        ),
    ]
)
