// swift-tools-version: 6.4

import PackageDescription

let strictSwiftSettings: [SwiftSetting] = [
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "Axiom",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .library(name: "AxiomCore", targets: ["AxiomCore"]),
        .library(name: "AxiomRender", targets: ["AxiomRender"]),
        .library(name: "AxiomFS", targets: ["AxiomFS"]),
        .executable(name: "AxiomApp", targets: ["AxiomApp"]),
    ],
    targets: [
        .target(
            name: "AxiomCore",
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "AxiomRender",
            dependencies: ["AxiomCore"],
            resources: [
                .copy("Metal/EditorShaders.metal"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "AxiomFS",
            dependencies: ["AxiomCore"],
            swiftSettings: strictSwiftSettings
        ),
        .executableTarget(
            name: "AxiomApp",
            dependencies: ["AxiomCore", "AxiomRender"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AxiomCoreTests",
            dependencies: ["AxiomCore"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AxiomRenderTests",
            dependencies: ["AxiomRender", "AxiomCore"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AxiomAppTests",
            dependencies: ["AxiomApp", "AxiomCore", "AxiomRender"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AxiomFSTests",
            dependencies: ["AxiomFS", "AxiomCore"],
            swiftSettings: strictSwiftSettings
        ),
    ]
)
