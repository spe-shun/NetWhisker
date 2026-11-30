// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "DNSViewer",
    platforms: [.macOS(.v26)],
    products: [.library(name: "DNSViewerCore", targets: ["DNSViewerCore"])],
    targets: [
        .target(name: "DNSViewerCore"),
        .testTarget(name: "DNSViewerCoreTests", dependencies: ["DNSViewerCore"])
    ]
)
