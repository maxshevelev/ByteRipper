import Foundation

// The repository's catalogue (`Design/CATALOG.md`): boards, the firmware of
// each by version or as an instance, and the published modules linked to each.
// A dump is only material for a review: adding or removing one changes nothing
// here. A module's source — the dump it was made from — ties it to the
// firmware that dump describes, and publishing it makes the link (C3). It is
// an index, not a source of truth for a review (C7).
//
// The store keeps `catalog/book.json` (devices, firmware, dumps with their
// descriptions, ties and composition fingerprints, and sources) and
// `catalog/compositions/`, each dump's module identities per walk version,
// which tell two dumps of one board apart. Links are not records of their
// own: a module stands under a firmware while one of its sources has it
// ("A link rests on its sources"). Only the server writes; the mirror carries
// both.

/// How the catalogue reads a firmware (CATALOG "Firmware").
public enum CatalogProfile: String, Codable, CaseIterable, Sendable {
    /// A firmware image with UEFI volumes: its PE32/TE images are modules.
    case uefi
    /// An embedded controller's image: its EC firmware is the module.
    case ec
    /// Anything else (a USB controller's, a PD controller's, the PSP's).
    case other

    /// The profile a module of that kind is linked under (CATALOG C5).
    public static func of(moduleIsEC: Bool) -> CatalogProfile { moduleIsEC ? .ec : .uefi }
}

/// A board, with the model it is in when that is known (CATALOG "Device").
public struct CatalogDevice: Codable, Equatable, Sendable {
    public var id: String
    public var board: String
    public var vendor: String?
    public var model: String?
    public var note: String?

    public init(id: String, board: String, vendor: String? = nil, model: String? = nil, note: String? = nil) {
        self.id = id
        self.board = board
        self.vendor = vendor
        self.model = model
        self.note = note
    }
}

/// One version of one chip's firmware: the node modules stand under. With no
/// version it is an instance ("BIOS dump", "EC dump", or "Not identified").
public struct CatalogFirmware: Codable, Equatable, Sendable {
    public var id: String
    public var version: String?
    public var profile: CatalogProfile
    public var chip: String?
    /// At least one: the devices this build is the firmware of.
    public var devices: [String]
    /// An instance belongs to the dump it came from (C3).
    public var dump: SHA256Digest?
    /// An instance whose dump differs from its board's other firmware and
    /// names nothing that tells it from them (C3 "Not identified").
    public var identify: Bool?

    public init(id: String, version: String? = nil, profile: CatalogProfile, chip: String? = nil,
                devices: [String], dump: SHA256Digest? = nil, identify: Bool? = nil) {
        self.id = id
        self.version = version
        self.profile = profile
        self.chip = chip
        self.devices = devices
        self.dump = dump
        self.identify = identify
    }
}

/// Where a firmware is known from (CATALOG C2, §20.1 `word`).
public enum CatalogEvidence: String, Codable, Sendable {
    /// The administrator: a dump's description, or the Catalogue page.
    case console
    /// An agent, from the dump's own text (DMI, a board id, a version string).
    case agentDump = "agent_dump"
    /// An agent, on the person's words in the session.
    case agentPerson = "agent_person"
    /// An agent, from the session's context (a note the person wrote, a brief).
    case agentContext = "agent_context"
}

/// Who said it, when, and the quote of the evidence.
public struct CatalogWord: Codable, Equatable, Sendable {
    public var by: CatalogEvidence
    public var quote: String?
    public var account: String?
    public var at: String?

    public init(by: CatalogEvidence, quote: String? = nil, account: String? = nil, at: String? = nil) {
        self.by = by
        self.quote = quote
        self.account = account
        self.at = at
    }
}

/// A firmware as a dump's description names it. The board is required; an
/// empty other field is not known.
public struct CatalogDescription: Codable, Equatable, Sendable {
    public var board: String?
    public var vendor: String?
    public var model: String?
    public var version: String?
    public var chip: String?
    public var profile: CatalogProfile

    public init(board: String?, vendor: String? = nil, model: String? = nil, version: String? = nil,
                chip: String? = nil, profile: CatalogProfile) {
        self.board = board
        self.vendor = vendor
        self.model = model
        self.version = version
        self.chip = chip
        self.profile = profile
    }
}

/// Bytes given to the server for review: material, never a node of the
/// catalogue (CATALOG "Dump").
public struct CatalogDump: Codable, Equatable, Sendable {
    public var sha256: SHA256Digest
    /// The file's name, as a note.
    public var file: String?
    /// What the administrator wrote, or what an agent named for it (C2).
    public var description: CatalogDescription?
    /// Who described it: `console` for the administrator.
    public var describedBy: CatalogWord?
    /// The firmware its description first found or made (C3 "A dump is tied
    /// once").
    public var firmware: String?
    /// Its composition's fingerprint per walk version ("Composition"): equal
    /// fingerprints at one walk version are equal compositions.
    public var fingerprints: [String: SHA256Digest]?

    enum CodingKeys: String, CodingKey {
        case sha256, file, description, firmware, fingerprints
        case describedBy = "described_by"
    }

    public init(sha256: SHA256Digest, file: String? = nil) {
        self.sha256 = sha256
        self.file = file
    }

    /// Whether this dump's composition and `other`'s are known at a common
    /// walk version, and if so whether they are equal there.
    func sameComposition(as other: CatalogDump) -> Bool? {
        guard let mine = fingerprints, let theirs = other.fingerprints else { return nil }
        let common = Set(mine.keys).intersection(theirs.keys)
        guard !common.isEmpty else { return nil }
        return common.allSatisfy { mine[$0] == theirs[$0] }
    }
}

