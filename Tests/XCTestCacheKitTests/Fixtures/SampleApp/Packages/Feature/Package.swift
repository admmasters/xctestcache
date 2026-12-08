// swift-tools-version: 6.0
import PackageDescription

// FeatureTests depends on TestSupport; the Feature library does not.
let package = Package(
    name: "Feature",
    platforms: [.iOS(.v17)],
    products: [.library(name: "Feature", targets: ["Feature"])],
    dependencies: [
        .package(path: "../Core"),
        .package(path: "../TestSupport"),
    ],
    targets: [
        .target(name: "Feature", dependencies: ["Core"]),
        .testTarget(name: "FeatureTests", dependencies: ["Feature", "TestSupport"]),
    ]
)
