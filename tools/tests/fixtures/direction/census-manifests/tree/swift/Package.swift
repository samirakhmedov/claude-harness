// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SampleKit",
    platforms: [.iOS(.v16), .macOS("13.0")],
    dependencies: [
        .package(url: "https://example.invalid/acme/swift-log.git", from: "1.6.0"),
        .package(path: "../LocalKit"),
    ],
    targets: [
        .target(name: "Core"),
        .executableTarget(name: "Tool", dependencies: ["Core", .product(name: "Logging", package: "swift-log")]),
        .testTarget(name: "CoreTests", dependencies: [.target(name: "Core")]),
    ]
)
