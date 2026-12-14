// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ZMeter",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "ZMeter",
            path: "Sources/ZMeter"
        ),
        .testTarget(
            name: "ZMeterTests",
            dependencies: ["ZMeter"],
            path: "Tests/ZMeterTests"
        ),
    ]
)
