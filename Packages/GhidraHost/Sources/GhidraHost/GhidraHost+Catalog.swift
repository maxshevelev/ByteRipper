import CodeAnalysis
import Foundation

/// Where a module's bytes came from, as `ghidra_create` knows it
/// (TOOL_CONTRACTS §20.2): the dump's SHA-256, its file's name as a note,
/// whether the image is an EC image cut from a BIOS dump, and the dump's
/// composition the first time it is sent.
public struct CatalogOrigin: Equatable, Sendable {
    public var dump: SHA256Digest
    public var file: String?
    public var cut: Bool
    public var composition: CatalogComposition?

    public init(dump: SHA256Digest, file: String? = nil, cut: Bool = false, composition: CatalogComposition? = nil) {
        self.dump = dump
        self.file = file
        self.cut = cut
        self.composition = composition
    }
}

/// A held dump's find of a module (CATALOG C4).
struct CatalogFound: Equatable, Sendable {
    var isEC: Bool
    var cut: Bool
}

/// A module's state as the catalogue last read it, with when its folder in
/// the store last changed.
struct CatalogStateRead: Sendable {
    var state: CatalogModuleState
    /// Each recipe's manifest, by its change time and size; empty when a
    /// publish here set it, so the next answer looks again.
    var changed: [String]
    /// The object of its English description.
    var description: SHA256Digest?

    init(manifest: AnalysisManifest, changed: [String]) {
        state = CatalogModuleState(manifest: manifest)
        description = manifest.reading?.description
        self.changed = changed
    }
}

/// `code_catalog`'s arguments (§20): at most one subject, and a page.
public struct CatalogQuery: Equatable, Sendable {
    public enum Subject: Equatable, Sendable {
        case all
        case board(String)
        case firmware(String)
        case module(String)
        case unknown
    }

    public var subject: Subject
    public var after: String?
    public var limit: Int

    public init(subject: Subject = .all, after: String? = nil, limit: Int = 50) {
        self.subject = subject
        self.after = after
        self.limit = limit
    }
}

/// `code_catalog_link`'s arguments (§20.1).
public struct CatalogLinkRequest: Equatable, Sendable {
    public var module: String
    public var dump: String?
    public var target: CatalogTarget
    public var word: CatalogWord
    public var withdraw: Bool
    /// `withdraw` with `dump` and no `firmware`: the agent's description of
    /// that dump, as a whole (CATALOG C6).
    public var wholeDescription: Bool

    public init(module: String, dump: String? = nil, target: CatalogTarget, word: CatalogWord, withdraw: Bool = false,
                wholeDescription: Bool = false) {
        self.module = module
        self.dump = dump
        self.target = target
        self.word = word
        self.withdraw = withdraw
        self.wholeDescription = wholeDescription
    }
}

/// The repository's catalogue on the host (`Design/CATALOG.md`, TOOL_CONTRACTS
/// §20–§20.2): the book in the store, a source recorded at each create, and
/// each published module's state, kept as publishes change so an answer
/// never reads every manifest (§20 "Cost").
extension GhidraHost {
    static func catalogRefusal(_ code: String, _ message: String, notFound: Bool = false) -> GhidraHostError {
        GhidraHostError(.refused, message, status: notFound ? 404 : 400, code: code)
    }

    static func refusal(_ error: CatalogRefusal) -> GhidraHostError {
        switch error {
        case .noFirmware, .noDevice: return catalogRefusal(error.code, error.description, notFound: true)
        default: return catalogRefusal(error.code, error.description)
        }
    }

    static func refusal(_ error: CatalogAnswer.Refusal) -> GhidraHostError {
        switch error {
        case .badModule: return catalogRefusal("bad_module", "`module` is not hex, or a prefix more than one module has")
        case .noBoardNode: return catalogRefusal("no_board_node", "no listed board node has that id", notFound: true)
        case .noFirmware:
            return catalogRefusal("no_firmware", "no listed firmware has that id", notFound: true)
        case .noModule: return catalogRefusal("no_module", "no module of that SHA-256 was made on this server",
                                              notFound: true)
        }
    }

