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
        .library(name: "AxiomSyntax", targets: ["AxiomSyntax"]),
        .library(name: "AxiomLSP", targets: ["AxiomLSP"]),
        .library(name: "AxiomTerminal", targets: ["AxiomTerminal"]),
        .executable(name: "AxiomApp", targets: ["AxiomApp"]),
    ],
    targets: [
        .target(
            name: "AxiomCore",
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "AxiomRender",
            dependencies: ["AxiomCore", "AxiomFS", "AxiomSyntax", "AxiomLSP", "AxiomTerminal"],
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
        .target(
            name: "AxiomSyntax",
            dependencies: ["AxiomCore"],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "AxiomLSP",
            dependencies: ["AxiomCore", "AxiomSyntax"],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "AxiomTerminal",
            dependencies: ["AxiomCore"],
            swiftSettings: strictSwiftSettings
        ),
        .executableTarget(
            name: "AxiomApp",
            dependencies: ["AxiomCore", "AxiomFS", "AxiomRender", "AxiomSyntax", "AxiomLSP", "AxiomTerminal"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AxiomCoreTests",
            dependencies: ["AxiomCore"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AxiomRenderTests",
            dependencies: ["AxiomRender", "AxiomCore", "AxiomFS", "AxiomSyntax", "AxiomLSP", "AxiomTerminal"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AxiomAppTests",
            dependencies: ["AxiomApp", "AxiomCore", "AxiomFS", "AxiomRender", "AxiomSyntax", "AxiomLSP", "AxiomTerminal"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AxiomFSTests",
            dependencies: ["AxiomFS", "AxiomCore"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AxiomSyntaxTests",
            dependencies: ["AxiomSyntax", "AxiomCore"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AxiomLSPTests",
            dependencies: ["AxiomLSP", "AxiomCore", "AxiomSyntax"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AxiomTerminalTests",
            dependencies: ["AxiomTerminal", "AxiomCore"],
            swiftSettings: strictSwiftSettings
        ),
    ]
)
