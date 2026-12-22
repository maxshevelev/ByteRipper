import Foundation

// The catalogue's answer (`Design/CATALOG.md` C8, C9; TOOL_CONTRACTS §20): the
// book and the store's published modules read as the tree the console's
// Catalogue page, the app's Analysis Server tab and `code_catalog` all show.
// Pure: it reads what it is given, reads no dump and decodes no artifact.
// No firmware is empty: one is listed only while a module standing under it
// is published, and a board node only while one of its firmware is listed.
// The board is the top of the tree; a board's firmware split into nodes by
// model only when they differ for different models (CATALOG "Catalogue").
// Paging and the arguments' own refusals are the tool's.

/// A published module as the catalogue shows it, from its newest manifest:
/// the server keeps one per module as publishes change, never reading every
/// manifest at a call (§20 "Cost").
public struct CatalogModuleState: Equatable, Sendable {
    public var name: String
    public var kind: String?
    public var readiness: ReviewProgress
    public var revision: Int?

    public init(name: String, kind: String?, readiness: ReviewProgress, revision: Int?) {
        self.name = name
        self.kind = kind
        self.readiness = readiness
        self.revision = revision
    }

    /// The navigator's circle, read by the one function it uses itself.
    public init(manifest: AnalysisManifest) {
        self.init(name: manifest.module.name, kind: manifest.module.kind, readiness: manifest.reviewProgress,
                  revision: manifest.reading?.rev)
    }
}

public extension ReviewProgress {
    /// The word the catalogue's answer gives for the circle.
    var catalogName: String {
        switch self {
        case .mechanical: return "mechanical"
        case .partial: return "partial"
        case .complete: return "complete"
        }
    }
}

public struct CatalogAnswer: Sendable {
    public struct Counts: Equatable, Sendable {
        public var mechanical = 0, partial = 0, complete = 0

        public init(mechanical: Int = 0, partial: Int = 0, complete: Int = 0) {
            self.mechanical = mechanical
            self.partial = partial
            self.complete = complete
        }

        mutating func add(_ readiness: ReviewProgress) {
            switch readiness {
            case .mechanical: mechanical += 1
            case .partial: partial += 1
            case .complete: complete += 1
            }
        }
    }

    public struct Module: Equatable, Sendable {
        public var module: SHA256Digest
        public var name: String
        public var kind: String?
        public var readiness: ReviewProgress
        public var revision: Int?
    }

    public struct Firmware: Equatable, Sendable {
        public var id: String
        public var version: String?
        /// With no version: "BIOS dump", "EC dump", numbered when the board
        /// node has more than one, or "Not identified".
        public var instance: String?
        public var profile: CatalogProfile
        public var chip: String?
        public var devices: [String]
        public var counts: Counts
        /// An instance "Not identified" (CATALOG C3).
        public var identify: Bool
        /// The board's other firmware of the same model and version whose
        /// compositions differ, for the administrator.
        public var conflict: [String]
        /// With `board` or `firmware`: its published modules.
        public var modules: [Module]?
    }

    public struct Device: Equatable, Sendable {
        public var id: String
        public var vendor: String?
        public var model: String?
        public var note: String?
    }

    /// A node of the tree's top (§20 "A board node").
    public struct BoardNode: Equatable, Sendable {
        public var id: String
        public var board: String
        /// Nil for the board's own node.
        public var model: String?
        public var devices: [Device]
        public var firmware: [Firmware]

        /// "LA-L181P", or "LA-L181P (Acer Nitro 5)".
        public var title: String { model.map { "\(board) (\($0))" } ?? board }
    }

    /// A firmware as a link names it.
    public struct Named: Equatable, Sendable {
        public var id: String
        public var version: String?
        public var instance: String?
        public var devices: [String]
    }

    public struct Link: Equatable, Sendable {
        public var firmware: Named
        public var word: CatalogWord?
    }

    public struct Source: Equatable, Sendable {
        public var dump: SHA256Digest?
        /// The file's note while the dump is on the server.
        public var file: String?
        public var firmware: Named?
        /// How it was recorded: `create`, `walk`, or both (C4).
        public var by: [String] = []
    }

    /// A module under "Unknown" (CATALOG C8).
    public struct Unknown: Equatable, Sendable {
        public var module: Module
        /// Whether the module has a source: made from a dump the server
        /// knows of, or found in one (C4).
        public var hasSource: Bool
    }

    public enum Refusal: Error, Equatable {
        case badModule, noBoardNode, noFirmware, noModule

        /// The `code` §20's table gives it.
        public var code: String {
            switch self {
            case .badModule: return "bad_module"
            case .noBoardNode: return "no_board_node"
            case .noFirmware: return "no_firmware"
            case .noModule: return "no_module"
            }
        }
    }

