// swift-tools-version: 5.9
//
//  PlatformKit — what the shared code asks of the system it runs on and no
//  portable library answers: hashes, processes, the Trash, project archives,
//  where a JDK is.
//
//  A package of its own so that the code the app and the analysis server share
//  has one place to ask and holds no platform of its own. `PlatformServices`
//  says what there is to ask; each platform answers in a target of its own, and
//  the build links the one for the system it is built for (`Platform`).
//

import PackageDescription

let package = Package(
    name: "PlatformKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PlatformKit", targets: ["PlatformKit"])
    ],
    targets: [
        // The interface. Foundation only.
        .target(name: "PlatformInterface"),
        // macOS: CryptoKit, libproc, Mach, and the tools the system ships.
        .target(name: "PlatformApple", dependencies: ["PlatformInterface"]),
        .target(name: "PlatformKit", dependencies: [
            "PlatformInterface",
            .target(name: "PlatformApple", condition: .when(platforms: [.macOS]))
        ]),
        .testTarget(name: "PlatformKitTests", dependencies: ["PlatformKit"]),
        .testTarget(name: "PlatformAppleTests", dependencies: ["PlatformApple"])
    ]
)
