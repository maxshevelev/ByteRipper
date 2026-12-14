// swift-tools-version: 5.9
//
//  HelpUI — the help, on screen: the window, the `?` button and the popover a
//  panel shows for one term.
//
//  Apart from `HelpBook` because that one is pure and this one draws, and the
//  split is what lets the book's own tests prove that every link in the content
//  resolves without a window server. A package of its own rather than a folder
//  in the app, because the `?` beside a firmware panel's detail list is drawn
//  by a tool-module — and a tool-module may not import the app.
//
import PackageDescription

let package = Package(
    name: "HelpUI",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "HelpUI", targets: ["HelpUI"])
    ],
    dependencies: [
        // Every word this shows the user comes from the one catalogue the
        // whole app is translated in.
        .package(path: "../Localization"),
        .package(path: "../LocalizedText"),
        .package(path: "../HelpBook"),
        .package(path: "../HelpIDs"),
        .package(path: "../AppPalette"),
        .package(path: "../ALSplitView"),
        // Which pages are read and how they are reached is counted
        // (`Design/ANALYTICS.md`): the events, not the SDK.
        .package(path: "../Analytics"),
        // A test that opens the help window keeps it off the screen.
        .package(path: "../TestWindowHiding")
    ],
    targets: [
        .target(name: "HelpUI", dependencies: [
            .product(name: "Localization", package: "Localization"),
            .product(name: "LocalizedText", package: "LocalizedText"),
            .product(name: "HelpBook", package: "HelpBook"),
            .product(name: "HelpIDs", package: "HelpIDs"),
            .product(name: "AppPalette", package: "AppPalette"),
            .product(name: "ALSplitView", package: "ALSplitView"),
            .product(name: "Analytics", package: "Analytics")
        ]),
        .testTarget(name: "HelpUITests", dependencies: [
            "HelpUI",
            .product(name: "HelpBook", package: "HelpBook"),
            .product(name: "HelpIDs", package: "HelpIDs"),
            .product(name: "Analytics", package: "Analytics"),
            .product(name: "TestWindowHiding", package: "TestWindowHiding")
        ])
    ]
)