/// A dump a module is known to come from (CATALOG "Source"): recorded by
/// `ghidra_create` (`create`) or by the server's walk of a dump it holds
/// (`walk`, C4), once per module and dump whichever came first, or given on
/// the Catalogue page with no dump. It outlives its dump.
public struct CatalogSource: Codable, Equatable, Sendable {
    public var module: SHA256Digest
    /// Nil for a source the administrator gave with no dump.
    public var dump: SHA256Digest?
    public var isEC: Bool
    /// An EC image cut from a BIOS dump (C5): it never takes the dump's tie
    /// and never describes the dump.
    public var cut: Bool
    /// The firmware it gives the module; nil while none is known.
    public var firmware: String?
    /// How that firmware is known.
    public var word: CatalogWord?
    /// Firmware withdrawn from this source (C6): never given again.
    public var withdrawn: [String]
    /// How it was recorded: `create`, `walk`, or both. Nil in a book written
    /// before C4, whose sources were all a create's.
    public var by: [String]?

    enum CodingKeys: String, CodingKey {
        case module, dump, cut, firmware, word, withdrawn, by
        case isEC = "is_ec"
    }

    public static let byCreate = "create"
    public static let byWalk = "walk"

    /// How it was recorded, a book before C4 read as a create.
    public var ways: [String] { by ?? (dump == nil ? [] : [Self.byCreate]) }

    public init(module: SHA256Digest, dump: SHA256Digest?, isEC: Bool, cut: Bool = false, firmware: String? = nil,
                word: CatalogWord? = nil, withdrawn: [String] = []) {
        self.module = module
        self.dump = dump
        self.isEC = isEC
        self.cut = cut
        self.firmware = firmware
        self.word = word
        self.withdrawn = withdrawn
    }

    public var profile: CatalogProfile { CatalogProfile.of(moduleIsEC: isEC) }
}

public struct CatalogBook: Codable, Equatable, Sendable {
    public var schema: Int
    public var devices: [CatalogDevice]
    public var firmware: [CatalogFirmware]
    public var dumps: [CatalogDump]
    public var sources: [CatalogSource]
    public var nextID: Int

    public static let currentSchema = 1

    enum CodingKeys: String, CodingKey {
        case schema, devices, firmware, dumps, sources
        case nextID = "next_id"
    }

    public init(devices: [CatalogDevice] = [], firmware: [CatalogFirmware] = [], dumps: [CatalogDump] = [],
                sources: [CatalogSource] = [], nextID: Int = 1) {
        self.schema = Self.currentSchema
        self.devices = devices
        self.firmware = firmware
        self.dumps = dumps
        self.sources = sources
        self.nextID = nextID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decode(Int.self, forKey: .schema)
        // A newer book is refused, never guessed at (as a workspace is).
        guard schema <= Self.currentSchema else {
            throw CodeAnalysisError.io("catalog/book.json has schema \(schema); this build reads up to \(Self.currentSchema)")
        }
        devices = try container.decode([CatalogDevice].self, forKey: .devices)
        firmware = try container.decode([CatalogFirmware].self, forKey: .firmware)
        dumps = try container.decode([CatalogDump].self, forKey: .dumps)
        sources = try container.decode([CatalogSource].self, forKey: .sources)
        nextID = try container.decode(Int.self, forKey: .nextID)
    }

    public func device(_ id: String) -> CatalogDevice? { devices.first { $0.id == id } }
    public func firmware(_ id: String) -> CatalogFirmware? { firmware.first { $0.id == id } }
    public func dump(_ sha256: SHA256Digest) -> CatalogDump? { dumps.first { $0.sha256 == sha256 } }
    public func sources(of module: SHA256Digest) -> [CatalogSource] { sources.filter { $0.module == module } }
    public func source(_ module: SHA256Digest, _ dump: SHA256Digest?) -> CatalogSource? {
        sources.first { $0.module == module && $0.dump == dump }
    }

    /// The firmware a module stands under, each once.
    public func firmware(of module: SHA256Digest) -> [String] {
        var seen = Set<String>()
        return sources(of: module).compactMap(\.firmware).filter { seen.insert($0).inserted }
    }

    /// The boards known for a module (C2), published or not: of the firmware
    /// its sources give and of their dumps' descriptions; a source whose
    /// firmware was withdrawn has none, whatever its dump says (C3). Written
    /// alike, so two names are compared as C3 says.
    public func boards(of module: SHA256Digest) -> Set<String> {
        var names: [String] = []
        for source in sources(of: module) {
            if let id = source.firmware, let known = firmware(id) {
                names += known.devices.compactMap { device($0)?.board }
            }
            if source.firmware != nil || source.withdrawn.isEmpty,
               let sha256 = source.dump, let board = dump(sha256)?.description?.board { names.append(board) }
        }
        return Set(names.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
    }

    /// The modules standing under a firmware, each once.
    public func modules(in firmware: String) -> [SHA256Digest] {
        var seen = Set<SHA256Digest>()
        return sources.filter { $0.firmware == firmware }.map(\.module).filter { seen.insert($0).inserted }
    }

    /// Every module the book has a source of.
    public var modules: Set<SHA256Digest> { Set(sources.map(\.module)) }

    /// A firmware's board and model, by its first device.
    public func place(of firmware: CatalogFirmware) -> (board: String, model: String?)? {
        guard let device = firmware.devices.first.flatMap(device) else { return nil }
        return (device.board, device.model)
    }

    /// The other firmware of its board, profile, model and version whose
    /// compositions differ (§20 `conflict`).
    public func conflicts(of id: String) -> [String] {
        guard let me = firmware(id), let version = me.version, let here = place(of: me) else { return [] }
        return firmware.filter { other in
            guard other.id != id, other.profile == me.profile, Self.same(other.version, version),
                  let there = place(of: other), Self.same(there.board, here.board) else { return false }
            return Self.sameModel(there.model, here.model)
        }.map(\.id)
    }
}

/// Why the book refused a change: a code of TOOL_CONTRACTS §20.1, or of the
/// console's forms.
public enum CatalogRefusal: Error, Equatable, CustomStringConvertible {
    case noDevice(String)
    case noFirmware(String)
    case noDump(String)
    case noSource
    case whichDump
    case described
    case noLink
    case wrongKind
    case noWord
    case noBoard
    case badField(String)

