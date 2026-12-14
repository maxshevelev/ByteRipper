// swift-tools-version: 5.9
//
//  HTTPService — the small HTTP/1.1 server `byteripper-server` listens with:
//  a listener, requests read by length, routes by method and path, a bearer
//  token, and a long poll. A package of its own because the server's roles
//  (`CASService`, the Ghidra host) each register routes on it and must not
//  depend on one another, and because the app never links it.
//
//  The sockets are a transport's (`HTTPTransport`), one target per system, and
//  the build links the one for the system it is built for. On macOS that is
//  Network.framework. What the server needs above them is a few hundred lines,
//  written here and the same everywhere (`Design/SERVER_PLAN.md` §9).
//
import PackageDescription

// The system the manifest is read on is the one built for; see PlatformKit's
// for why it is asked here.
#if os(Linux)
let transport = "HTTPTransportNIO"
let packages: [Package.Dependency] = [
    .package(url: "https://github.com/apple/swift-nio.git", exact: "2.106.0")
]
let transportTarget: Target = .target(name: "HTTPTransportNIO", dependencies: [
    "HTTPTransport",
    .product(name: "NIOCore", package: "swift-nio"),
    .product(name: "NIOPosix", package: "swift-nio")
])
#else
let transport = "HTTPTransportNetwork"
let packages: [Package.Dependency] = []
let transportTarget: Target = .target(name: "HTTPTransportNetwork", dependencies: ["HTTPTransport"])
#endif

let package = Package(
    name: "HTTPService",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HTTPService", targets: ["HTTPService"])
    ],
    dependencies: packages + [
        // The tests alone, for a socket of their own.
        .package(path: "../PlatformKit")
    ],
    targets: [
        // The interface between the server and the sockets.
        .target(name: "HTTPTransport"),
        // Network.framework on macOS, SwiftNIO on Linux.
        transportTarget,
        .target(name: "HTTPService", dependencies: [
            "HTTPTransport",
            .target(name: transport)
        ]),
        .testTarget(name: "HTTPServiceTests", dependencies: [
            "HTTPService",
            .product(name: "PlatformKit", package: "PlatformKit")
        ])
    ]
)
