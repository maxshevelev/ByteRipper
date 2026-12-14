// swift-tools-version: 5.9
//
//  ToolModuleCore — the half of the seam between a tool-module and the app
//  that draws nothing: the bytes a module reads, the questions it answers an
//  agent, its transactions, zones, tables and marks.
//
//  A package of its own because more than the app stands on it: the analysis
//  server answers the same questions with no screen, and is to be built where
//  there is no AppKit. `ToolModuleKit` is the other half — sessions, views and
//  how each of these is drawn — and re-exports this one. A module's pure target
//  links this package; its UI target links `ToolModuleKit`.
//

import PackageDescription

let package = Package(
    name: "ToolModuleCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ToolModuleCore", targets: ["ToolModuleCore"])
    ],
    dependencies: [
        // Every word this shows the user comes from the one catalogue the
        // whole app is translated in.
        .package(path: "../LocalizedText"),
        // The shape of an agent's tool (`ToolAgent.swift`).
        .package(path: "../AgentKit"),
        // What a part panel's bytes are to the file's (`CodePartOpening`).
        .package(path: "../PartCodec"),
        // The stored analysis opened beside a module's bytes, and the origin a
        // row's marks name.
        .package(path: "../CodeAnalysis")
    ],
    targets: [
        .target(name: "ToolModuleCore", dependencies: [
            .product(name: "LocalizedText", package: "LocalizedText"),
            .product(name: "AgentKit", package: "AgentKit"),
            .product(name: "PartCodec", package: "PartCodec"),
            .product(name: "CodeAnalysis", package: "CodeAnalysis")
        ]),
        .testTarget(name: "ToolModuleCoreTests", dependencies: [
            "ToolModuleCore",
            .product(name: "LocalizedText", package: "LocalizedText"),
            .product(name: "AgentKit", package: "AgentKit"),
            .product(name: "PartCodec", package: "PartCodec"),
            .product(name: "CodeAnalysis", package: "CodeAnalysis")
        ])
    ]
)
