// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SmokelineRelay",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../GrillKit"),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "smokeline-relay",
            dependencies: [
                "GrillKit",
                .product(name: "Hummingbird", package: "hummingbird"),
            ],
            path: "Sources/SmokelineRelay"
        )
    ]
)