    public var code: String {
        switch self {
        case .noDevice: return "no_device"
        case .noFirmware: return "no_firmware"
        case .noDump: return "no_dump"
        case .noSource: return "no_source"
        case .whichDump: return "which_dump"
        case .described: return "described"
        case .noLink: return "no_link"
        case .wrongKind: return "wrong_kind"
        case .noWord: return "no_word"
        case .noBoard: return "no_board"
        case .badField: return "bad_field"
        }
    }

    public var description: String {
        switch self {
        case .noDevice(let id): return "no device \(id)"
        case .noFirmware(let id): return "no firmware \(id)"
        case .noDump(let hex): return "no dump \(hex)"
        case .noSource: return "the module was made from no dump the server knows of"
        case .whichDump: return "the module has several sources with no firmware known: name the dump"
        case .described: return "the dump's description is the person's word: the administrator corrects it in the console"
        case .noLink: return "no such link"
        case .wrongKind: return "an EC module is linked only to an ec firmware, a PE32/TE module only to a uefi one"
        case .noWord: return "a firmware is named with its evidence and a quote of it"
        case .noBoard: return "the board is required: it is never accepted as not known"
        case .badField(let what): return what
        }
    }
}

/// A firmware as a link call describes it (§20.1 `device`).
public struct CatalogDeviceSpec: Equatable, Sendable {
    public var board: String?
    public var vendor: String?
    public var model: String?
    public var version: String?
    public var chip: String?

    public init(board: String?, vendor: String? = nil, model: String? = nil, version: String? = nil,
                chip: String? = nil) {
        self.board = board
        self.vendor = vendor
        self.model = model
        self.version = version
        self.chip = chip
    }
}

public enum CatalogTarget: Equatable, Sendable {
    case firmware(String)
    case device(CatalogDeviceSpec)
}

/// What a link call did (§20.1 "Answers").
public struct CatalogLinkResult: Equatable, Sendable {
    public var source: CatalogSource
    public var madeDevice: String?
    public var madeFirmware: String?
    /// The dump still has to be told from its board's other firmware.
    public var identify: Bool
    public var unchanged: Bool
}

extension CatalogBook {
    private mutating func mint(_ prefix: String) -> String {
        defer { nextID += 1 }
        return "\(prefix)\(nextID)"
    }

    static func text(_ value: String?, _ what: String) throws -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty else { return nil }
        guard trimmed.count <= 200 else { throw CatalogRefusal.badField("\(what) is longer than 200 characters") }
        return trimmed
    }

