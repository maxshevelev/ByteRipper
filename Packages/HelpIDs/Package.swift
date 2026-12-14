// swift-tools-version: 5.9
//
//  HelpIDs — the names of the help book's pages and terms.
//
//  A package of its own because a tool-module's pure half says which term a row
//  is about, and that half runs in the analysis server, where there is no book
//  to open. The pages are `HelpBook`'s.
//
import PackageDescription

let package = Package(
    name: "HelpIDs",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "HelpIDs", targets: ["HelpIDs"])
    ],
    targets: [
        .target(name: "HelpIDs")
    ]
)
