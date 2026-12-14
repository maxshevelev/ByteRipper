// swift-tools-version: 5.9
//
//  ECRuntimeData — what an embedded controller wrote in its own flash, read
//  from a dump of the controller's chip with no analysis at all.
//
//  A package of its own: the format was learnt by reviewing the firmware, and
//  what the review learnt is written down here as a deterministic parser, so
//  that the boxed app — which has no analysis server — reads the same values
//  a reviewer would. The UEFI tree cuts the chip read by it and the detail
//  shows its values; neither knows a byte of the format. Pure Swift over the
//  read's bytes; every rule is pinned by `swift test`.
//

import PackageDescription

let package = Package(
    name: "ECRuntimeData",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ECRuntimeData", targets: ["ECRuntimeData"])
    ],
    dependencies: [
        .package(path: "../ECImage"),
        .package(path: "../LocalizedText"),
    ],
    targets: [
        .target(name: "ECRuntimeData", dependencies: [
            .product(name: "ECImage", package: "ECImage"),
            .product(name: "LocalizedText", package: "LocalizedText")
        ]),
        .testTarget(name: "ECRuntimeDataTests", dependencies: [
            "ECRuntimeData",
            .product(name: "ECImage", package: "ECImage"),
            .product(name: "LocalizedText", package: "LocalizedText")
        ])
    ]
)
