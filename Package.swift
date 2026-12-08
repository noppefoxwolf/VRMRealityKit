// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VRMRealityKit",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
        .visionOS(.v2),
    ],
    products: [
        .library(
            name: "VRMGLTF",
            targets: ["VRMGLTF"]
        ),
        .library(
            name: "VRMCore",
            targets: ["VRMCore"]
        ),
        .library(
            name: "VRMCore_SwiftUI",
            targets: ["VRMCore_SwiftUI"]
        ),
        .library(
            name: "VRMRealityKit",
            targets: ["VRMRealityKit"]
        ),
    ],
    targets: [
        .target(
            name: "VRMGLTF",
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .target(
            name: "VRMCore",
            dependencies: ["VRMGLTF"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .target(
            name: "VRMCore_SwiftUI",
            dependencies: ["VRMCore"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .target(
            name: "VRMRealityKit",
            dependencies: ["VRMCore", "VRMGLTF"],
            resources: [
                .process("Resources"),
            ],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "VRMGLTFTests",
            dependencies: ["VRMGLTF"]
        ),
        .testTarget(
            name: "VRMCoreTests",
            dependencies: ["VRMCore", "VRMGLTF"]
        ),
        .testTarget(
            name: "VRMCore_SwiftUITests",
            dependencies: ["VRMCore_SwiftUI", "VRMCore", "VRMGLTF"]
        ),
    ]
)
