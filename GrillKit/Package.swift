// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "GrillKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "GrillKit", targets: ["GrillKit"])],
    targets: [
        .target(name: "GrillKit"),
        .testTarget(name: "GrillKitTests", dependencies: ["GrillKit"]),
    ]
)
