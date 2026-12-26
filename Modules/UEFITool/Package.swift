// swift-tools-version: 5.9
//
//  UEFITool — the structure of a UEFI firmware image, read and shown.
//
//  The "structure browser" `Design/TOOL_MODULES_PLAN.md` named but did not
//  build. It stands on the same seam as the FIT tool-module and reads the same
//  shared parser: what it adds is a tree, a zone for the one node in focus, and
//  a detail that says what that node is. `Design/UEFI_STRUCTURE_TOOL.md`.
//
//  Two targets, as every tool-module has: the decisions, tested by `swift test`
//  over images built byte by byte, and the view over them.
//

import PackageDescription

let package = Package(
    name: "UEFITool",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "UEFITool", targets: ["UEFITool"])
    ],
    dependencies: [
        // What this says, as sentences with no translations: the pure half
        // runs in the analysis server too.
        .package(path: "../../Packages/LocalizedText"),
        // The glossary entry a row's term is keyed to, by its name.
        .package(path: "../../Packages/HelpIDs"),

        // How an offset or a size is written in hex: one copy for the app and
        // every tool-module, with no format string to read 32 bits of 64.
        .package(path: "../../Packages/HexText"),
        .package(path: "../../Packages/ToolModuleCore"),
        .package(path: "../../Packages/UEFIImage"),
        // The access rights' tables, which the ME Analyzer shows as well.
        .package(path: "../../Packages/DescriptorTables"),
        // What the module answers an agent with (`UEFIAgentQueries`,
        // Design/AGENT_PLAN.md).
        .package(path: "../../Packages/AgentKit"),
        // Lenovo's DMI store, read in the format's own terms for the rows the
        // parser makes of it.
        .package(path: "../../Packages/LenovoDMI"),
        // The byte pattern and its scan the find bar runs, for the search
        // through what the volumes and their compressed sections hold.
        .package(path: "../../Packages/BytePattern"),
        // The stored code analyses a module can have, and the index over them
        // that marks the tree.
        .package(path: "../../Packages/CodeAnalysis"),
        // An EC firmware image's identity as a module, and its facts for the
        // image row's popover: the same rules the analysis server opens it by.
        .package(path: "../../Packages/ECImage"),
        .package(path: "../../Packages/ECRuntimeData"),
        .package(path: "../../Packages/ECRuntimeTables"),
        // Only for the tests, to build a compressed section byte by byte.
        .package(path: "../../Packages/FirmwareCompression")
    ],
    targets: [
        .target(name: "UEFITool", dependencies: [
            .product(name: "DescriptorTables", package: "DescriptorTables"),
            .product(name: "HexText", package: "HexText"),
            .product(name: "LocalizedText", package: "LocalizedText"),
            .product(name: "HelpIDs", package: "HelpIDs"),
            .product(name: "ToolModuleCore", package: "ToolModuleCore"),
            .product(name: "UEFIImage", package: "UEFIImage"),
            .product(name: "AgentKit", package: "AgentKit"),
            .product(name: "LenovoDMI", package: "LenovoDMI"),
            .product(name: "BytePattern", package: "BytePattern"),
            .product(name: "CodeAnalysis", package: "CodeAnalysis"),
            .product(name: "ECImage", package: "ECImage"),
            .product(name: "ECRuntimeData", package: "ECRuntimeData"),
            .product(name: "ECRuntimeTables", package: "ECRuntimeTables")
        ]),
        .testTarget(name: "UEFIToolTests", dependencies: [
            "UEFITool",
            .product(name: "HelpIDs", package: "HelpIDs"),
            .product(name: "ToolModuleCore", package: "ToolModuleCore"),
            .product(name: "UEFIImage", package: "UEFIImage"),
            .product(name: "FirmwareCompressionTestSupport", package: "FirmwareCompression"),
            .product(name: "AgentKit", package: "AgentKit"),
            .product(name: "LenovoDMI", package: "LenovoDMI"),
            .product(name: "BytePattern", package: "BytePattern"),
            .product(name: "CodeAnalysis", package: "CodeAnalysis"),
            .product(name: "ECImage", package: "ECImage"),
            .product(name: "ECRuntimeData", package: "ECRuntimeData")
        ])
    ]
)