    let book: CatalogBook
    let published: [SHA256Digest: CatalogModuleState]
    let instances: [String: String]
    /// The firmware listed: those a published module stands under.
    let listed: Set<String>
    /// Each listed firmware's board node id.
    let nodeOf: [String: String]
    /// The board nodes, in the tree's order, without their firmware.
    let nodes: [(id: String, board: String, model: String?)]

    public init(book: CatalogBook, published: [SHA256Digest: CatalogModuleState]) {
        self.book = book
        self.published = published
        let listed = Set(book.sources.filter { published[$0.module] != nil }.compactMap(\.firmware))
        self.listed = listed
        (self.nodeOf, self.nodes) = Self.boardNodes(book, listed: listed)
        self.instances = Self.instanceNames(book, listed: listed, nodeOf: nodeOf)
    }

    static func key(_ text: String) -> String { text.trimmingCharacters(in: .whitespaces).lowercased() }

    /// A firmware's model: the one model its devices name, nil when they
    /// name none or several (a build shared by models).
    static func model(of firmware: CatalogFirmware, _ book: CatalogBook) -> String? {
        let models = firmware.devices.compactMap { book.device($0)?.model }
        guard let first = models.first, models.allSatisfy({ key($0) == key(first) }),
              firmware.devices.allSatisfy({ book.device($0)?.model != nil }) else { return nil }
        return first
    }

    /// The top of the tree: a node per board, split by model only when the
    /// board's listed firmware name two models or more; a firmware of no
    /// model, or shared by models, stays on the board's own node.
    static func boardNodes(_ book: CatalogBook, listed: Set<String>)
        -> ([String: String], [(id: String, board: String, model: String?)]) {
        var byBoard: [String: (board: String, firmware: [CatalogFirmware])] = [:]
        for firmware in book.firmware where listed.contains(firmware.id) {
            guard let board = book.place(of: firmware)?.board else { continue }
            byBoard[key(board), default: (board, [])].firmware.append(firmware)
        }
        var nodeOf: [String: String] = [:]
        var nodes: [(id: String, board: String, model: String?)] = []
        for boardKey in byBoard.keys.sorted() {
            let (board, firmware) = byBoard[boardKey]!
            let models = Set(firmware.compactMap { model(of: $0, book) }.map(key))
            let split = models.count > 1
            var named: [String: String] = [:]
            for item in firmware {
                let model = split ? model(of: item, book) : nil
                let id = model.map { "board:\(boardKey)/\(key($0))" } ?? "board:\(boardKey)"
                nodeOf[item.id] = id
                if named[id] == nil { named[id] = model ?? "" }
            }
            let own = "board:\(boardKey)"
            if named[own] != nil { nodes.append((own, board, nil)) }
            for (id, model) in named.filter({ $0.key != own }).sorted(by: { key($0.value) < key($1.value) }) {
                nodes.append((id, board, model))
            }
        }
        return (nodeOf, nodes)
    }

    /// "BIOS dump", "EC dump", "Dump": an instance's name by its profile,
    /// numbered in the book's order among its board node's listed instances
    /// of that profile when there are several; "Not identified" for one
    /// whose dump still has to be told from the board's other firmware.
    static func instanceNames(_ book: CatalogBook, listed: Set<String>, nodeOf: [String: String]) -> [String: String] {
        var names: [String: String] = [:]
        var groups: [String: [String]] = [:]
        let instances = book.firmware.filter { $0.version == nil && listed.contains($0.id) && $0.identify != true }
        for firmware in instances {
            groups["\(nodeOf[firmware.id] ?? "")|\(firmware.profile.rawValue)", default: []].append(firmware.id)
        }
        for firmware in instances {
            let base = Self.base(firmware) ?? "Dump"
            let group = groups["\(nodeOf[firmware.id] ?? "")|\(firmware.profile.rawValue)"] ?? []
            names[firmware.id] = group.count > 1 ? "\(base) \((group.firstIndex(of: firmware.id) ?? 0) + 1)" : base
        }
        for firmware in book.firmware where firmware.version == nil && firmware.identify == true {
            names[firmware.id] = "Not identified"
        }
        return names
    }

    // MARK: - The four questions

    /// Every board node with its listed firmware and their counts, by board,
    /// a board's own node before its models'.
    public func boards() -> [BoardNode] {
        nodes.map { node(id: $0.id, board: $0.board, model: $0.model, modules: false) }
    }

    public func board(_ id: String) throws -> BoardNode {
        guard let found = nodes.first(where: { $0.id == id }) else { throw Refusal.noBoardNode }
        return node(id: found.id, board: found.board, model: found.model, modules: true)
    }

