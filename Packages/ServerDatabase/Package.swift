// swift-tools-version: 5.9
//
//  ServerDatabase — the analysis server's SQLite file: opening it, its schema's
//  steps, statements and transactions (`Design/SERVER_ACCOUNTS.md` §1). A
//  package of its own because the accounts and the review books, which live in
//  different packages, keep their records in one database. The system's own
//  library: nothing is fetched.
//
import PackageDescription

#if os(Linux)
let system: [Target] = [
    // The distribution's `libsqlite3`.
    .systemLibrary(name: "CSQLite")
]
let systemDependencies: [Target.Dependency] = ["CSQLite"]
#else
let system: [Target] = []
let systemDependencies: [Target.Dependency] = []
#endif

let package = Package(
    name: "ServerDatabase",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ServerDatabase", targets: ["ServerDatabase"])
    ],
    targets: system + [
        .target(name: "ServerDatabase", dependencies: systemDependencies),
        .testTarget(name: "ServerDatabaseTests", dependencies: ["ServerDatabase"])
    ]
)