    /// Fields compared without case and surrounding spaces.
    static func same(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return a.trimmingCharacters(in: .whitespaces).lowercased() == b.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Two models equal, an empty one equal to an empty one.
    static func sameModel(_ a: String?, _ b: String?) -> Bool { a == nil ? b == nil : same(a, b) }

    private func checkDevices(_ ids: [String]) throws {
        guard !ids.isEmpty else { throw CatalogRefusal.badField("a firmware is some device's") }
        for id in ids where device(id) == nil { throw CatalogRefusal.noDevice(id) }
        guard Set(ids).count == ids.count else { throw CatalogRefusal.badField("a device is named twice") }
    }

    static func cleaned(_ description: CatalogDescription) throws -> CatalogDescription {
        guard let board = try text(description.board, "the board") else { throw CatalogRefusal.noBoard }
        return CatalogDescription(board: board, vendor: try text(description.vendor, "the vendor"),
                                  model: try text(description.model, "the model"),
                                  version: try text(description.version, "the version"),
                                  chip: try text(description.chip, "the chip"), profile: description.profile)
    }

    private func onBoard(_ firmware: CatalogFirmware, _ board: String) -> Bool {
        firmware.devices.contains { device($0).map { Self.same($0.board, board) } ?? false }
    }

    // MARK: - Finding or making a firmware (C3, C5)

    /// The device of a board and model: found, or made.
    private mutating func device(board: String, model: String?, vendor: String?, made: inout String?) -> String {
        if let found = devices.first(where: { Self.same($0.board, board) && Self.sameModel($0.model, model) }) {
            if found.vendor == nil, let vendor, let at = devices.firstIndex(where: { $0.id == found.id }) {
                devices[at].vendor = vendor
            }
            return found.id
        }
        let id = mint("dev")
        devices.append(CatalogDevice(id: id, board: board, vendor: vendor, model: model))
        made = id
        return id
    }

    /// The firmware a description names for a module of `profile` made from
    /// `dump` (C3, C5): an EC module the board's ec firmware already holds;
    /// then a dump of equal composition's firmware; then by board, model and
    /// version; else made, "Not identified" when the dump differs from its
    /// board's other firmware and names nothing that tells it from them.
    private mutating func firmware(for description: CatalogDescription, profile: CatalogProfile,
                                   module: SHA256Digest?, dump: SHA256Digest?, isEC: Bool,
                                   madeDevice: inout String?, madeFirmware: inout String?) -> String {
        let board = description.board ?? ""
        let mine = dump.flatMap { self.dump($0) }
        let boardFirmware = firmware.filter { $0.profile == profile && onBoard($0, board) }
        // C5: the same EC module is the same EC firmware.
        if isEC, description.version == nil, let module,
           let held = boardFirmware.first(where: { candidate in sources(of: module).contains { $0.firmware == candidate.id } }) {
            return held.id
        }
        // C3: first by composition.
        if let mine {
            for other in dumps where other.sha256 != mine.sha256 {
                guard let tied = other.firmware, boardFirmware.contains(where: { $0.id == tied }),
                      mine.sameComposition(as: other) == true else { continue }
                return tied
            }
        }
        // Then by the description: an empty version never matches.
        let deviceID = device(board: board, model: description.model, vendor: description.vendor, made: &madeDevice)
        if let version = description.version,
           let found = boardFirmware.first(where: { candidate in
               candidate.devices.contains(deviceID) && Self.same(candidate.version, version)
                   && !dumps.contains { $0.firmware == candidate.id && mine.map($0.sameComposition) == false }
           }) {
            return found.id
        }
        if description.version == nil, let dump,
           let found = boardFirmware.first(where: { $0.version == nil && $0.dump == dump }) {
            return found.id
        }
        // Not identified: the dump differs from the firmware of its board at
        // a walk version they share (or it is an EC image, whose module is
        // its composition), and names no version and no model the others
        // lack. With no walk version in common it is compared by its
        // description only.
        let compared = isEC || mine.map { mine in
            dumps.contains { other in
                other.sha256 != mine.sha256 && other.firmware.map { tied in boardFirmware.contains { $0.id == tied } } == true
                    && mine.sameComposition(as: other) == false
            }
        } == true
        let tellsApart = description.version != nil
            || (description.model != nil && !boardFirmware.contains { Self.sameModel(place(of: $0)?.model, description.model) })
        let identify = compared && !boardFirmware.isEmpty && !tellsApart
        let id = mint("fw")
        firmware.append(CatalogFirmware(id: id, version: description.version, profile: profile, chip: description.chip,
                                        devices: [deviceID], dump: description.version == nil ? dump : nil,
                                        identify: identify ? true : nil))
        madeFirmware = id
        return id
    }

    /// The firmware a cut EC image takes from its BIOS dump's description
    /// (C5): the dump's board and model, the profile ec, no version.
    private mutating func cutFirmware(_ description: CatalogDescription, module: SHA256Digest, dump: SHA256Digest)
        -> String {
        var device: String?
        var made: String?
        let ec = CatalogDescription(board: description.board, vendor: description.vendor, model: description.model,
                                    profile: .ec)
        return firmware(for: ec, profile: .ec, module: module, dump: dump, isEC: true, madeDevice: &device,
                        madeFirmware: &made)
    }

    /// Gives a described dump's firmware to every source of it that has
    /// none and never had it withdrawn, tying the dump on the way.
    private mutating func resolve(dump sha256: SHA256Digest) {
        guard let at = dumps.firstIndex(where: { $0.sha256 == sha256 }),
              let description = dumps[at].description else { return }
        for index in sources.indices where sources[index].dump == sha256 && sources[index].firmware == nil {
            let source = sources[index]
            let id: String
            if source.cut {
                guard description.profile == .uefi else { continue }
                id = cutFirmware(description, module: source.module, dump: sha256)
            } else {
                guard source.profile == description.profile else { continue }
                if let tied = dumps[at].firmware {
                    id = tied
                } else {
                    var device: String?
                    var made: String?
                    id = firmware(for: description, profile: description.profile, module: source.module, dump: sha256,
                                  isEC: source.isEC, madeDevice: &device, madeFirmware: &made)
                    dumps[at].firmware = id
                }
            }
            guard !source.withdrawn.contains(id) else { continue }
            sources[index].firmware = id
            sources[index].word = dumps[at].describedBy
        }
    }

    /// A firmware no source has goes, its dumps untied; a device with no
    /// firmware goes (C6).
    private mutating func sweep() {
        let held = Set(sources.compactMap(\.firmware))
        firmware.removeAll { !held.contains($0.id) }
        let kept = Set(firmware.map(\.id))
        for index in dumps.indices where dumps[index].firmware.map({ !kept.contains($0) }) == true {
            dumps[index].firmware = nil
        }
        let used = Set(firmware.flatMap(\.devices))
        devices.removeAll { !used.contains($0.id) }
    }

    // MARK: - Dumps

    /// A dump as its bytes arrive, or as the app names it. Recording one
    /// changes nothing in the catalogue.
    public mutating func record(dump sha256: SHA256Digest, file: String?) {
        if let index = dumps.firstIndex(where: { $0.sha256 == sha256 }) {
            if dumps[index].file == nil { dumps[index].file = try? Self.text(file, "the file") }
            return
        }
        dumps.append(CatalogDump(sha256: sha256, file: try? Self.text(file, "the file")))
    }

    /// A dump's composition at a walk version, by its fingerprint. The first
    /// one at a version is kept; a later one that differs is not taken, and
    /// false is returned (§20.2 `bad_composition`).
    @discardableResult
    public mutating func setComposition(of sha256: SHA256Digest, walk: Int, fingerprint: SHA256Digest) -> Bool {
        record(dump: sha256, file: nil)
        let at = dumps.firstIndex { $0.sha256 == sha256 }!
        let key = String(walk)
        if let kept = dumps[at].fingerprints?[key] { return kept == fingerprint }
        dumps[at].fingerprints = (dumps[at].fingerprints ?? [:]).merging([key: fingerprint]) { first, _ in first }
        return true
    }

    /// A dump removed from the console: its record goes once no source names
    /// it; nothing in the catalogue changes (CATALOG "Dump").
    public mutating func forget(dump sha256: SHA256Digest) {
        guard !sources.contains(where: { $0.dump == sha256 }) else { return }
        dumps.removeAll { $0.sha256 == sha256 }
    }

    /// The administrator's description of a dump (C2, C3 "One place to
    /// correct").
    public mutating func describe(dump sha256: SHA256Digest, _ description: CatalogDescription, word: CatalogWord) throws {
        guard let at = dumps.firstIndex(where: { $0.sha256 == sha256 }) else { throw CatalogRefusal.noDump(sha256.hex) }
        let clean = try Self.cleaned(description)
        // A tied dump keeps its profile: its modules are of that kind.
        if let old = dumps[at].description, dumps[at].firmware != nil, old.profile != clean.profile {
            throw CatalogRefusal.badField("a tied dump keeps its profile")
        }
        redescribe(at, clean, word: word)
    }

    /// Untied: its sources take the description. Tied and alone at its
    /// firmware, or an edit of an ec firmware's version or chip on the same
    /// device: the firmware or its device is edited. Tied with other dumps:
    /// the dump and its sources move to what the new description finds or
    /// makes.
    private mutating func redescribe(_ at: Int, _ clean: CatalogDescription, word: CatalogWord) {
        let sha256 = dumps[at].sha256
        dumps[at].description = clean
        dumps[at].describedBy = word
        defer { sweep() }
        guard let tied = dumps[at].firmware, let fwAt = firmware.firstIndex(where: { $0.id == tied }) else {
            resolve(dump: sha256)
            return
        }
        let alone = !dumps.contains { $0.sha256 != sha256 && $0.firmware == tied }
        let deviceID = firmware[fwAt].devices.first ?? ""
        let sameDevice = device(deviceID).map {
            Self.same($0.board, clean.board) && Self.sameModel($0.model, clean.model)
        } ?? false
        if alone || (firmware[fwAt].profile == .ec && sameDevice) {
            firmware[fwAt].version = clean.version
            firmware[fwAt].chip = clean.chip
            if clean.version != nil { firmware[fwAt].dump = nil }
            if clean.version != nil || clean.model != nil { firmware[fwAt].identify = nil }
            if !sameDevice {
                var made: String?
                let moved = device(board: clean.board ?? "", model: clean.model, vendor: clean.vendor, made: &made)
                firmware[fwAt].devices = firmware[fwAt].devices.map { $0 == deviceID ? moved : $0 }
            }
            for index in sources.indices where sources[index].dump == sha256 && !sources[index].cut
                && sources[index].firmware == tied {
                sources[index].word = word
            }
            return
        }
        var madeDevice: String?
        var madeFirmware: String?
        dumps[at].firmware = nil
        let moved = firmware(for: clean, profile: clean.profile, module: nil, dump: sha256, isEC: clean.profile == .ec,
                             madeDevice: &madeDevice, madeFirmware: &madeFirmware)
        dumps[at].firmware = moved
        for index in sources.indices where sources[index].dump == sha256 && !sources[index].cut
            && sources[index].firmware == tied {
            sources[index].firmware = moved
            sources[index].word = word
        }
    }

    // MARK: - Sources (`ghidra_create`, §20.2)

    /// `ghidra_create` made or opened `module` from `dump`: its source, once,
    /// and the firmware its dump's description gives it. An existing source
    /// is left as it is.
    @discardableResult
    public mutating func made(_ module: SHA256Digest, isEC: Bool, from dump: SHA256Digest, cut: Bool,
                              file: String? = nil) -> CatalogSource {
        record(dump: dump, file: file)
        if let at = sources.firstIndex(where: { $0.module == module && $0.dump == dump }) {
            if !sources[at].ways.contains(CatalogSource.byCreate) {
                sources[at].by = sources[at].ways + [CatalogSource.byCreate]
            }
            return sources[at]
        }
        var made = CatalogSource(module: module, dump: dump, isEC: isEC, cut: cut && isEC)
        made.by = [CatalogSource.byCreate]
        sources.append(made)
        resolve(dump: dump)
        return source(module, dump)!
    }

    /// The server's walk found `module` in `dump`, a dump it holds (C4): a
    /// `walk` source, once, given the firmware the dump's description finds.
    /// A source already there only learns the way; a firmware withdrawn from
    /// it is not given again (C6).
    @discardableResult
    public mutating func found(_ module: SHA256Digest, isEC: Bool, in dump: SHA256Digest, cut: Bool) -> CatalogSource {
        record(dump: dump, file: nil)
        if let at = sources.firstIndex(where: { $0.module == module && $0.dump == dump }) {
            if !sources[at].ways.contains(CatalogSource.byWalk) {
                sources[at].by = sources[at].ways + [CatalogSource.byWalk]
            }
            return sources[at]
        }
        var found = CatalogSource(module: module, dump: dump, isEC: isEC, cut: cut && isEC)
        found.by = [CatalogSource.byWalk]
        sources.append(found)
        resolve(dump: dump)
        return source(module, dump)!
    }

    /// An agent's description of a dump withdrawn as a whole, on the
    /// person's word (C6): the description and the tie go, and with them
    /// every link of that dump's sources that rests only on them, however
    /// they were recorded. The sources stay, with no firmware.
    public mutating func withdrawDescription(of dump: SHA256Digest, word: CatalogWord) throws {
        if word.by != .console, word.by != .agentPerson { throw CatalogRefusal.noWord }
        guard let at = dumps.firstIndex(where: { $0.sha256 == dump }) else { throw CatalogRefusal.noLink }
        guard let described = dumps[at].describedBy else { throw CatalogRefusal.noLink }
        guard described.by != .console else { throw CatalogRefusal.described }
        let tie = dumps[at].firmware
        for index in sources.indices where sources[index].dump == dump {
            let rests = sources[index].cut ? sources[index].word == described
                : (tie != nil && sources[index].firmware == tie)
            guard rests else { continue }
            sources[index].firmware = nil
            sources[index].word = nil
        }
        dumps[at].description = nil
        dumps[at].describedBy = nil
        dumps[at].firmware = nil
        sweep()
    }

    /// Whether a source's firmware is an instance "Not identified".
    public func needsIdentity(_ source: CatalogSource) -> Bool {
        source.firmware.flatMap { firmware($0) }?.identify == true
    }

    // MARK: - Naming a firmware (§20.1, and the Catalogue page)

    @discardableResult
    public mutating func name(_ module: SHA256Digest, isEC: Bool, dump: SHA256Digest?, to target: CatalogTarget,
                              word: CatalogWord) throws -> CatalogLinkResult {
        let quote = try Self.text(word.quote, "the quote")
        if word.by != .console, quote == nil { throw CatalogRefusal.noWord }
        var word = word
        word.quote = quote
        let profile = CatalogProfile.of(moduleIsEC: isEC)

        let index = try sourceIndex(module, isEC: isEC, dump: dump, word: word)
        let source = sources[index]
        let dumpAt = source.dump.flatMap { sha in dumps.firstIndex { $0.sha256 == sha } }

        var madeDevice: String?
        var madeFirmware: String?
        let id: String
        switch target {
        case .firmware(let wanted):
            guard let found = firmware(wanted) else { throw CatalogRefusal.noFirmware(wanted) }
            guard found.profile == profile else { throw CatalogRefusal.wrongKind }
            if source.firmware == wanted {
                return CatalogLinkResult(source: source, madeDevice: nil, madeFirmware: nil,
                                         identify: needsIdentity(source), unchanged: true)
            }
            try guardDescribed(source: source, dumpAt: dumpAt, word: word)
            id = wanted
        case .device(let spec):
            guard let board = try Self.text(spec.board, "the board") else { throw CatalogRefusal.noBoard }
            let named = CatalogDescription(board: board, vendor: try Self.text(spec.vendor, "the vendor"),
                                           model: try Self.text(spec.model, "the model"),
                                           version: source.cut ? nil : try Self.text(spec.version, "the version"),
                                           chip: try Self.text(spec.chip, "the chip"), profile: profile)
            if let current = source.firmware, matches(current, named) {
                return CatalogLinkResult(source: source, madeDevice: nil, madeFirmware: nil,
                                         identify: needsIdentity(source), unchanged: true)
            }
            // Identifying: the named fields fill what the description left
            // empty, whoever described it, and edit its instance.
            if needsIdentity(source), !source.cut, let dumpAt, let old = dumps[dumpAt].description,
               Self.same(old.board, named.board) {
                var filled = old
                for (mine, theirs) in [(\CatalogDescription.model, named.model), (\.version, named.version),
                                       (\.vendor, named.vendor), (\.chip, named.chip)] {
                    guard let theirs else { continue }
                    if let present = filled[keyPath: mine] {
                        if !Self.same(present, theirs) { try guardDescribed(source: source, dumpAt: dumpAt, word: word) }
                    }
                    filled[keyPath: mine] = theirs
                }
                redescribe(dumpAt, filled, word: dumps[dumpAt].describedBy?.by == .console ? dumps[dumpAt].describedBy! : word)
                let now = sources[index]
                return CatalogLinkResult(source: now, madeDevice: nil, madeFirmware: nil, identify: needsIdentity(now),
                                         unchanged: false)
            }
            try guardDescribed(source: source, dumpAt: dumpAt, word: word)
            let describes = !source.cut && dumpAt.map { dumps[$0].describedBy?.by != .console } ?? false
            if describes, let dumpAt { dumps[dumpAt].firmware = nil }
            id = firmware(for: named, profile: profile, module: module, dump: source.dump, isEC: isEC,
                          madeDevice: &madeDevice, madeFirmware: &madeFirmware)
            if describes, let dumpAt {
                dumps[dumpAt].description = named
                dumps[dumpAt].describedBy = word
            }
        }
        let old = source.firmware
        sources[index].firmware = id
        sources[index].word = word
        sources[index].withdrawn.removeAll { $0 == id }
        if !source.cut, let dumpAt, dumps[dumpAt].describedBy?.by != .console || dumps[dumpAt].description == nil {
            // The dump's tie follows, and so do its other sources of this
            // kind that had none or had the old tie.
            let tied = dumps[dumpAt].firmware
            dumps[dumpAt].firmware = id
            if dumps[dumpAt].description == nil, let fw = firmware(id), let dev = device(fw.devices.first ?? "") {
                dumps[dumpAt].description = CatalogDescription(board: dev.board, vendor: dev.vendor, model: dev.model,
                                                               version: fw.version, chip: fw.chip, profile: fw.profile)
                dumps[dumpAt].describedBy = word
            }
            for other in sources.indices where other != index && sources[other].dump == source.dump
                && !sources[other].cut && sources[other].profile == profile
                && (sources[other].firmware == nil || sources[other].firmware == tied || sources[other].firmware == old)
                && !sources[other].withdrawn.contains(id) {
                sources[other].firmware = id
                sources[other].word = word
            }
        }
        sweep()
        return CatalogLinkResult(source: sources[index], madeDevice: madeDevice, madeFirmware: madeFirmware,
                                 identify: needsIdentity(sources[index]), unchanged: false)
    }

    /// Which source a call means (§20.1 `dump`, `no_source`, `which_dump`);
    /// the console with no source makes one with no dump.
    private mutating func sourceIndex(_ module: SHA256Digest, isEC: Bool, dump: SHA256Digest?,
                                      word: CatalogWord) throws -> Int {
        if let dump {
            guard let found = sources.firstIndex(where: { $0.module == module && $0.dump == dump }) else {
                throw CatalogRefusal.noSource
            }
            return found
        }
        let mine = sources.indices.filter { sources[$0].module == module }
        let open = mine.filter { sources[$0].firmware == nil || needsIdentity(sources[$0]) }
        if open.count == 1 { return open[0] }
        if open.count > 1 { throw CatalogRefusal.whichDump }
        if mine.count == 1 { return mine[0] }
        if mine.isEmpty, word.by == .console {
            sources.append(CatalogSource(module: module, dump: nil, isEC: isEC))
            return sources.count - 1
        }
        if mine.isEmpty { throw CatalogRefusal.noSource }
        throw CatalogRefusal.whichDump
    }

    private func matches(_ id: String, _ description: CatalogDescription) -> Bool {
        guard let fw = firmware(id), let here = place(of: fw), fw.profile == description.profile else { return false }
        let version = fw.version == nil ? description.version == nil : Self.same(fw.version, description.version)
        return version && Self.same(here.board, description.board) && Self.sameModel(here.model, description.model)
    }

    /// An administrator's description is corrected only in the console; an
    /// agent's is replaced only on the person's word (§20.1 `described`).
    private func guardDescribed(source: CatalogSource, dumpAt: Int?, word: CatalogWord) throws {
        guard word.by != .console, !source.cut, let dumpAt, let by = dumps[dumpAt].describedBy?.by else { return }
        if by == .console { throw CatalogRefusal.described }
        if word.by != .agentPerson { throw CatalogRefusal.described }
    }

    /// Withdraws the module's link to a firmware (C6).
    public mutating func withdraw(_ module: SHA256Digest, from id: String, word: CatalogWord) throws {
        if word.by != .console, word.by != .agentPerson { throw CatalogRefusal.noWord }
        let hits = sources.indices.filter { sources[$0].module == module && sources[$0].firmware == id }
        guard !hits.isEmpty else { throw CatalogRefusal.noLink }
        for index in hits {
            sources[index].firmware = nil
            sources[index].word = nil
            sources[index].withdrawn.append(id)
            guard let dump = sources[index].dump, !sources[index].cut,
                  let at = dumps.firstIndex(where: { $0.sha256 == dump }), dumps[at].firmware == id,
                  let by = dumps[at].describedBy?.by, by != .console else { continue }
            let rests = sources.contains { $0.dump == dump && $0.module != module && $0.firmware == id }
            if !rests {
                dumps[at].description = nil
                dumps[at].describedBy = nil
                dumps[at].firmware = nil
            }
        }
        sweep()
    }

    // MARK: - The Catalogue page's forms

    /// Filling a field in moves no module and merges no device.
    public mutating func setDevice(_ id: String, board: String?, vendor: String?, model: String?,
                                   note: String?) throws {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { throw CatalogRefusal.noDevice(id) }
        guard let board = try Self.text(board, "the board") else { throw CatalogRefusal.noBoard }
        devices[index].board = board
        devices[index].vendor = try Self.text(vendor, "the vendor")
        devices[index].model = try Self.text(model, "the model")
        devices[index].note = try Self.text(note, "the note")
    }

    /// The administrator's merge: `from`'s firmware become `into`'s, and
    /// `from` goes.
    public mutating func mergeDevice(_ from: String, into: String) throws {
        guard device(from) != nil else { throw CatalogRefusal.noDevice(from) }
        guard device(into) != nil else { throw CatalogRefusal.noDevice(into) }
        guard from != into else { throw CatalogRefusal.badField("a device is merged into another") }
        for index in firmware.indices where firmware[index].devices.contains(from) {
            firmware[index].devices = firmware[index].devices.map { $0 == from ? into : $0 }
            var seen = Set<String>()
            firmware[index].devices = firmware[index].devices.filter { seen.insert($0).inserted }
        }
        devices.removeAll { $0.id == from }
    }

    /// The version and the chip may be filled in later: an instance keeps its
    /// modules. The profile is the firmware's for good.
    public mutating func setFirmware(_ id: String, version: String?, chip: String?, devices: [String]) throws {
        guard let index = firmware.firstIndex(where: { $0.id == id }) else { throw CatalogRefusal.noFirmware(id) }
        try checkDevices(devices)
        firmware[index].version = try Self.text(version, "the version")
        firmware[index].chip = try Self.text(chip, "the chip")
        firmware[index].devices = devices
        if firmware[index].version != nil {
            firmware[index].dump = nil
            firmware[index].identify = nil
        }
        sweep()
    }
}

/// One module a dump holds, as the walk reads it (CATALOG "Composition").
public struct CatalogEntry: Codable, Equatable, Sendable {
    /// The module's name: the SHA-256 `ghidra_create` gives a module made of
    /// these bytes (CATALOG C1).
    public var module: SHA256Digest
    /// The FFS file's name, or the EC image's own; nil when it has none.
    public var name: String?
    /// The FFS file type (`PEIM`, `DXE driver`, `SEC core`…) or `EC`.
    public var kind: String
    /// In a `uefi` dump: the node path of names.
    public var path: [String]?
    /// Beside `path`, at each level: which of the siblings of that name the
    /// node is, from 0. Two copies of a volume, or two images of one file,
    /// share every name; this tells their places apart, and an extra file of
    /// another name does not shift it. Nil in a composition written before it
    /// was kept: every level 0.
    public var occurrence: [Int]?
    /// The FFS file's GUID, in a `uefi` dump.
    public var guid: String?
    /// In an `ec` dump: where the image starts in the dump, and E1's extent.
    public var offset: Int?
    public var extent: Int?

