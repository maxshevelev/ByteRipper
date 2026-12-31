import AgentKit
import DumpHost
import Foundation
import PlatformKit

/// What the Status page shows about the server itself
/// (`Design/SERVER_HEADLESS_PLAN.md` §8). The server fills it at each ask;
/// the console adds what it holds — the documents, the sessions — and the
/// memory, read at the same moment.
public struct ConsoleStatus: Sendable {
    public var version: String
    public var started: Date
    /// `host:port` of each listener, as bound.
    public var addresses: [String]
    public var serverNames: [String]
    public var roles: [String]
    public var store: String
    public var storeID: String?
    /// The Ghidra the role found — `11.2 at /Applications/ghidra_11.2_PUBLIC`
    /// — or why there is none; nil when Ghidra is not a role of this server.
    public var ghidra: String?
    public var socket: String
    public var tokensFile: String
    /// The type archives a module is opened with, each with whether it is
    /// here; empty when Ghidra is not a role of this server.
    public var typeArchives: [TypeArchive]

    public struct TypeArchive: Equatable, Sendable {
        public var name: String
        public var present: Bool
        /// What its absence means: `built when first needed`.
        public var absence: String

        public init(name: String, present: Bool, absence: String) {
            self.name = name
            self.present = present
            self.absence = absence
        }
    }

    public init(version: String, started: Date, addresses: [String], serverNames: [String], roles: [String],
                store: String, storeID: String?, ghidra: String?, socket: String, tokensFile: String,
                typeArchives: [TypeArchive] = []) {
        self.version = version
        self.started = started
        self.addresses = addresses
        self.serverNames = serverNames
        self.roles = roles
        self.store = store
        self.storeID = storeID
        self.ghidra = ghidra
        self.socket = socket
        self.tokensFile = tokensFile
        self.typeArchives = typeArchives
    }

    /// The resident memory of this process: what the snapshots, their trees
    /// and what those decompressed cost together (decision 11 measures it,
    /// it does not cap it).
    public static func residentBytes() -> UInt64? { Platform.residentBytes() }

    func json(limits: DumpLimits, sessions: Int, documents: (open: Int, missing: Int, bytes: UInt64),
              resources: JSONValue? = nil) -> JSONValue {
        var members: [String: JSONValue] = [
            "version": .string(version),
            "started": .string(Console.date(started)),
            "uptime": .count(Int(Date().timeIntervalSince(started))),
            "addresses": .array(addresses.map { .string($0) }),
            "server_names": .array(serverNames.map { .string($0) }),
            "roles": .array(roles.map { .string($0) }),
            "store": .string(store),
            "socket": .string(socket),
            "tokens_file": .string(tokensFile),
            "sessions": .count(sessions),
            "pid": .count(Int(ProcessInfo.processInfo.processIdentifier)),
            "limits": [
                "documents": .count(limits.documents),
                "open_bytes": .uint(limits.openBytes),
                "upload_bytes": .uint(limits.uploadBytes)
            ],
            "documents": [
                "open": .count(documents.open),
                "missing": .count(documents.missing),
                "bytes": .uint(documents.bytes)
            ]
        ]
        if !typeArchives.isEmpty {
            members["type_archives"] = .array(typeArchives.map {
                ["name": .string($0.name), "present": .bool($0.present), "absence": .string($0.absence)]
            })
        }
        if let storeID { members["store_id"] = .string(storeID) }
        if let ghidra { members["ghidra"] = .string(ghidra) }
        if let memory = Self.residentBytes() { members["memory"] = .uint(memory) }
        if let resources { members["resources"] = resources }
        return .object(members)
    }
}
