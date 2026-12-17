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

// The system the manifest is read on is the one built for. Asked here and not
// with a condition on a target, because a condition still has every package
// fetched: an app built in Xcode would download what only Linux links.
#if os(Linux)
let system = "PlatformLinux"
let packages: [Package.Dependency] = [
    // CryptoKit's interface where there is no CryptoKit.
    .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.2.0")
]
let systemTargets: [Target] = [
    // glibc and `/proc`; `zip`, `unzip` and GNU tar from the distribution.
    .target(name: "PlatformLinux", dependencies: [
        "PlatformInterface",
        "CZlib",
        .product(name: "Crypto", package: "swift-crypto"),
        .product(name: "CryptoExtras", package: "swift-crypto")
    ]),
    // The distribution's `libz`.
    .systemLibrary(name: "CZlib"),
    .testTarget(name: "PlatformLinuxTests", dependencies: ["PlatformLinux"])
]
#else
let system = "PlatformApple"
let packages: [Package.Dependency] = []
let systemTargets: [Target] = [
    // macOS: CryptoKit, libproc, Mach, and the tools the system ships.
    .target(name: "PlatformApple", dependencies: ["PlatformInterface"]),
    .testTarget(name: "PlatformAppleTests", dependencies: ["PlatformApple"])
]
#endif

let package = Package(
    name: "PlatformKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PlatformKit", targets: ["PlatformKit"])
    ],
    dependencies: packages,
    targets: systemTargets + [
        // The interface. Foundation only.
        .target(name: "PlatformInterface"),
        .target(name: "PlatformKit", dependencies: [
            "PlatformInterface",
            .target(name: system)
        ]),
        .testTarget(name: "PlatformKitTests", dependencies: ["PlatformKit"])
    ]
)
