import CodeAnalysis
import DumpHost
import Foundation
import ServerSite
import GhidraHost
import PlatformKit
import ServerAuth

/// What `byteripper-server` was asked to do, read from its arguments.
public enum ServerCommand: Equatable {
    case serve(ServerConfiguration)
    /// Make, list, rotate or revoke a token.
    case token(TokenCommand)
    /// List the console's accounts, or give one a temporary password.
    case account(AccountCommand)
    /// The stdio↔socket bridge an agent's client launches. No role is
    /// started: the process only copies bytes (`ServerRelay`).
    case relay(path: String)
    /// The project folders packed into the store's private part, each for the
    /// revision it published; without `apply`, the list of what would be.
    case packProjects(ServerConfiguration, apply: Bool)
    case help

    public static let usage = """
        usage: byteripper-server [serve] [--cas] [--ghidra] [--listen <host>:<port>]
                                 [--server-name <name>] [--store <dir>] [--tokens <file>]
                                 [--support <dir>] [--max-documents <n>] [--remote-mcp]
                                 [--max-open-bytes <n>] [--max-upload-bytes <n>] [--mcp-socket <path>]
                                 [--public-socket <path>] [--public-origin <https://name>]
                                 [--ghidra-home <dir>] [--ghidra-scripts <dir>] [--projects <dir>] [--idle <s>] [--max-owners <n>]
               byteripper-server token add --name <name> [--rights <right,…> | --preset <reader|app|agent|admin>]
               byteripper-server token list | rotate <id|name> | revoke <id|name>
               byteripper-server account list | password <login>
               byteripper-server relay [--mcp-socket <path>]
               byteripper-server pack-projects [--apply] [--store <dir>] [--projects <dir>]
                                 [--ghidra-home <dir>] [--ghidra-scripts <dir>]

        \(TokenCommand.usage)

        \(AccountCommand.usage)

          --cas           serve the store alone; the store is served either way,
                          and with neither --cas nor --ghidra both roles are on
          --ghidra        host the Ghidra owners
          --listen        an address to listen on, 127.0.0.1:8765 by default;
                          repeat it for several (loopback for this Mac's own
                          app, the tailnet address for the others). A `listen`
                          list in the configuration file is kept, and a flag
                          adds to it rather than replacing it
          --store         the store's directory, Analysis in the server's folder
                          by default — not the app's: the app on this Mac keeps
                          its own, and reaches this one only through the server
          --tokens        where an earlier build kept its tokens, tokens.json in
                          the server's folder by default: server.db beside it
                          holds the accounts and tokens, and takes the file's
                          in once; every address needs a token
          --support       the server's own folder — server.db,
                          mcp.sock, documents.json and Uploads in one place,
                          as an installed copy keeps them; --tokens and
                          --mcp-socket still win
          --ghidra-home   the Ghidra install; GHIDRA_HOME or the newest found
          --ghidra-scripts
                          the folder of the Ghidra scripts, `owner/` and
                          `scripts/`; the `ghidra` folder beside the binary by
                          default, else the checkout this build came from
          --projects      the modules' kept projects, GhidraProjects in the
                          server's folder by default
          --idle          seconds an owner waits for a call before it saves and
                          exits, 1800 by default
          --max-owners    the most owners that run at once, 4 by default: a
                          module that needs one stops an idle owner, those of
                          modules nobody has in work first
          --server-name   a name the console answers under besides the listen
                          addresses — a LAN or tailnet name; repeat it for
                          several. A browser that reached the server under any
                          other name is refused
          --remote-mcp    serve /mcp, the MCP over HTTP for an agent with an
                          `agent` token, to other machines too; without it
                          /mcp answers this machine only
          --max-documents open documents at once, 8 by default
          --max-open-bytes
                          bytes of open documents together, 512 MiB by default
          --max-upload-bytes
                          the most one upload may be, 256 MiB by default
          --mcp-socket    the local MCP's socket, mcp.sock in the server's
                          folder by default
          --public-socket the public entrance's socket, for the proxy that faces
                          the internet: an account's token reads there, and
                          nothing else is served. None by default. It begins
                          closed, until an administrator opens it at the console.
                          Not finished: it is not to face anybody yet
          --public-origin the address people reach that entrance at, written
                          https://name: with it the entrance also serves the
                          site where they see to their own account
          --config        a configuration file — ~/.byteripper-server.json by
                          default — read before the flags, which still win
          --no-config     read no configuration file

          ~/.byteripper-server.json takes the flags above as its keys — support,
          store, projects, ghidraHome, ghidraScripts, tokens, mcpSocket,
          publicSocket, publicOrigin, serverName, listen, idle, remoteMCP, maxDocuments, maxOpenBytes,
          maxUploadBytes — paths as strings, lists as arrays, sizes as numbers
          or "512 MiB"; serverName is a name or a list of names.

          relay           copy MCP between stdin/stdout and the local socket,
                          for an agent's client; it starts none of the roles.
                          The socket is --mcp-socket, else
                          $BYTERIPPER_SERVER_SOCKET, else the default
        """

