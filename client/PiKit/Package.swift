// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PiKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "PiKit", targets: ["PiKit"]),
    ],
    targets: [
        .target(name: "PiKit", path: "Sources/PiKit"),
        .testTarget(name: "PiKitTests", dependencies: ["PiKit"], path: "Tests/PiKitTests"),
    ],
    swiftLanguageVersions: [.v5]
)