    /// A firmware kept but not listed answers as unknown (CATALOG C6).
    public func firmware(_ id: String) throws -> Firmware {
        guard let record = book.firmware(id), listed.contains(id) else { throw Refusal.noFirmware }
        return answer(record, modules: true)
    }

    /// A module's links and sources; `text` is its SHA-256 or a prefix only
    /// one module has, of those published or made on this server. One not
    /// published has no links yet (C3).
    public func module(_ text: String) throws -> (module: SHA256Digest, links: [Link], sources: [Source]) {
        let module = try resolve(text)
        var links: [Link] = []
        if published[module] != nil {
            for id in book.firmware(of: module) {
                guard let firmware = book.firmware(id) else { continue }
                let word = book.sources(of: module).first { $0.firmware == id }?.word
                links.append(Link(firmware: named(firmware), word: word))
            }
        }
        let sources = book.sources(of: module).map { source in
            Source(dump: source.dump, file: source.dump.flatMap { book.dump($0)?.file },
                   firmware: source.firmware.flatMap { book.firmware($0) }.map(named), by: source.ways)
        }
        return (module, links, sources)
    }

    public func resolve(_ text: String) throws -> SHA256Digest {
        let wanted = text.lowercased()
        guard !wanted.isEmpty, wanted.count <= 64, wanted.allSatisfy(\.isHexDigit) else { throw Refusal.badModule }
        let known = Set(published.keys).union(book.modules)
        let matches = known.filter { $0.hex.hasPrefix(wanted) }
        guard !matches.isEmpty else { throw Refusal.noModule }
        guard matches.count == 1, let module = matches.first else { throw Refusal.badModule }
        return module
    }

    // MARK: - "Unknown"

    /// Every published module standing under no listed firmware (C8): every
    /// module of the store is in the catalogue, here when nowhere else.
    public func unknown() -> [Unknown] {
        published.compactMap { module, state -> Unknown? in
            guard !book.firmware(of: module).contains(where: listed.contains) else { return nil }
            return Unknown(module: Module(module: module, name: state.name, kind: state.kind,
                                          readiness: state.readiness, revision: state.revision),
                           hasSource: !book.sources(of: module).isEmpty)
        }.sorted { ($0.module.name, $0.module.module.hex) < ($1.module.name, $1.module.module.hex) }
    }

    /// The "Unknown" node's counts by readiness, as a firmware's.
    public func unknownCounts() -> Counts {
        var counts = Counts()
        for row in unknown() { counts.add(row.module.readiness) }
        return counts
    }

    // MARK: - Building

    private func named(_ firmware: CatalogFirmware) -> Named {
        Named(id: firmware.id, version: firmware.version, instance: instances[firmware.id] ?? Self.base(firmware),
              devices: firmware.devices)
    }

    static func base(_ firmware: CatalogFirmware) -> String? {
        guard firmware.version == nil else { return nil }
        if firmware.identify == true { return "Not identified" }
        switch firmware.profile {
        case .uefi: return "BIOS dump"
        case .ec: return "EC dump"
        case .other: return "Dump"
        }
    }

    private func node(id: String, board: String, model: String?, modules: Bool) -> BoardNode {
        let firmware = book.firmware.filter { nodeOf[$0.id] == id }
        var seen = Set<String>()
        let devices = firmware.flatMap(\.devices).filter { seen.insert($0).inserted }.compactMap { book.device($0) }
            .map { Device(id: $0.id, vendor: $0.vendor, model: $0.model, note: $0.note) }
        func order(_ item: CatalogFirmware) -> (Int, String, String) {
            (item.version == nil ? 1 : 0, (item.version ?? instances[item.id] ?? "").lowercased(), item.id)
        }
        return BoardNode(id: id, board: board, model: model, devices: devices,
                         firmware: firmware.sorted { order($0) < order($1) }.map { answer($0, modules: modules) })
    }

    private func answer(_ record: CatalogFirmware, modules: Bool) -> Firmware {
        var counts = Counts()
        var rows: [Module] = []
        for module in book.modules(in: record.id) {
            guard let state = published[module] else { continue }
            counts.add(state.readiness)
            rows.append(Module(module: module, name: state.name, kind: state.kind, readiness: state.readiness,
                               revision: state.revision))
        }
        rows.sort { ($0.name, $0.module.hex) < ($1.name, $1.module.hex) }
        return Firmware(id: record.id, version: record.version, instance: instances[record.id], profile: record.profile,
                        chip: record.chip, devices: record.devices, counts: counts, identify: record.identify == true,
                        conflict: book.conflicts(of: record.id).filter(listed.contains),
                        modules: modules ? rows : nil)
    }
}
