// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HarnessKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "HarnessKit", targets: ["HarnessKit"])],
    targets: [
        .target(name: "HarnessKit"),
        .testTarget(name: "HarnessKitTests", dependencies: ["HarnessKit"]),
    ]
)
