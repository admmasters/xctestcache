// swift-tools-version: 6.0
import PackageDescription

// The test target deliberately shares its name with the app's UI test bundle.
let package = Package(
    name: "AppUI",
    platforms: [.iOS(.v17)],
    products: [.library(name: "AppUI", targets: ["AppUI"])],
    dependencies: [.package(path: "../Core")],
    targets: [
        .target(name: "AppUI", dependencies: ["Core"]),
        .testTarget(name: "AppUITests", dependencies: ["AppUI"]),
    ]
)
