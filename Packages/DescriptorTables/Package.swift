// swift-tools-version: 5.9
//
//  DescriptorTables — the access rights of a flash descriptor, as tables.
//
//  Two panels show them: the UEFI Structure in the descriptor's detail, and the
//  ME Analyzer once Unlock FD has opened them. A package of its own because a
//  tool-module may not depend on another, and neither `UEFIImage`, which reads
//  the descriptor, nor `ToolModuleCore`, which has the table, knows the other.
//
import PackageDescription

let package = Package(
    name: "DescriptorTables",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "DescriptorTables", targets: ["DescriptorTables"])
    ],
    dependencies: [
        .package(path: "../LocalizedText"),
        .package(path: "../ToolModuleCore"),
        .package(path: "../UEFIImage")
    ],
    targets: [
        .target(name: "DescriptorTables", dependencies: [
            .product(name: "LocalizedText", package: "LocalizedText"),
            .product(name: "ToolModuleCore", package: "ToolModuleCore"),
            .product(name: "UEFIImage", package: "UEFIImage")
        ]),
        .testTarget(name: "DescriptorTablesTests", dependencies: [
            "DescriptorTables",
            .product(name: "LocalizedText", package: "LocalizedText"),
            .product(name: "ToolModuleCore", package: "ToolModuleCore"),
            .product(name: "UEFIImage", package: "UEFIImage")
        ])
    ]
)
