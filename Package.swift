// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "xctestcache",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "xctestcache", targets: ["xctestcache"]),
        .library(name: "XCTestCacheKit", targets: ["XCTestCacheKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/tuist/XcodeProj", exact: "9.17.8"),
        .package(url: "https://github.com/apple/swift-argument-parser", exact: "1.8.2"),
        .package(url: "https://github.com/jpsim/Yams", exact: "6.3.0"),
        .package(url: "https://github.com/kylef/PathKit", from: "1.0.1"),
    ],
    targets: [
        .executableTarget(
            name: "xctestcache",
            dependencies: [
                "XCTestCacheKit",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .target(
            name: "XCTestCacheKit",
            dependencies: [
                .product(name: "XcodeProj", package: "XcodeProj"),
                .product(name: "PathKit", package: "PathKit"),
                .product(name: "Yams", package: "Yams"),
            ]
        ),
        .testTarget(
            name: "XCTestCacheKitTests",
            dependencies: ["XCTestCacheKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
