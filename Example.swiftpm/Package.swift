// swift-tools-version: 6.0

import AppleProductTypes
import PackageDescription

let package = Package(
    name: "VRMRealityKitExample",
    platforms: [
        .iOS("18.0"),
    ],
    products: [
        .iOSApplication(
            name: "VRMRealityKitExample",
            targets: ["AppModule"],
            bundleIdentifier: "dev.noppe.VRMRealityKitExample",
            displayVersion: "1.0",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .twoPeople),
            accentColor: .presetColor(.indigo),
            supportedDeviceFamilies: [
                .pad,
                .phone,
            ],
            supportedInterfaceOrientations: [
                .portrait,
                .landscapeRight,
                .landscapeLeft,
                .portraitUpsideDown(.when(deviceFamilies: [.pad])),
            ],
            capabilities: [
                .fileAccess(.userSelectedFiles, mode: .readOnly),
            ]
        ),
    ],
    dependencies: [
        .package(name: "VRMRealityKit", path: ".."),
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            dependencies: [
                .product(name: "VRMCore", package: "VRMRealityKit"),
                .product(name: "VRMCore_SwiftUI", package: "VRMRealityKit"),
                .product(name: "VRMRealityKit", package: "VRMRealityKit"),
                .product(name: "VRIKCore", package: "VRMRealityKit"),
                .product(name: "VRIK", package: "VRMRealityKit"),
            ],
            path: ".",
            resources: [
                .process("Resources"),
            ]
        ),
    ]
)
