// swift-tools-version: 5.9
// CodeView: the code pane a module's stored analysis is read in. AppKit, beside
// the module bytes in a fragment panel; the model and the store are in
// CodeAnalysis. A package of its own because the pane is not a tool-module's
// left strip: it takes the content width, and a later reader can use it without
// the UEFI tree.
import PackageDescription

let package = Package(
    name: "CodeView",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CodeView", targets: ["CodeView"])
    ],
    dependencies: [
        .package(path: "../ALSplitView"),
        .package(path: "../AnalysisProfiles"),
        .package(path: "../AppPalette"),
        .package(path: "../CodeAnalysis"),
        // An EC chip read's run-time data, shown beside the flash data area
        // rows of the Data tab.
        .package(path: "../ECRuntimeData"),
        .package(path: "../ECRuntimeTables"),
        .package(path: "../Find"),
        .package(path: "../HelpBook"),
        .package(path: "../HelpIDs"),
        .package(path: "../HelpUI"),
        .package(path: "../Localization"),
        .package(path: "../LocalizedText"),
        .package(path: "../ToolModuleCore"),
        .package(path: "../ToolModuleKit"),
        // Only the tests below: they put windows on the screen, and this makes
        // them invisible while keeping them windows.
        .package(path: "../TestWindowHiding")
    ],
    targets: [
        .target(name: "CodeView", dependencies: [
            .product(name: "ALSplitView", package: "ALSplitView"),
            .product(name: "AnalysisProfiles", package: "AnalysisProfiles"),
            .product(name: "AppPalette", package: "AppPalette"),
            .product(name: "CodeAnalysis", package: "CodeAnalysis"),
            .product(name: "ECRuntimeData", package: "ECRuntimeData"),
            .product(name: "ECRuntimeTables", package: "ECRuntimeTables"),
            .product(name: "Find", package: "Find"),
            .product(name: "HelpBook", package: "HelpBook"),
            .product(name: "HelpIDs", package: "HelpIDs"),
            .product(name: "HelpUI", package: "HelpUI"),
            .product(name: "Localization", package: "Localization"),
            .product(name: "LocalizedText", package: "LocalizedText"),
            .product(name: "ToolModuleCore", package: "ToolModuleCore"),
            .product(name: "ToolModuleKit", package: "ToolModuleKit")
        ]),
        .testTarget(name: "CodeViewTests", dependencies: [
            "CodeView",
            .product(name: "ALSplitView", package: "ALSplitView"),
            .product(name: "AnalysisProfiles", package: "AnalysisProfiles"),
            .product(name: "CodeAnalysis", package: "CodeAnalysis"),
            .product(name: "ECRuntimeData", package: "ECRuntimeData"),
            .product(name: "Find", package: "Find"),
            .product(name: "HelpBook", package: "HelpBook"),
            .product(name: "HelpIDs", package: "HelpIDs"),
            .product(name: "HelpUI", package: "HelpUI"),
            .product(name: "Localization", package: "Localization"),
            .product(name: "LocalizedText", package: "LocalizedText"),
            .product(name: "ToolModuleKit", package: "ToolModuleKit"),
            .product(name: "TestWindowHiding", package: "TestWindowHiding")
        ])
    ]
)