    public init(module: SHA256Digest, name: String?, kind: String, path: [String]? = nil,
                occurrence: [Int]? = nil, guid: String? = nil, offset: Int? = nil, extent: Int? = nil) {
        self.module = module
        self.name = name
        self.kind = kind
        self.path = path
        self.occurrence = occurrence
        self.guid = guid
        self.offset = offset
        self.extent = extent
    }
}

/// What one dump holds, computed from its bytes by one version of the walk.
public struct CatalogComposition: Codable, Equatable, Sendable {
    public var schema: Int
    public var dump: SHA256Digest
    public var profile: CatalogProfile
    public var walk: Int
    public var entries: [CatalogEntry]

    public static let currentSchema = 1

    public init(dump: SHA256Digest, profile: CatalogProfile, walk: Int, entries: [CatalogEntry]) {
        self.schema = Self.currentSchema
        self.dump = dump
        self.profile = profile
        self.walk = walk
        self.entries = entries
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decode(Int.self, forKey: .schema)
        guard schema <= Self.currentSchema else {
            throw CodeAnalysisError.io("a composition has schema \(schema); this build reads up to \(Self.currentSchema)")
        }
        dump = try container.decode(SHA256Digest.self, forKey: .dump)
        profile = try container.decode(CatalogProfile.self, forKey: .profile)
        walk = try container.decode(Int.self, forKey: .walk)
        entries = try container.decode([CatalogEntry].self, forKey: .entries)
    }

