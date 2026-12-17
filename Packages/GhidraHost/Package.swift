// swift-tools-version: 5.9
//
//  GhidraHost — the Ghidra owners of `Design/GHIDRA_SHARED_PLAN.md`, hosted
//  from Swift (`Design/SERVER_PLAN.md` §6): the Ghidra and JDK install, the
//  owner built for it, each module's kept project, the owner processes, the
//  write lease and the publish into a store. A package of its own because two
//  hosts run it — `byteripper-server` and, for a desktop, the app — and
//  neither may be the other's dependency. The agent's tools over it are here
//  too (`GhidraTools`, on AgentKit), so both hosts serve the same tools. It speaks to an owner over loopback
//  HTTP and never links Ghidra; the owner itself is Java, inside Ghidra's JVM.
//
import PackageDescription

let package = Package(
    name: "GhidraHost",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GhidraHost", targets: ["GhidraHost"])
    ],
    dependencies: [
        // Hashes, processes and what else differs between systems.
        .package(path: "../PlatformKit"),
        .package(path: "../CodeAnalysis"),
        .package(path: "../AnalysisProfiles"),
        // The review board, the reports about the tools and the event log.
        .package(path: "../ServerDatabase"),
        .package(path: "../AgentKit"),
        // An EC firmware image opened as a module: its identity, extent and
        // the layout the EC pass names.
        .package(path: "../ECImage")
    ],
    targets: [
        .target(name: "GhidraHost", dependencies: [
            .product(name: "PlatformKit", package: "PlatformKit"),
            .product(name: "ServerDatabase", package: "ServerDatabase"),
            .product(name: "CodeAnalysis", package: "CodeAnalysis"),
            .product(name: "AnalysisProfiles", package: "AnalysisProfiles"),
            .product(name: "AgentKit", package: "AgentKit"),
            .product(name: "ECImage", package: "ECImage")
        ]),
        .testTarget(name: "GhidraHostTests", dependencies: [
            .product(name: "PlatformKit", package: "PlatformKit"),
            .product(name: "ServerDatabase", package: "ServerDatabase"),
            "GhidraHost",
            .product(name: "CodeAnalysis", package: "CodeAnalysis"),
            .product(name: "AgentKit", package: "AgentKit"),
            .product(name: "ECImage", package: "ECImage")
        ])
    ]
)