// The view, and what only it links: a Mac's. The analysis server reads the
// pure half on any system.
#if os(macOS)
package.products.append(.library(name: "UEFIToolUI", targets: ["UEFIToolUI"]))
package.dependencies += [
    // Every word this shows the user comes from the one catalogue the whole
    // app is translated in.
    .package(path: "../../Packages/Localization"),
    // The help book: a tool-module names the page its panel header's `?`
    // opens (`ToolModule.helpTopic`). The pure half only — the `?` itself and
    // the popover are drawn by the app and by `ToolModuleKit`.
    .package(path: "../../Packages/HelpBook"),
    .package(path: "../../Packages/ALSplitView"),
    // The `?` button, the per-term popover and `ControlHelp` — the one way
    // a control says what it does.
    .package(path: "../../Packages/HelpUI"),
    .package(path: "../../Packages/ToolModuleKit"),
    // The usage statistics: which of the panel's controls are used
    // (`Design/ANALYTICS.md`, `tool_action`). The events only, no SDK.
    .package(path: "../../Packages/Analytics"),
    .package(path: "../../Packages/AppPalette"),
    .package(path: "../../Packages/UEFIContentSource"),
    // The codec a part the panel opens goes back into the image through.
    .package(path: "../../Packages/PartCodec"),
    .package(path: "../../Packages/FreshData"),
    // The ME branch of the structure tree: the engine's model and the
    // shared presentation over it (Design/ME_REGION_IN_UEFI_TREE_PLAN.md).
    .package(path: "../../Packages/MEFirmware"),
    .package(path: "../../Packages/MEPresentation"),
    // The region's bytes and the reads over them — the same reading the ME
    // Analyzer makes, shared rather than written out twice.
    .package(path: "../../Packages/MEReads")
]
package.targets.append(
    .target(name: "UEFIToolUI", dependencies: [
        .product(name: "Analytics", package: "Analytics"),
        .product(name: "HexText", package: "HexText"),
        .product(name: "HelpUI", package: "HelpUI"),
        .product(name: "Localization", package: "Localization"),
        .product(name: "LocalizedText", package: "LocalizedText"),
        .product(name: "HelpBook", package: "HelpBook"),
        .product(name: "HelpIDs", package: "HelpIDs"),
        .product(name: "FreshData", package: "FreshData"),
        .product(name: "AppPalette", package: "AppPalette"),
        "UEFITool",
        .product(name: "ALSplitView", package: "ALSplitView"),
        .product(name: "ToolModuleCore", package: "ToolModuleCore"),
        .product(name: "ToolModuleKit", package: "ToolModuleKit"),
        .product(name: "UEFIImage", package: "UEFIImage"),
        .product(name: "UEFIContentSource", package: "UEFIContentSource"),
        .product(name: "PartCodec", package: "PartCodec"),
        .product(name: "MEFirmware", package: "MEFirmware"),
        .product(name: "MEPresentation", package: "MEPresentation"),
        .product(name: "MEReads", package: "MEReads"),
        .product(name: "AgentKit", package: "AgentKit"),
        .product(name: "LenovoDMI", package: "LenovoDMI"),
        .product(name: "BytePattern", package: "BytePattern"),
        .product(name: "CodeAnalysis", package: "CodeAnalysis"),
        .product(name: "ECImage", package: "ECImage"),
        .product(name: "ECRuntimeData", package: "ECRuntimeData"),
        .product(name: "ECRuntimeTables", package: "ECRuntimeTables")
    ])
)
// Whether the book holds every term the module names is asked where the book is.
package.targets.first { $0.name == "UEFIToolTests" }?.dependencies.append(.product(name: "HelpBook", package: "HelpBook"))
#endif
