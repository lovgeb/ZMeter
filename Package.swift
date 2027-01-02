// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ZMeter",
    defaultLocalization: "en",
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
        )
    ],
    targets: [
        .target(
            name: "ZMeterCore",
            path: "Sources/ZMeterCore",
            resources: [
                .process("Resources")
            ]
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
        .testTarget(
            name: "ZMeterTests",
            dependencies: ["ZMeter", "ZMeterCore", "ZMeterShared"],
            path: "Tests/ZMeterTests"
        )
    ]
)
