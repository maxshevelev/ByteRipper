// swift-tools-version: 5.9
//
//  ECRuntimeTables — the EC run-time data as the tables a detail list draws:
//  the values, and the event log a row per record.
//
//  A package of its own because two places show these tables and must show
//  them alike: the UEFI tree's EC run-time data node (a tool-module) and the
//  Code panel's Data tab (`CodeView`, a shared package). Neither may import the
//  other, so the one builder lives here, between the parser (`ECRuntimeData`)
//  and the table both draw with (`ToolModuleCore`'s `DetailTable`).
//

import PackageDescription

let package = Package(
    name: "ECRuntimeTables",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ECRuntimeTables", targets: ["ECRuntimeTables"])
    ],
    dependencies: [
        .package(path: "../ECRuntimeData"),
        .package(path: "../Localization"),
        .package(path: "../ToolModuleCore"),
        .package(path: "../TestWindowHiding"),
    ],
    targets: [
        .target(name: "ECRuntimeTables", dependencies: [
            .product(name: "ECRuntimeData", package: "ECRuntimeData"),
            .product(name: "Localization", package: "Localization"),
            .product(name: "ToolModuleCore", package: "ToolModuleCore")
        ]),
        .testTarget(name: "ECRuntimeTablesTests", dependencies: [
            "ECRuntimeTables",
            .product(name: "ECRuntimeData", package: "ECRuntimeData"),
            .product(name: "Localization", package: "Localization"),
            .product(name: "ToolModuleCore", package: "ToolModuleCore"),
            .product(name: "TestWindowHiding", package: "TestWindowHiding")
        ])
    ]
)