    static var catalogNow: String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date())
    }

    // MARK: - The published modules' states

    /// Each published module's state. A module's manifests are read again
    /// only when one of them changed: a publish here, a write through the
    /// store's routes or its command line alike. An answer costs a look at
    /// each recipe's manifest — `analyses/<module>/<recipe>/manifest.json`,
    /// rewritten in place by a publish of the same recipe — not a read of
    /// every manifest (§20 "Cost").
    func catalogStatesNow() async -> [SHA256Digest: CatalogModuleState] {
        let files = FileManager.default
        let folders = (try? files.contentsOfDirectory(at: store.analysesURL, includingPropertiesForKeys: nil)) ?? []
        var seen: Set<SHA256Digest> = []
        for folder in folders {
            guard let module = SHA256Digest(hex: folder.lastPathComponent) else { continue }
            seen.insert(module)
            let recipes = ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let changed: [String] = recipes.map { recipe in
                let manifest = recipe.appendingPathComponent("manifest.json", isDirectory: false)
                let values = try? manifest.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                return "\(recipe.lastPathComponent):\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
                    + ":\(values?.fileSize ?? -1)"
            }
            if let kept = catalogStates[module], kept.changed == changed { continue }
            if let manifest = try? store.analysis(module: module) {
                catalogStates[module] = CatalogStateRead(manifest: manifest, changed: changed)
            } else {
                catalogStates[module] = nil
            }
        }
        for module in catalogStates.keys where !seen.contains(module) { catalogStates[module] = nil }
        return catalogStates.mapValues(\.state)
    }

    /// A publish stored this manifest: the module's state as the catalogue
    /// shows it, read again at the next answer whatever the folder says.
    func catalogPublished(_ manifest: AnalysisManifest) {
        catalogStates[manifest.module.sha256] = CatalogStateRead(manifest: manifest, changed: [])
    }

    // MARK: - A source at create (§20.2)

    /// A dump's composition, sent by the app before the first create from
    /// that dump, in a request of its own: a server that does not know it
    /// answers 404 and the create goes on as before, its body the image. The
    /// first composition of a dump and walk version is kept; one that
    /// differs is not taken, and the next create's `catalog` says
    /// `bad_composition`.
    @discardableResult
    public func recordComposition(_ composition: CatalogComposition) throws -> [String] {
        if let kept = try store.composition(of: composition.dump, walk: composition.walk) {
            guard kept.fingerprint != composition.fingerprint else { return [] }
            catalogCompositionNotes.insert(composition.dump)
            return ["bad_composition"]
        }
        try store.writeComposition(composition)
        try store.changeCatalog { book in
            _ = book.setComposition(of: composition.dump, walk: composition.walk, fingerprint: composition.fingerprint)
        }
        return []
    }

    /// The composition route's body as JSON.
    public func recordComposition(_ data: Data) throws -> Data {
        let composition: CatalogComposition
        do {
            composition = try JSONDecoder().decode(CatalogComposition.self, from: data)
        } catch {
            throw Self.catalogRefusal("bad_field", "the body is not a dump's composition: \(error)")
        }
        let notes = try recordComposition(composition)
        return try JSONSerialization.data(withJSONObject: ["dump": composition.dump.hex, "walk": composition.walk,
                                                           "notes": notes], options: [.sortedKeys])
    }

    /// Records the source of `module` made or opened from `origin`, keeping
    /// the dump's composition, and answers `catalog` for the create.
    public func recordCatalogSource(module: SHA256Digest, isEC: Bool, origin: CatalogOrigin) async -> [String: Any]? {
        do {
            if let composition = origin.composition, composition.dump == origin.dump {
                try recordComposition(composition)
            }
            let note: String? = catalogCompositionNotes.remove(origin.dump) != nil ? "bad_composition" : nil
            let source = try store.changeCatalog { book -> CatalogSource in
                book.made(module, isEC: isEC, from: origin.dump, cut: origin.cut && isEC, file: origin.file)
            }
            catalogFindSources(of: module)
            let answer = CatalogAnswer(book: try store.catalogBook(), published: await catalogStatesNow())
            var object = try Self.catalogObject(answer.module(module.hex), answer: answer, sourceDump: origin.dump)
            object["firmware"] = Self.anyFirmware(object, first: origin.dump)
            object["identify"] = (try? store.catalogBook().needsIdentity(source)) ?? false
            if let note { object["notes"] = [note] }
            return object
        } catch {
            configuration.log("catalogue: the source of \(module.hex.prefix(8)) was not recorded: \(error)")
            return nil
        }
    }

    // MARK: - Modules found in held dumps (CATALOG C4)

    /// The dumps the server holds now. The index is read from their kept
    /// finds at the current walk version; the dumps with none are answered,
    /// for the server to walk, one at a time. A dump no longer held leaves
    /// the index and gives no source afterwards; those it gave stay.
    public func catalogHold(_ dumps: Set<SHA256Digest>, walk: Int) -> [SHA256Digest] {
        catalogHeld = dumps
        var index: [SHA256Digest: [SHA256Digest: CatalogFound]] = [:]
        var missing: [SHA256Digest] = []
        for dump in dumps.sorted(by: { $0.hex < $1.hex }) {
            guard let finds = try? store.finds(of: dump, walk: walk) else {
                missing.append(dump)
                continue
            }
            for entry in finds.entries {
                index[entry.module, default: [:]][dump] = CatalogFound(isEC: entry.kind == "EC", cut: finds.isCut(entry))
            }
        }
        catalogIndex = index
        // A module the store holds that the index finds in a held dump and
        // that has no source of it yet — published behind this host, or
        // before the index was read — gets it now: one pass over the index,
        // no dump read.
        do {
            let book = try store.catalogBook()
            let owed = index.flatMap { module, dumps in
                dumps.filter { book.source(module, $0.key) == nil }.map { (module, $0.key, $0.value) }
            }.filter { isOfTheStore($0.0) }
            if !owed.isEmpty {
                try store.changeCatalog { book in
                    for (module, dump, found) in owed.sorted(by: { ($0.0.hex, $0.1.hex) < ($1.0.hex, $1.1.hex) }) {
                        book.found(module, isEC: found.isEC, in: dump, cut: found.cut)
                    }
                }
                configuration.log("catalogue: \(owed.count) walk sources given from kept finds")
            }
        } catch {
            configuration.log("catalogue: the walk sources from kept finds were not recorded: \(error)")
        }
        return missing
    }

    /// A module of the store: one with a published revision, or with a
    /// project here (C4). Read from the store itself, not from a cache a
    /// catalogue answer fills.
    func isOfTheStore(_ module: SHA256Digest) -> Bool {
        !store.recipes(ofModule: module).isEmpty || project(module).exists
    }

    /// The walk of a held dump: its composition and its finds kept, the
    /// index told, and every module of the store found in it given a `walk`
    /// source. Answers how many modules of the store it found, and how many
    /// of those it gave a new source.
    @discardableResult
    public func catalogWalked(_ composition: CatalogComposition, finds: CatalogFinds) throws -> (found: Int, new: Int) {
        // Nothing is written for a dump no longer held (removed while it
        // was walked).
        guard catalogHeld.contains(finds.dump) else { return (0, 0) }
        try recordComposition(composition)
        try store.writeFinds(finds)
        for entry in finds.entries {
            catalogIndex[entry.module, default: [:]][finds.dump] = CatalogFound(isEC: entry.kind == "EC",
                                                                                cut: finds.isCut(entry))
        }
        let ofTheStore = finds.entries.filter { isOfTheStore($0.module) }
        let before = try store.catalogBook()
        try store.changeCatalog { book in
            for entry in ofTheStore {
                book.found(entry.module, isEC: entry.kind == "EC", in: finds.dump, cut: finds.isCut(entry))
            }
        }
        let added = ofTheStore.filter { before.source($0.module, finds.dump) == nil }.count
        return (ofTheStore.count, added)
    }

    /// A module made or published here: a `walk` source for each held dump
    /// the walk found it in, by one look at the index (C4); nothing walks.
    func catalogFindSources(of module: SHA256Digest) {
        guard let dumps = catalogIndex[module] else { return }
        let held = dumps.filter { catalogHeld.contains($0.key) }
        guard !held.isEmpty else { return }
        do {
            try store.changeCatalog { book in
                for (dump, found) in held.sorted(by: { $0.key.hex < $1.key.hex }) {
                    book.found(module, isEC: found.isEC, in: dump, cut: found.cut)
                }
            }
        } catch {
            configuration.log("catalogue: the walk sources of \(module.hex.prefix(8)) were not recorded: \(error)")
        }
    }

    /// The firmware of any source of a module as the create answers it,
    /// the one just recorded first (§20.2).
    static func anyFirmware(_ object: [String: Any], first: SHA256Digest?) -> Any {
        if let source = object["source"] as? [String: Any], let firmware = source["firmware"], !(firmware is NSNull) {
            return firmware
        }
        for source in object["sources"] as? [[String: Any]] ?? [] {
            if let firmware = source["firmware"], !(firmware is NSNull) { return firmware }
        }
        return NSNull()
    }

    /// `catalog` for a module opened by `module` (§20.2): what it already
    /// has, from `code_catalog`'s answer for it; nil with no source and no
    /// link, or when the catalogue does not know it.
    public static func openedCatalog(_ answer: Data) -> [String: Any]? {
        guard var object = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any] else { return nil }
        let links = object["links"] as? [Any] ?? []
        let sources = object["sources"] as? [Any] ?? []
        guard !links.isEmpty || !sources.isEmpty else { return nil }
        object["firmware"] = anyFirmware(object, first: nil)
        object["source"] = NSNull()
        object.removeValue(forKey: "next")
        object.removeValue(forKey: "catalogue_version")
        return object
    }

    // MARK: - `code_catalog` (§20)

    public func catalog(_ query: CatalogQuery) async throws -> Data {
        let book = try store.catalogBook()
        let states = await catalogStatesNow()
        let answer = CatalogAnswer(book: book, published: states)
        let generation = Self.generation(book, states)
        let limit = min(max(query.limit, 1), 200)
        var offset = 0
        if let after = query.after {
            let parts = after.split(separator: ".", maxSplits: 1).map(String.init)
            guard parts.count == 2, let at = Int(parts[1]), at >= 0 else {
                throw Self.catalogRefusal("stale_page", "`after` is not a page this tool gave; ask again without it")
            }
            guard parts[0] == generation else {
                throw Self.catalogRefusal("stale_page", "the catalogue changed since that page; ask again without `after`")
            }
            offset = at
        }
        func page<T>(_ items: [T]) -> (slice: [T], next: String?) {
            let slice = Array(items.dropFirst(offset).prefix(limit))
            let end = offset + slice.count
            return (slice, end < items.count ? "\(generation).\(end)" : nil)
        }
        var object: [String: Any] = ["catalogue_version": CatalogBook.currentSchema]
        do {
            switch query.subject {
            case .all:
                let (slice, next) = page(answer.boards())
                object["boards"] = slice.map { Self.nodeObject($0) }
                object["unknown"] = Self.countsObject(answer.unknownCounts())
                object["next"] = next ?? NSNull()
            case .board(let id):
                var node = Self.nodeObject(try answer.board(id))
                let firmware = node["firmware"] as? [[String: Any]] ?? []
                let (slice, next) = page(firmware)
                node["firmware"] = slice
                object["board"] = node
                object["next"] = next ?? NSNull()
            case .firmware(let id):
                var firmware = Self.firmwareObject(try answer.firmware(id))
                let modules = firmware["modules"] as? [[String: Any]] ?? []
                let (slice, next) = page(modules)
                firmware["modules"] = slice
                object["firmware"] = firmware
                object["next"] = next ?? NSNull()
            case .module(let text):
                var found = try Self.catalogObject(answer.module(text), answer: answer, sourceDump: nil)
                let links = found["links"] as? [[String: Any]] ?? []
                let (slice, next) = page(links)
                found["links"] = slice
                object.merge(found) { _, new in new }
                object["next"] = next ?? NSNull()
            case .unknown:
                let (slice, next) = page(answer.unknown())
                object["modules"] = slice.map { row -> [String: Any] in
                    var module = Self.moduleObject(row.module)
                    module["has_source"] = row.hasSource
                    return module
                }
                object["next"] = next ?? NSNull()
            }
        } catch let refusal as CatalogAnswer.Refusal {
            throw Self.refusal(refusal)
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// What the catalogue is now, for a page to say it is still that one.
    static func generation(_ book: CatalogBook, _ states: [SHA256Digest: CatalogModuleState]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = (try? encoder.encode(book)) ?? Data()
        for (module, state) in states.sorted(by: { $0.key.hex < $1.key.hex }) {
            data.append(Data("\(module.hex)\(state.revision ?? 0)\(state.readiness.catalogName)".utf8))
        }
        return String(SHA256Digest(data: data).hex.prefix(12))
    }

    // MARK: - `code_catalog_link` (§20.1)

    public func catalogLink(_ request: CatalogLinkRequest) async throws -> Data {
        let states = await catalogStatesNow()
        let before = try store.catalogBook()
        let module: SHA256Digest
        do {
            module = try CatalogAnswer(book: before, published: states).resolve(request.module)
        } catch let refusal as CatalogAnswer.Refusal {
            throw Self.refusal(refusal)
        }
        guard request.word.by == .console || states[module] != nil || before.modules.contains(module)
                || project(module).exists else {
            throw Self.refusal(.noModule)
        }
        let dump = try request.dump.map { text -> SHA256Digest in
            guard let digest = SHA256Digest(hex: text.lowercased()) else {
                throw Self.catalogRefusal("no_source", "`dump` is not a SHA-256")
            }
            return digest
        }
        let isEC = (try? project(module).state().module.kind) == "EC"
            || before.sources(of: module).first?.isEC == true
        var word = request.word
        word.account = word.account ?? callerHolder
        word.at = Self.catalogNow
        var result: CatalogLinkResult?
        do {
            try store.changeCatalog { book in
                if request.wholeDescription, let dump {
                    try book.withdrawDescription(of: dump, word: word)
                } else if request.withdraw {
                    guard case .firmware(let id) = request.target else { throw CatalogRefusal.noLink }
                    try book.withdraw(module, from: id, word: word)
                } else {
                    result = try book.name(module, isEC: isEC, dump: dump, to: request.target, word: word)
                }
            }
        } catch let refusal as CatalogRefusal {
            throw Self.refusal(refusal)
        }
        let after = try store.catalogBook()
        let answer = CatalogAnswer(book: after, published: states)
        var object = try Self.catalogObject(answer.module(module.hex), answer: answer, sourceDump: nil)
        object["catalogue_version"] = CatalogBook.currentSchema
        if let result {
            var made: [String: Any] = [:]
            if let device = result.madeDevice { made["device"] = device }
            if let firmware = result.madeFirmware { made["firmware"] = firmware }
            if !made.isEmpty { object["made"] = made }
            if result.identify { object["identify"] = true }
            if result.unchanged { object["unchanged"] = true }
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    // MARK: - The arguments, as the tools and the routes take them

    static func object(_ data: Data) throws -> [String: Any] {
        guard !data.isEmpty else { return [:] }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw catalogRefusal("bad_field", "the arguments are not a JSON object")
        }
        return object
    }

    static func text(_ object: [String: Any], _ key: String) throws -> String? {
        guard let value = object[key], !(value is NSNull) else { return nil }
        guard let text = value as? String else { throw catalogRefusal("bad_field", "`\(key)` is a string") }
        return text
    }

    /// §20's arguments: at most one of `board`, `firmware`, `module`,
    /// `unknown`, and a page.
    public static func catalogQuery(_ data: Data) throws -> CatalogQuery {
        let object = try object(data)
        var subjects: [CatalogQuery.Subject] = []
        if let board = try text(object, "board") { subjects.append(.board(board)) }
        if let firmware = try text(object, "firmware") { subjects.append(.firmware(firmware)) }
        if let module = try text(object, "module") { subjects.append(.module(module)) }
        if object["unknown"] as? Bool == true { subjects.append(.unknown) }
        guard subjects.count <= 1 else {
            throw catalogRefusal("one_subject", "give at most one of `board`, `firmware`, `module`, `unknown`")
        }
        let limit = (object["limit"] as? Int) ?? 50
        guard (1...200).contains(limit) else { throw catalogRefusal("bad_field", "`limit` is 1 to 200") }
        return CatalogQuery(subject: subjects.first ?? .all, after: try text(object, "after"), limit: limit)
    }

    /// §20.1's arguments. `word` is `dump`, `person` or `context`, with
    /// `quote`; the console's own word comes by its route, never here.
    public static func catalogLinkRequest(_ data: Data, console: Bool = false) throws -> CatalogLinkRequest {
        let object = try object(data)
        guard let module = try text(object, "module") else { throw catalogRefusal("bad_module", "`module` is required") }
        let withdraw = object["withdraw"] as? Bool ?? false
        let firmware = try text(object, "firmware")
        let device = object["device"] as? [String: Any]
        let dumpText = try text(object, "dump")
        let whole = withdraw && firmware == nil && device == nil && dumpText != nil
        guard whole || (firmware == nil) != (device == nil) else {
            throw catalogRefusal("one_target", "give one of `firmware` and `device`")
        }
        if withdraw, firmware == nil, !whole {
            throw catalogRefusal("one_target", "`withdraw` names the `firmware`, or the `dump` whose description goes")
        }
        let by: CatalogEvidence
        switch console ? "console" : try text(object, "word") {
        case "console": by = .console
        case "dump": by = .agentDump
        case "person": by = .agentPerson
        case "context": by = .agentContext
        default:
            throw catalogRefusal("no_word", "`word` is `dump`, `person` or `context`, with its `quote`")
        }
        let target: CatalogTarget
        if whole {
            target = .firmware("")
        } else if let firmware {
            target = .firmware(firmware)
        } else {
            let fields = device ?? [:]
            target = .device(CatalogDeviceSpec(board: try text(fields, "board"), vendor: try text(fields, "vendor"),
                                               model: try text(fields, "model"), version: try text(fields, "version"),
                                               chip: try text(fields, "chip")))
        }
        return CatalogLinkRequest(module: module, dump: try text(object, "dump"), target: target,
                                  word: CatalogWord(by: by, quote: try text(object, "quote")), withdraw: withdraw,
                                  wholeDescription: whole)
    }

    // MARK: - §8.5 by firmware (CATALOG C10)

    /// Every module linked under a listed `uefi` firmware, each once, by
    /// name; an `ec` or `other` firmware is refused: §8.5 never republishes
    /// an EC module.
    public func republishModules(firmware id: String) async throws -> [SHA256Digest] {
        let book = try store.catalogBook()
        let answer = CatalogAnswer(book: book, published: await catalogStatesNow())
        let firmware: CatalogAnswer.Firmware
        do {
            firmware = try answer.firmware(id)
        } catch let refusal as CatalogAnswer.Refusal {
            throw Self.refusal(refusal)
        }
        guard firmware.profile == .uefi else {
            throw Self.catalogRefusal("wrong_kind", "the republish job never republishes an EC module, and "
                + "\(id) is an \(firmware.profile.rawValue) firmware")
        }
        return (firmware.modules ?? []).map(\.module)
    }

    // MARK: - The console (the right `catalog`)

    /// The administrator's description of a dump (CATALOG C2, C3).
    public func describeCatalogDump(_ dump: SHA256Digest, file: String?, _ description: CatalogDescription,
                                    by account: String?) throws {
        let word = CatalogWord(by: .console, account: account, at: Self.catalogNow)
        do {
            try store.changeCatalog { book in
                book.record(dump: dump, file: file)
                try book.describe(dump: dump, description, word: word)
            }
        } catch let refusal as CatalogRefusal {
            throw Self.refusal(refusal)
        }
    }

    /// The console's description of a dump, as JSON: `dump`, `file`, and
    /// `board`, `vendor`, `model`, `version`, `chip`, `profile`.
    public func describeCatalogDump(_ data: Data, by account: String?) throws -> Data {
        let object = try Self.object(data)
        guard let text = try Self.text(object, "dump"), let dump = SHA256Digest(hex: text.lowercased()) else {
            throw Self.catalogRefusal("bad_field", "`dump` is a SHA-256")
        }
        // The profile is part of the description: given, or the one of the
        // dump's kept composition.
        let kept = try store.catalogBook().dump(dump).flatMap { found in
            (found.fingerprints ?? [:]).keys.compactMap(Int.init).sorted().last
                .flatMap { try? store.composition(of: dump, walk: $0) }
        }
        let given = try Self.text(object, "profile")
        guard let profile = given.map(CatalogProfile.init(rawValue:)) ?? kept?.profile else {
            throw Self.catalogRefusal("bad_field", "`profile` is uefi, ec or other, and is required")
        }
        let description = CatalogDescription(board: try Self.text(object, "board"), vendor: try Self.text(object, "vendor"),
                                             model: try Self.text(object, "model"), version: try Self.text(object, "version"),
                                             chip: try Self.text(object, "chip"), profile: profile)
        try describeCatalogDump(dump, file: try Self.text(object, "file"), description, by: account)
        let book = try store.catalogBook()
        return (try? JSONSerialization.data(withJSONObject: [
            "dump": dump.hex, "firmware": book.dumps.first { $0.sha256 == dump }?.firmware ?? NSNull()], options: [.sortedKeys])) ?? Data()
    }

    /// The console's link: the administrator's word (`word: console`).
    public func catalogLinkByConsole(_ data: Data, by account: String?) async throws -> Data {
        var request = try Self.catalogLinkRequest(data, console: true)
        request.word.account = account
        return try await catalogLink(request)
    }

    /// The book as JSON, for the console's forms: the dumps' descriptions,
    /// the devices and the firmware with their ids.
    public func catalogBookJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(try store.catalogBook())
    }

    /// The console's edits of the book (CATALOG C6, C7), each the
    /// administrator's: `device` (`id`, `board`, `vendor`, `model`, `note`),
    /// `firmware` (`id`, `version`, `chip`, `devices`), `merge` (`from`,
    /// `into`: two devices that are one).
    public func editCatalog(_ data: Data) throws -> Data {
        let object = try Self.object(data)
        do {
            try store.changeCatalog { book in
                switch try Self.text(object, "action") {
                case "device":
                    guard let id = try Self.text(object, "id") else { throw CatalogRefusal.badField("`id` names the device") }
                    try book.setDevice(id, board: try Self.text(object, "board"), vendor: try Self.text(object, "vendor"),
                                       model: try Self.text(object, "model"), note: try Self.text(object, "note"))
                case "firmware":
                    guard let id = try Self.text(object, "id") else { throw CatalogRefusal.badField("`id` names the firmware") }
                    let devices = object["devices"] as? [String] ?? book.firmware(id)?.devices ?? []
                    try book.setFirmware(id, version: try Self.text(object, "version"), chip: try Self.text(object, "chip"),
                                         devices: devices)
                case "merge":
                    guard let from = try Self.text(object, "from"), let into = try Self.text(object, "into") else {
                        throw CatalogRefusal.badField("`from` and `into` name the devices")
                    }
                    try book.mergeDevice(from, into: into)
                default:
                    throw CatalogRefusal.badField("`action` is device, firmware or merge")
                }
            }
        } catch let refusal as CatalogRefusal {
            throw Self.refusal(refusal)
        }
        return try catalogBookJSON()
    }

    /// What tells a firmware apart from the other firmware of its board and
    /// profile (CATALOG, Order 6): for each, the modules only one of the two
    /// holds, by the compositions of their dumps at a walk version both have.
    /// For the administrator to resolve a "Not identified" or a conflict.
    public func catalogDifferences(_ id: String) throws -> Data {
        let book = try store.catalogBook()
        guard let me = book.firmware(id), let here = book.place(of: me) else { throw Self.refusal(.noFirmware(id)) }
        func compositions(_ firmware: String) -> [Int: CatalogComposition] {
            var found: [Int: CatalogComposition] = [:]
            for dump in book.dumps where dump.firmware == firmware {
                for walk in (dump.fingerprints ?? [:]).keys.compactMap({ Int($0) }) where found[walk] == nil {
                    found[walk] = try? store.composition(of: dump.sha256, walk: walk)
                }
            }
            return found
        }
        func entries(_ composition: CatalogComposition) -> [String: String] {
            Dictionary(composition.entries.map { ($0.module.hex, $0.name ?? $0.kind) }, uniquingKeysWith: { first, _ in first })
        }
        let mine = compositions(id)
        var rows: [[String: Any]] = []
        for other in book.firmware where other.id != id && other.profile == me.profile {
            guard book.place(of: other)?.board == here.board else { continue }
            let theirs = compositions(other.id)
            guard let walk = Set(mine.keys).intersection(theirs.keys).max(),
                  let a = mine[walk], let b = theirs[walk] else {
                rows.append(["firmware": other.id, "compared": false])
                continue
            }
            let left = entries(a), right = entries(b)
            func list(_ keys: Set<String>, _ names: [String: String]) -> [[String: String]] {
                keys.sorted { (names[$0] ?? "", $0) < (names[$1] ?? "", $1) }.map { ["module": $0, "name": names[$0] ?? ""] }
            }
            rows.append(["firmware": other.id, "compared": true, "walk": walk,
                         "only_here": list(Set(left.keys).subtracting(right.keys), left),
                         "only_there": list(Set(right.keys).subtracting(left.keys), right)])
        }
        return try JSONSerialization.data(withJSONObject: ["firmware": id, "others": rows], options: [.sortedKeys])
    }

    /// The book, for the console's forms.
    public func catalogBook() throws -> CatalogBook { try store.catalogBook() }

    // MARK: - Answers

    static func countsObject(_ counts: CatalogAnswer.Counts) -> [String: Any] {
        ["mechanical": counts.mechanical, "partial": counts.partial, "complete": counts.complete]
    }

    static func moduleObject(_ module: CatalogAnswer.Module) -> [String: Any] {
        var object: [String: Any] = ["module": module.module.hex, "name": module.name,
                                     "readiness": module.readiness.catalogName]
        object["kind"] = module.kind ?? NSNull()
        object["revision"] = module.revision ?? NSNull()
        return object
    }

    static func firmwareObject(_ firmware: CatalogAnswer.Firmware) -> [String: Any] {
        var object: [String: Any] = ["id": firmware.id, "profile": firmware.profile.rawValue,
                                     "devices": firmware.devices, "counts": countsObject(firmware.counts)]
        object["version"] = firmware.version ?? NSNull()
        object["chip"] = firmware.chip ?? NSNull()
        if let instance = firmware.instance { object["instance"] = instance }
        if firmware.identify { object["identify"] = true }
        if !firmware.conflict.isEmpty { object["conflict"] = firmware.conflict }
        if let modules = firmware.modules { object["modules"] = modules.map(moduleObject) }
        return object
    }

    static func nodeObject(_ node: CatalogAnswer.BoardNode) -> [String: Any] {
        var object: [String: Any] = ["id": node.id, "board": node.board, "title": node.title,
                                     "firmware": node.firmware.map(firmwareObject)]
        object["model"] = node.model ?? NSNull()
        object["devices"] = node.devices.map { device -> [String: Any] in
            var row: [String: Any] = ["id": device.id]
            row["vendor"] = device.vendor ?? NSNull()
            row["model"] = device.model ?? NSNull()
            row["note"] = device.note ?? NSNull()
            return row
        }
        return object
    }

    static func namedObject(_ named: CatalogAnswer.Named) -> [String: Any] {
        var object: [String: Any] = ["id": named.id, "devices": named.devices]
        object["version"] = named.version ?? NSNull()
        if let instance = named.instance { object["instance"] = instance }
        return object
    }

    /// A module's links and sources; with `sourceDump`, that source alone as
    /// `source` (the create's `catalog`).
    static func catalogObject(_ found: (module: SHA256Digest, links: [CatalogAnswer.Link], sources: [CatalogAnswer.Source]),
                              answer: CatalogAnswer, sourceDump: SHA256Digest?) throws -> [String: Any] {
        let links = found.links.map { link -> [String: Any] in
            var object: [String: Any] = ["firmware": namedObject(link.firmware)]
            object["by"] = link.word?.by.rawValue ?? NSNull()
            object["account"] = link.word?.account ?? NSNull()
            object["at"] = link.word?.at ?? NSNull()
            object["quote"] = link.word?.quote ?? NSNull()
            return object
        }
        func sourceObject(_ source: CatalogAnswer.Source) -> [String: Any] {
            var object: [String: Any] = [:]
            object["dump"] = source.dump?.hex ?? NSNull()
            object["file"] = source.file ?? NSNull()
            object["firmware"] = source.firmware.map(namedObject) ?? NSNull()
            object["by"] = source.by
            return object
        }
        var object: [String: Any] = ["module": found.module.hex, "links": links]
        if let sourceDump {
            object["source"] = found.sources.first { $0.dump == sourceDump }.map(sourceObject) ?? NSNull()
        } else {
            object["sources"] = found.sources.map(sourceObject)
        }
        return object
    }
}
