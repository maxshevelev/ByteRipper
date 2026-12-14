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

let package = Package(
    name: "HTTPService",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HTTPService", targets: ["HTTPService"])
    ],
    targets: [
        // The interface between the server and the sockets.
        .target(name: "HTTPTransport"),
        // macOS: Network.framework.
        .target(name: "HTTPTransportNetwork", dependencies: ["HTTPTransport"]),
        .target(name: "HTTPService", dependencies: [
            "HTTPTransport",
            .target(name: "HTTPTransportNetwork", condition: .when(platforms: [.macOS]))
        ]),
        .testTarget(name: "HTTPServiceTests", dependencies: ["HTTPService"])
    ]
)
