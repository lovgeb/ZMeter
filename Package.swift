// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ZMeter",
    platforms: [.macOS(.v13)],
    products: [
        .library(
            name: "ZMeterShared",
            targets: ["ZMeterShared"]
        ),
        .executable(
            name: "ZMeter",
            targets: ["ZMeter"]
        )
    ],
    targets: [
        .target(
            name: "ZMeterShared",
            path: "Sources/ZMeterShared"
        ),
        .executableTarget(
            name: "ZMeter",
            dependencies: ["ZMeterShared"],
            path: "Sources/ZMeter"
        ),
        .testTarget(
            name: "ZMeterTests",
            dependencies: ["ZMeter", "ZMeterShared"],
            path: "Tests/ZMeterTests"
        )
    ]
)
