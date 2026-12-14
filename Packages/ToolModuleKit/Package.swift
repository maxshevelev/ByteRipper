// swift-tools-version: 5.9
//
//  ToolModuleKit — the whole of what a tool-module and the app agree on. The
//  half that draws nothing is `ToolModuleCore`, re-exported here.
//
//  Both sides import this and nothing else of each other's: a tool-module never
//  sees `ByteRipperApp` or `ByteRipperCore`, and the app never sees a
//  tool-module's tree, its parse or its diagnostics. `Design/TOOL_MODULES_PLAN.md`
//  says why — making the app's core a public API is a price with no return.
//

import PackageDescription

let package = Package(
    name: "ToolModuleKit",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ToolModuleKit", targets: ["ToolModuleKit"])
    ],
    // The app's colours. This draws — the tables here put a marker beside a
    // value — and a marker's colour is a meaning, so it comes from the palette
    // rather than from a system colour picked by hand.
    //
    // The help book, for the one thing the seam carries about it: which page a
    // tool-module's panel header offers. A `HelpTopicID` rather than a bare
    // string, so a panel pointing at a page that does not exist is a
    // compile-time name and a test failure in the book rather than an empty
    // window on a bench. The pure half only — nothing here draws the help.
    dependencies: [
        .package(path: "../ToolModuleCore"),
        // Every word this shows the user comes from the one catalogue the
        // whole app is translated in.
        .package(path: "../Localization"),
        .package(path: "../LocalizedText"),
        .package(path: "../AppPalette"),
        .package(path: "../HelpBook"),
        .package(path: "../HelpIDs"),
        // The `?` the shared detail list carries for the row in focus, and the
        // popover it opens. Here rather than in each panel so that "what is
        // this row" is the same button in the same corner in both of them —
        // the argument that put the row-marks legend here too.
        .package(path: "../HelpUI"),
        // The splitter a panel's detail pane folds in while the detail is
        // shown in its large view (`ToolDetailPane`), on the splitter's own
        // animation clock.
        .package(path: "../ALSplitView"),
        // The shape of an agent's tool (`ToolAgent.swift`): what a
        // tool-module answers an agent with, declared on the seam so the app
        // can list it without knowing the module (`Design/AGENT_PLAN.md`).
        .package(path: "../AgentKit"),
        // What a part panel's bytes are to the file's: the seam hands a
        // codec over when a tool-module opens a part.
        .package(path: "../PartCodec"),
        // The pattern a search the host asks for comes back as
        // (`ToolPatternQuery`): the scan's own type, so a tool-module runs it
        // without knowing how the host parsed the field.
        .package(path: "../BytePattern"),
        // The stored analysis a tool-module hands the host to open beside a
        // module's bytes (`CodePartOpening`).
        .package(path: "../CodeAnalysis"),
        // Only the tests below: they put windows on the screen, and this makes
        // them invisible while keeping them windows.
        .package(path: "../TestWindowHiding")
    ],
    targets: [
        .target(name: "ToolModuleKit",
                dependencies: [
                    .product(name: "ToolModuleCore", package: "ToolModuleCore"),
                    .product(name: "Localization", package: "Localization"),
                    .product(name: "LocalizedText", package: "LocalizedText"),
                    .product(name: "AppPalette", package: "AppPalette"),
                    .product(name: "HelpBook", package: "HelpBook"),
                    .product(name: "HelpIDs", package: "HelpIDs"),
                    .product(name: "HelpUI", package: "HelpUI"),
                    .product(name: "ALSplitView", package: "ALSplitView"),
                    .product(name: "AgentKit", package: "AgentKit"),
                    .product(name: "PartCodec", package: "PartCodec"),
                    .product(name: "BytePattern", package: "BytePattern"),
                    .product(name: "CodeAnalysis", package: "CodeAnalysis")
                ]),
        .testTarget(
            name: "ToolModuleKitTests",
            // Everything the target under test links, declared again: a
            // `@testable` import re-typechecks the module's interface, and a
            // product it can see but this cannot is an error only `swift test`
            // reports (measured — `swift build` was green).
            dependencies: [
                "ToolModuleKit",
                .product(name: "ToolModuleCore", package: "ToolModuleCore"),
                .product(name: "HelpBook", package: "HelpBook"),
                .product(name: "HelpIDs", package: "HelpIDs"),
                .product(name: "HelpUI", package: "HelpUI"),
                .product(name: "Localization", package: "Localization"),
                .product(name: "LocalizedText", package: "LocalizedText"),
                .product(name: "ALSplitView", package: "ALSplitView"),
                .product(name: "AgentKit", package: "AgentKit"),
                .product(name: "PartCodec", package: "PartCodec"),
                .product(name: "BytePattern", package: "BytePattern"),
                .product(name: "CodeAnalysis", package: "CodeAnalysis"),
                .product(name: "TestWindowHiding", package: "TestWindowHiding")
            ]
        )
    ]
)
