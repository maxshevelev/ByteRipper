// swift-tools-version: 5.9
//
//  ServerDatabase — the analysis server's SQLite file: opening it, its schema's
//  steps, statements and transactions (`Design/SERVER_ACCOUNTS.md` §1). A
//  package of its own because the accounts and the review books, which live in
//  different packages, keep their records in one database. The system's own
//  library: nothing is fetched.
//
import PackageDescription

let package = Package(
    name: "ServerDatabase",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ServerDatabase", targets: ["ServerDatabase"])
    ],
    targets: [
        // The system's `libsqlite3`, macOS's or the distribution's.
        .systemLibrary(name: "CSQLite"),
        .target(name: "ServerDatabase", dependencies: ["CSQLite"]),
        .testTarget(name: "ServerDatabaseTests", dependencies: ["ServerDatabase"])
    ]
)