    /// What a setting of an earlier build that named folders of dumps is told:
    /// a dump is uploaded in the console, and no path of the server's disk is
    /// opened.
    static func noDumpRoots(_ setting: String) -> String {
        "\(setting) is not a setting of the server: a dump is uploaded in the console, "
            + "and the server opens no folder of dumps; remove it"
    }

    public struct Failure: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    /// A byte count: plain, or with KiB, MiB or GiB after it.
    static func bytes(_ flag: String, _ text: String) throws -> UInt64 {
        let units: [(String, UInt64)] = [("KiB", 1 << 10), ("MiB", 1 << 20), ("GiB", 1 << 30)]
        for (suffix, scale) in units where text.hasSuffix(suffix) {
            guard let value = UInt64(text.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)) else {
                throw Failure(description: "\(flag) takes a size, not \(text)")
            }
            return value * scale
        }
        guard let value = UInt64(text) else { throw Failure(description: "\(flag) takes a size, not \(text)") }
        return value
    }

    static func origin(_ text: String) throws -> String {
        guard let origin = Site.origin(text) else {
            throw Failure(description: "the public origin is https://name in small letters, with no path, not \(text)")
        }
        return origin
    }

    /// `host:port`, with an IPv6 host in brackets.
    static func listen(_ address: String) throws -> ServerConfiguration.Listen {
        guard let colon = address.lastIndex(of: ":"),
              let port = UInt16(address[address.index(after: colon)...]) else {
            throw Failure(description: "--listen takes <host>:<port>, not \(address)")
        }
        return ServerConfiguration.Listen(
            host: String(address[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
            port: port)
    }

    public static func parse(_ arguments: [String],
                             home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> ServerCommand {
        var rest = arguments[...]
        var verb = "serve"
        if let first = rest.first, !first.hasPrefix("-") {
            verb = first
            rest = rest.dropFirst()
        }
        // `--config` and `--no-config` may stand anywhere on the line, so
        // they are read first, and the loop below only steps over them.
        var configFile: URL? = ServerConfiguration.defaultFile(in: home)
        var lineSupport: URL?
        var scan = rest[...]
        while let flag = scan.popFirst() {
            switch flag {
            case "--config":
                guard let next = scan.popFirst() else { throw Failure(description: "--config needs a file") }
                configFile = URL(fileURLWithPath: (next as NSString).expandingTildeInPath)
            case "--no-config":
                configFile = nil
            case "--support":
                guard let next = scan.popFirst() else { throw Failure(description: "--support needs a folder") }
                lineSupport = URL(fileURLWithPath: (next as NSString).expandingTildeInPath)
            case "--help", "-h":
                return .help
            default:
                break
            }
        }
        var fromFile = ServerConfiguration()
        if let configFile {
            if FileManager.default.fileExists(atPath: configFile.path) {
                try ServerConfiguration.load(configFile, into: &fromFile)
            } else if configFile != ServerConfiguration.defaultFile(in: home) {
                throw Failure(description: "\(configFile.path) is not there")
            }
        }
        // `--support` stands for every verb: `token` and `relay` read their
        // file and socket from the folder too. The serve loop applies it
        // again with what its own flags name; both give the same result.
        if let lineSupport {
            fromFile.useFolder(lineSupport, tokens: fromFile.tokensFromFile,
                               socket: fromFile.socketFromFile)
        }
        func value(_ flag: String) throws -> String {
            guard let next = rest.first, !next.hasPrefix("--") else {
                throw Failure(description: "\(flag) needs a value")
            }
            rest = rest.dropFirst()
            return next
        }
        // A path a shell would have expanded, and `~/x` written in quotes.
        func path(_ flag: String) throws -> URL {
            URL(fileURLWithPath: (try value(flag) as NSString).expandingTildeInPath)
        }
        switch verb {
        case "help":
            return .help
        case "relay":
            var socket = ProcessInfo.processInfo.environment["BYTERIPPER_SERVER_SOCKET"]
                .map { URL(fileURLWithPath: $0) } ?? fromFile.mcpSocket
            while let flag = rest.popFirst() {
                switch flag {
                case "--mcp-socket": socket = try path(flag)
                case "--support": _ = try value(flag)   // read before the loop
                case "--config": _ = try value(flag)   // read before the loop
                case "--no-config": break
                case "--help", "-h": return .help
                default: throw Failure(description: "relay does not take \(flag)")
                }
            }
            return .relay(path: socket.path)
        case "token":
            do {
                return .token(try TokenCommand.parse(Array(rest), defaultFile: fromFile.tokensFile))
            } catch let failure as TokenCommand.Failure {
                throw Failure(description: failure.description)
            }
        case "account":
            do {
                return .account(try AccountCommand.parse(Array(rest),
                                                         folder: fromFile.tokensFile.deletingLastPathComponent()))
            } catch let failure as TokenCommand.Failure {
                throw Failure(description: failure.description)
            }
        case "pack-projects":
            var configuration = fromFile
            var apply = false
            while let flag = rest.popFirst() {
                switch flag {
                case "--apply": apply = true
                case "--store": configuration.store = try path(flag)
                case "--projects": configuration.projects = try path(flag)
                case "--ghidra-home": configuration.ghidraHome = try path(flag)
                case "--ghidra-scripts": configuration.ghidraScripts = try path(flag)
                case "--support": _ = try value(flag)   // read before the loop
                case "--config": _ = try value(flag)   // read before the loop
                case "--no-config": break
                case "--help", "-h": return .help
                default: throw Failure(description: "pack-projects does not take \(flag)")
                }
            }
            return .packProjects(configuration, apply: apply)
        case "serve":
            var configuration = fromFile
            var roles: Set<ServerConfiguration.Role> = []
            var listens: [ServerConfiguration.Listen] = []
            var support: URL?
            var tokensGiven = false
            var socketGiven = false
            while let flag = rest.popFirst() {
                switch flag {
                case "--remote-mcp":
                    configuration.remoteMCP = true
                case "--cas":
                    roles.insert(.cas)
                case "--ghidra":
                    roles.insert(.ghidra)
                case "--ghidra-home":
                    configuration.ghidraHome = try path(flag)
                case "--ghidra-scripts":
                    configuration.ghidraScripts = try path(flag)
                case "--support":
                    support = try path(flag)
                case "--projects":
                    configuration.projects = try path(flag)
                case "--idle":
                    let text = try value(flag)
                    guard let idle = Int(text), idle >= 0 else { throw Failure(description: "--idle takes seconds") }
                    configuration.idle = idle
                case "--max-owners":
                    guard let most = Int(try value(flag)), most > 0 else {
                        throw Failure(description: "--max-owners takes a count, 1 or more")
                    }
                    configuration.maxOwners = most
                case "--listen":
                    listens.append(try Self.listen(try value(flag)))
                case "--store":
                    configuration.store = try path(flag)
                case "--tokens":
                    configuration.tokensFile = try path(flag)
                    tokensGiven = true
                case "--server-name":
                    configuration.serverNames.append(try value(flag))
                case "--dump-roots":
                    throw Failure(description: Self.noDumpRoots("--dump-roots"))
                case "--max-documents":
                    let text = try value(flag)
                    guard let count = Int(text), count > 0 else {
                        throw Failure(description: "--max-documents takes a number of documents")
                    }
                    configuration.limits.documents = count
                case "--max-open-bytes":
                    configuration.limits.openBytes = try Self.bytes(flag, try value(flag))
                case "--max-upload-bytes":
                    configuration.limits.uploadBytes = try Self.bytes(flag, try value(flag))
                case "--mcp-socket":
                    configuration.mcpSocket = try path(flag)
                    socketGiven = true
                case "--public-origin":
                    configuration.publicOrigin = try Self.origin(value(flag))
                case "--public-socket":
                    configuration.publicSocket = try path(flag)
                case "--config":
                    _ = try value(flag)   // read before the loop
                case "--no-config":
                    break
                case "--help", "-h":
                    return .help
                default:
                    throw Failure(description: "serve does not take \(flag)")
                }
            }
            // The file's list is kept and a flag adds to it; without a file,
            // what the line names is the whole list. The same address twice
            // would bind twice and fail.
            if !listens.isEmpty {
                var merged = configuration.listensFromFile ? configuration.listens : []
                for listen in listens where !merged.contains(listen) { merged.append(listen) }
                configuration.listens = merged
            }
            // One folder for the server's own files: a flag on any of them
            // still wins over it, whichever came first on the line.
            // A `--support` on the line fills what neither the line nor the
            // file names: a file's `tokens` outlives it, and `--tokens` on
            // the line outlives both.
            if let support {
                configuration.useFolder(support,
                                        tokens: tokensGiven || configuration.tokensFromFile,
                                        socket: socketGiven || configuration.socketFromFile)
            }
            // The file the app and the scripts send their token from sits
            // beside the tokens it is checked against, wherever those are.
            configuration.clientTokenFile = configuration.tokensFile
                .deletingLastPathComponent().appendingPathComponent("token", isDirectory: false)
            // The store is this server's own and always served
            // (`Design/SERVER_HEADLESS_PLAN.md` decision 17); Ghidra alone is
            // optional.
            configuration.roles = roles.isEmpty ? [.cas, .ghidra] : roles.union([.cas])
            return .serve(configuration)
        default:
            throw Failure(description: "\(verb) is not a command of byteripper-server")
        }
    }
}

public struct ServerConfiguration: Equatable, Sendable {
    public enum Role: String, Sendable {
        case cas
        case ghidra
    }

    public struct Listen: Equatable, Sendable {
        public var host: String
        public var port: UInt16

        public init(host: String, port: UInt16) {
            self.host = host
            self.port = port
        }
    }

    public var roles: Set<Role> = [.cas, .ghidra]
    /// Every address the server listens on, the same routes behind each.
    public var listens = [Listen(host: "127.0.0.1", port: 8765)]
    /// Whether the configuration file named its `listen` list: a `--listen`
    /// on the line then adds to it instead of replacing it.
    public var listensFromFile = false

    /// The first address — the one a single `--listen` names.
    public var host: String {
        get { listens[0].host }
        set { listens[0].host = newValue }
    }

    public var port: UInt16 {
        get { listens[0].port }
        set { listens[0].port = newValue }
    }
    public var ghidraHome: URL?
    /// The folder of the Ghidra scripts — `owner/` and `scripts/`, the
    /// skill's layout and the distribution's. Nil: `OwnerSources.resolved`.
    public var ghidraScripts: URL?
    /// The server's own, apart from the app's (`Design/SERVER_PLAN.md`
    /// stage 2.5): the app in its "on this Mac" mode keeps its store and its
    /// projects, and reaches the server's only through the server.
    public var projects = ServerPaths.projects
    public var idle = 1800
    /// The most Ghidra owners that run at once (TOOL_CONTRACTS M10).
    public var maxOwners = 4
    public var store = ServerPaths.store
    /// The folder the server keeps its own files in (`--support`): the
    /// tokens, the console's sessions, the local MCP's socket, the documents
    /// and their uploads. Nil: `ServerPaths`, the app's shared folder.
    public var support: URL?
    /// The file of tokens, by hash and right: the only credential the server
    /// has (`Design/SERVER_HEADLESS_PLAN.md` §5).
    public var tokensFile = ServerPaths.defaultTokensFile
    /// Whether the configuration file named `tokens` itself: a `--support` on
    /// the line then leaves it alone, as the file's own `support` would.
    public var tokensFromFile = false
    /// `--server-name`: the names the console answers under besides the
    /// listen addresses (decision 19).
    public var serverNames: [String] = []
    /// `--remote-mcp`: whether `/mcp` serves a client on another machine. Off,
    /// it answers this machine alone, whatever the console listens on.
    public var remoteMCP = false
    /// The local MCP's socket, `mcp.sock` in the server's folder.
    public var mcpSocket = ServerPaths.defaultSocket
    /// The socket of the public entrance (`PublicEntrance`); nil, and there is
    /// none.
    public var publicSocket: URL?
    /// The address people reach it at, `https://name`; nil, and it serves no
    /// site.
    public var publicOrigin: String?
    /// Whether the configuration file named `mcpSocket` itself — the socket
    /// stays where it says when a `--support` comes from the line.
    public var socketFromFile = false
    /// `Uploads` beside the tokens, and the documents' file — the server's
    /// own unless a test hands it another.
    public var uploads = ServerPaths.uploads
    public var documentsFile = ServerPaths.documentsFile
    /// How much may be open at once (decisions 11 and 12).
    public var limits = DumpLimits()
    /// This Mac's client token, which the server checks at start against
    /// `tokensFile` and never serves on (decision 2).
    public var clientTokenFile = ServerPaths.clientTokenFile

    public init() {}

    /// `~/.byteripper-server.json`: what the server does when a flag on the
    /// line does not say. Read before the flags, which still win.
    public static func defaultFile(in home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".byteripper-server.json", isDirectory: false)
    }

    /// A path written in a configuration file: `~` expanded, and a relative
    /// one read from the folder the file is in rather than from wherever the
    /// server happened to be started.
    static func path(_ text: String, in file: URL) -> URL {
        let expanded = (text as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return file.deletingLastPathComponent().appendingPathComponent(expanded).standardizedFileURL
    }

    /// Points the server's own files at one folder (`--support`, or the
    /// file's `support`): the tokens, the local MCP's socket, the documents
    /// and their uploads. The client token the server checks at start follows
    /// the tokens file, which a file may put elsewhere — see `parse`.
    public mutating func useFolder(_ folder: URL, tokens tokensNamed: Bool = false,
                                   socket socketNamed: Bool = false) {
        support = folder
        if !tokensNamed { tokensFile = folder.appendingPathComponent("tokens.json") }
        if !socketNamed { mcpSocket = folder.appendingPathComponent("mcp.sock") }
        documentsFile = folder.appendingPathComponent("documents.json")
        uploads = folder.appendingPathComponent("Uploads", isDirectory: true)
    }

    /// The file that was expected, and the one thing it reads.
    static func jsonProblem(_ data: Data) -> String? {
        do {
            let parsed = try JSONSerialization.jsonObject(with: data)
            switch parsed {
            case is [Any]: return "the top level is a list, not an object of settings"
            case is String: return "the top level is a string, not an object of settings"
            case is NSNumber: return "the top level is a number, not an object of settings"
            case is NSNull: return "the file is null, not an object of settings"
            default: return "the top level is not an object of settings"
            }
        } catch {
            let debug = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
            return debug ?? error.localizedDescription
        }
    }

    /// The setting a misspelt key probably meant: `"stroe"` is one move from
    /// `"store"`, `"serverNames"` one from `"serverName"`.
    static func closest(_ key: String, among options: Set<String>) -> String? {
        func distance(_ a: [Character], _ b: [Character]) -> Int {
            if a.isEmpty { return b.count }
            if b.isEmpty { return a.count }
            var previous = Array(0...b.count)
            for i in 1...a.count {
                var current = [i] + Array(repeating: 0, count: b.count)
                for j in 1...b.count {
                    current[j] = min(previous[j] + 1, current[j - 1] + 1,
                                     previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                }
                previous = current
            }
            return previous[b.count]
        }
        let lower = Array(key.lowercased())
        let scored = options.map { (option: $0, score: distance(lower, Array($0.lowercased()))) }
            .min { $0.score < $1.score }
        guard let scored, scored.score <= 2 else { return nil }
        return scored.option
    }

    /// Reads a configuration file into `configuration`. Each key is a flag
    /// without its `--`; a key the server does not know is refused rather
    /// than dropped, and a value of the wrong type is refused with its key.
    public static func load(_ file: URL, into configuration: inout ServerConfiguration) throws {
        var data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            throw ServerCommand.Failure(description: "\(file.path): \(error.localizedDescription)")
        }
        // An editor may save a UTF-8 byte-order mark; the parser counts it as
        // a character and stops on it.
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = Data(data.dropFirst(3)) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            // The parser's own words say where: "Invalid value around line 3,
            // column 1." — a message without them is a search through the file.
            throw ServerCommand.Failure(description: "\(file.path): \(Self.jsonProblem(data) ?? "not a JSON object")")
        }
        let known: Set<String> = ["support", "store", "projects", "ghidraHome", "ghidraScripts",
                                  "tokens", "mcpSocket", "publicSocket", "publicOrigin", "serverName", "serverNames",
                                  "listen", "idle", "maxDocuments", "maxOpenBytes", "maxUploadBytes", "remoteMCP"]
        if object["dumpRoots"] != nil {
            throw ServerCommand.Failure(description: "\(file.path): " + ServerCommand.noDumpRoots("\"dumpRoots\""))
        }
        let unknown = object.keys.filter { !known.contains($0) }.sorted()
        guard unknown.isEmpty else {
            throw ServerCommand.Failure(description: "\(file.path): "
                + unknown.map { key in
                    let hint = Self.closest(key, among: known).map { "; did you mean \"\($0)\"?" } ?? ""
                    return "\"\(key)\" is not a setting of the server\(hint)"
                }.joined(separator: " "))
        }
        func text(_ key: String) throws -> String? {
            guard let value = object[key] else { return nil }
            guard let text = value as? String else {
                throw ServerCommand.Failure(description: "\(file.path): \(key) is a string, not \(value)")
            }
            return text
        }
        func path(_ key: String) throws -> URL? {
            try text(key).map { Self.path($0, in: file) }
        }
        func list(_ key: String) throws -> [String]? {
            guard let value = object[key] else { return nil }
            guard let list = value as? [String] else {
                throw ServerCommand.Failure(description: "\(file.path): \(key) is a list of strings")
            }
            return list
        }
        /// A name or a list of names: `--server-name` is repeatable, and a
        /// file's single name is the same thing with one entry.
        func names(_ key: String) throws -> [String]? {
            guard let value = object[key] else { return nil }
            if let text = value as? String { return [text] }
            if let list = value as? [String] { return list }
            throw ServerCommand.Failure(description: "\(file.path): \(key) is a name or a list of names")
        }
        func number(_ key: String) throws -> Int? {
            guard let value = object[key] else { return nil }
            guard let number = value as? NSNumber, !number.isBoolean else {
                throw ServerCommand.Failure(description: "\(file.path): \(key) is a number, not \(value)")
            }
            let double = number.doubleValue
            guard double == double.rounded(), double >= Double(Int.min), double <= Double(Int.max) else {
                throw ServerCommand.Failure(description: "\(file.path): \(key) is a whole number, not \(value)")
            }
            return number.intValue
        }
        func size(_ key: String) throws -> UInt64? {
            guard let value = object[key] else { return nil }
            if let number = value as? NSNumber { return number.uint64Value }
            if let text = value as? String { return try ServerCommand.bytes(key, text) }
            throw ServerCommand.Failure(description: "\(file.path): \(key) is a byte count, "
                + "a number or \"512 MiB\"")
        }

        let folder = try path("support")
        let tokens = try path("tokens")
        let socket = try path("mcpSocket")
        if let folder { configuration.useFolder(folder, tokens: tokens != nil, socket: socket != nil) }
        if let tokens {
            configuration.tokensFile = tokens
            configuration.tokensFromFile = true
        }
        if let socket {
            configuration.mcpSocket = socket
            configuration.socketFromFile = true
        }
        if let entrance = try path("publicSocket") { configuration.publicSocket = entrance }
        if let value = object["publicOrigin"] {
            guard let text = value as? String else {
                throw ServerCommand.Failure(description: "\(file.path): publicOrigin is a text, not \(value)")
            }
            configuration.publicOrigin = try ServerCommand.origin(text)
        }
        if let store = try path("store") { configuration.store = store }
        if let projects = try path("projects") { configuration.projects = projects }
        if let home = try path("ghidraHome") { configuration.ghidraHome = home }
        if let scripts = try path("ghidraScripts") { configuration.ghidraScripts = scripts }
        if let names = try names("serverName") ?? names("serverNames") {
            configuration.serverNames = names
        }
        if let listens = try list("listen") {
            var unique: [ServerConfiguration.Listen] = []
            for address in listens {
                let listen = try ServerCommand.listen(address)
                if !unique.contains(listen) { unique.append(listen) }
            }
            configuration.listens = unique
            configuration.listensFromFile = true
        }
        if let idle = try number("idle") {
            guard idle >= 0 else {
                throw ServerCommand.Failure(description: "\(file.path): idle is seconds, 0 or more")
            }
            configuration.idle = idle
        }
        if let most = try number("maxOwners") {
            guard most > 0 else {
                throw ServerCommand.Failure(description: "\(file.path): maxOwners is a count, 1 or more")
            }
            configuration.maxOwners = most
        }
        if let documents = try number("maxDocuments") {
            guard documents > 0 else {
                throw ServerCommand.Failure(description: "\(file.path): maxDocuments is a count, 1 or more")
            }
            configuration.limits.documents = documents
        }
        if let bytes = try size("maxOpenBytes") { configuration.limits.openBytes = bytes }
        if let bytes = try size("maxUploadBytes") { configuration.limits.uploadBytes = bytes }
        if let value = object["remoteMCP"] {
            guard let number = value as? NSNumber, number.isBoolean else {
                throw ServerCommand.Failure(description: "\(file.path): remoteMCP is true or false")
            }
            configuration.remoteMCP = number.boolValue
        }
    }
}

public enum ServerPaths {
    public static var support: URL {
        CodeAnalysisPaths.defaultRoot.deletingLastPathComponent()
            .appendingPathComponent("Server", isDirectory: true)
    }

    /// The store the server keeps by default, in its own folder.
    public static var store: URL {
        support.appendingPathComponent("Analysis", isDirectory: true)
    }

    /// The modules' kept Ghidra projects, in the server's own folder.
    public static var projects: URL {
        support.appendingPathComponent("GhidraProjects", isDirectory: true)
    }

    public static var defaultTokensFile: URL {
        support.appendingPathComponent("tokens.json", isDirectory: false)
    }

    /// The app's and the scripts' client token on this Mac, written from
    /// Settings ▸ Code Analysis (`Design/SERVER_HEADLESS_PLAN.md` decision 2);
    /// an earlier build also read it as the server's one token, and no longer
    /// does.
    public static var clientTokenFile: URL {
        support.appendingPathComponent("token", isDirectory: false)
    }

    /// The dumps uploaded through the console: the other place a document's
    /// path may be (`Design/SERVER_HEADLESS_PLAN.md` §6).
    public static var uploads: URL {
        support.appendingPathComponent("Uploads", isDirectory: true)
    }

    /// The ids, hashes, stamps and versions of the documents, and `next_id`.
    public static var documentsFile: URL {
        support.appendingPathComponent("documents.json", isDirectory: false)
    }

    /// The local MCP's socket, the file the `relay` mode connects to.
    public static var defaultSocket: URL {
        support.appendingPathComponent("mcp.sock", isDirectory: false)
    }
}