    enum CodingKeys: String, CodingKey { case schema, dump, profile, walk, entries }
}

/// Every module the server's walk found in a dump it holds (CATALOG C4): the
/// composition's, and the EC images of a BIOS flash, which the composition
/// leaves out (C5). Kept per dump and walk version beside the composition, it
/// is the index from a module's identity to the held dumps holding it.
public struct CatalogFinds: Codable, Equatable, Sendable {
    public var schema: Int
    public var dump: SHA256Digest
    public var profile: CatalogProfile
    public var walk: Int
    public var entries: [CatalogEntry]

    public static let currentSchema = 1

    public init(dump: SHA256Digest, profile: CatalogProfile, walk: Int, entries: [CatalogEntry]) {
        self.schema = Self.currentSchema
        self.dump = dump
        self.profile = profile
        self.walk = walk
        self.entries = entries
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decode(Int.self, forKey: .schema)
        guard schema <= Self.currentSchema else {
            throw CodeAnalysisError.io("a dump's finds have schema \(schema); this build reads up to \(Self.currentSchema)")
        }
        dump = try container.decode(SHA256Digest.self, forKey: .dump)
        profile = try container.decode(CatalogProfile.self, forKey: .profile)
        walk = try container.decode(Int.self, forKey: .walk)
        entries = try container.decode([CatalogEntry].self, forKey: .entries)
    }

