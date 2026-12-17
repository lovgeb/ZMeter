// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ZMeter",
    platforms: [.macOS(.v13)],
    products: [
        .library(
            name: "ZMeterCore",
            targets: ["ZMeterCore"]
        ),
        .executable(
            name: "ZMeter",
            targets: ["ZMeter"]
        ),
        .executable(
            name: "zmeter",
            targets: ["zmeter"]
        )
    ],
    targets: [
        .target(
            name: "ZMeterCore",
            path: "Sources/ZMeterCore"
        ),
        .executableTarget(
            name: "ZMeter",
            dependencies: ["ZMeterCore"],
            path: "Sources/ZMeter"
        ),
        .executableTarget(
            name: "zmeter",
            dependencies: ["ZMeterCore"],
            path: "Sources/zmeter"
        ),
        .testTarget(
            name: "ZMeterTests",
            dependencies: ["ZMeter", "ZMeterCore"],
            path: "Tests/ZMeterTests"
        )
    ]
)
