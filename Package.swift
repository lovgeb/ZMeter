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
        .library(
            name: "ZMeterShared",
            targets: ["ZMeterShared"]
        ),
        .executable(
            name: "ZMeter",
            targets: ["ZMeter"]
        ),
        .executable(
            name: "zmeter-cli",
            targets: ["ZMeterCLI"]
        )
    ],
    targets: [
        .target(
            name: "ZMeterCore",
            path: "Sources/ZMeterCore"
        ),
        .target(
            name: "ZMeterShared",
            dependencies: ["ZMeterCore"],
            path: "Sources/ZMeterShared"
        ),
        .executableTarget(
            name: "ZMeter",
            dependencies: ["ZMeterCore", "ZMeterShared"],
            path: "Sources/ZMeter"
        ),
        .executableTarget(
            name: "ZMeterCLI",
            dependencies: ["ZMeterCore"],
            path: "Sources/ZMeterCLI"
        ),
        .testTarget(
            name: "ZMeterTests",
            dependencies: ["ZMeter", "ZMeterCore", "ZMeterShared"],
            path: "Tests/ZMeterTests"
        )
    ]
)