    enum CodingKeys: String, CodingKey { case schema, dump, profile, walk, entries }

    /// Whether an entry is an EC image cut from a BIOS dump (C5).
    public func isCut(_ entry: CatalogEntry) -> Bool { entry.kind == "EC" && profile == .uefi }
}

extension CatalogComposition {
    /// The composition's fingerprint: the SHA-256 of its module identities,
    /// each once, sorted. Two equal fingerprints are two equal compositions.
    public var fingerprint: SHA256Digest {
        SHA256Digest(data: Data(Set(entries.map(\.module.hex)).sorted().joined(separator: "\n").utf8))
    }
}

extension ContentStore {
    public var catalogURL: URL { root.appendingPathComponent("catalog", isDirectory: true) }
    var catalogBookURL: URL { catalogURL.appendingPathComponent("book.json", isDirectory: false) }
    var compositionsURL: URL { catalogURL.appendingPathComponent("compositions", isDirectory: true) }

    func compositionURL(_ dump: SHA256Digest, walk: Int) -> URL {
        compositionsURL.appendingPathComponent("\(dump.hex)-w\(walk).json", isDirectory: false)
    }

    /// The book; empty while nothing was written.
    public func catalogBook() throws -> CatalogBook {
        guard hasFile(catalogBookURL) else { return CatalogBook() }
        do {
            return try decoder.decode(CatalogBook.self, from: readFile(catalogBookURL))
        } catch let error as CodeAnalysisError {
            throw error
        } catch {
            throw CodeAnalysisError.io("\(catalogBookURL.path): \(error)")
        }
    }

