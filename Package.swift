// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "NetWhisker",
    platforms: [.macOS(.v26)],
    products: [.library(name: "NetWhiskerCore", targets: ["NetWhiskerCore"])],
    targets: [
        .target(name: "NetWhiskerCore"),
        .testTarget(name: "NetWhiskerCoreTests", dependencies: ["NetWhiskerCore"])
    ]
)