    /// Changes the book under the store's lock, and writes it when it changed.
    @discardableResult
    public func changeCatalog<T>(_ change: (inout CatalogBook) throws -> T) throws -> T {
        try withLock {
            var book = try catalogBook()
            let before = book
            let result = try change(&book)
            if book != before { try atomicWrite(try encoder.encode(book), to: catalogBookURL) }
            return result
        }
    }

    /// The book as the server holds it, written into a mirror.
    public func mirrorCatalog(_ book: CatalogBook) throws {
        try withLock {
            let data = try encoder.encode(book)
            if (try? readFile(catalogBookURL)) != data { try atomicWrite(data, to: catalogBookURL) }
        }
    }

    /// A dump's composition by that walk, or nil while it was not computed.
    public func composition(of dump: SHA256Digest, walk: Int) throws -> CatalogComposition? {
        let url = compositionURL(dump, walk: walk)
        guard hasFile(url) else { return nil }
        do {
            return try decoder.decode(CatalogComposition.self, from: readFile(url))
        } catch let error as CodeAnalysisError {
            throw error
        } catch {
            throw CodeAnalysisError.io("\(url.path): \(error)")
        }
    }

    func findsURL(_ dump: SHA256Digest, walk: Int) -> URL {
        catalogURL.appendingPathComponent("finds", isDirectory: true)
            .appendingPathComponent("\(dump.hex)-w\(walk).json", isDirectory: false)
    }

    /// What the walk found in a held dump at that version, or nil while it
    /// has not walked it (C4).
    public func finds(of dump: SHA256Digest, walk: Int) throws -> CatalogFinds? {
        let url = findsURL(dump, walk: walk)
        guard hasFile(url) else { return nil }
        do {
            return try decoder.decode(CatalogFinds.self, from: readFile(url))
        } catch let error as CodeAnalysisError {
            throw error
        } catch {
            throw CodeAnalysisError.io("\(url.path): \(error)")
        }
    }

    public func writeFinds(_ finds: CatalogFinds) throws {
        try withLock {
            try atomicWrite(try encoder.encode(finds), to: findsURL(finds.dump, walk: finds.walk))
        }
    }

    /// Stores a computed composition; the server's, and a mirror's copy of it.
    public func writeComposition(_ composition: CatalogComposition) throws {
        try withLock {
            try atomicWrite(try encoder.encode(composition), to: compositionURL(composition.dump, walk: composition.walk))
        }
    }
}

