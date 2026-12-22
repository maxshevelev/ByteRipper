import Foundation

// The repository's catalogue (`Design/CATALOG.md`): the devices (model and
// board) whose firmware the server holds, each firmware by version or as an
// instance, and the modules linked to each. A module is tied to a firmware
// once, as its review begins; the dump it came from is only where its bytes
// came from. It is an index, not a source (CATALOG C7): no rule of a review
// reads it.
//
// The store keeps it in two places. `catalog/book.json` holds the records:
// devices, firmware, links, dumps and which dump each module was made from.
// `catalog/compositions/` caches what the walk found in a dump (CATALOG C6),
// one file per dump and walk version, never shown. Only the server writes
// either; the mirror carries both.

/// How the catalogue reads a firmware (CATALOG "Firmware").
public enum CatalogProfile: String, Codable, CaseIterable, Sendable {
    /// A firmware image with UEFI volumes: its PE32/TE images are modules.
    case uefi
    /// An embedded controller's image: its EC firmware is the module.
    case ec
    /// Anything else (a USB controller's, a PD controller's, the PSP's):
    /// catalogued, nothing in it a module until a loader exists.
    case other

    /// The profile a module of that kind is linked under (CATALOG C5).
    public static func of(moduleIsEC: Bool) -> CatalogProfile { moduleIsEC ? .ec : .uefi }
}

/// A model as its maker sells it. One board in two models is two devices.
/// Each field may be unknown and filled in later (CATALOG "Device").
public struct CatalogDevice: Codable, Equatable, Sendable {
    public var id: String
    public var vendor: String?
    public var model: String?
    public var board: String?
    public var note: String?

    public init(id: String, vendor: String? = nil, model: String? = nil, board: String? = nil, note: String? = nil) {
        self.id = id
        self.vendor = vendor
        self.model = model
        self.board = board
        self.note = note
    }

    /// Whether vendor, model and board are all known: only such a device is
    /// found by its fields (§20.1, "an empty field never matches").
    var isKnown: Bool { vendor != nil && model != nil && board != nil }
}

/// One version of one chip's firmware: the node modules stand under. With no
/// version it is an instance ("BIOS dump", "EC dump"). Equal version strings
/// never merge two firmware by themselves.
public struct CatalogFirmware: Codable, Equatable, Sendable {
    public var id: String
    public var version: String?
    public var profile: CatalogProfile
    public var chip: String?
    /// At least one: the devices this build is the firmware of.
    public var devices: [String]

    public init(id: String, version: String? = nil, profile: CatalogProfile, chip: String? = nil,
                devices: [String]) {
        self.id = id
        self.version = version
        self.profile = profile
        self.chip = chip
        self.devices = devices
    }
}

/// Where a link's model and board came from (CATALOG C2, §20.1 `word`).
public enum CatalogEvidence: String, Codable, Sendable {
    /// The administrator, in the console.
    case console
    /// An agent, from the dump's own text (DMI, a board id, a version string).
    case agentDump = "agent_dump"
    /// An agent, on the person's words in the session.
    case agentPerson = "agent_person"
    /// An agent, from the session's context (a note the person wrote, a brief).
    case agentContext = "agent_context"
}

/// Why the server proposed a link.
public enum CatalogReason: String, Codable, Sendable {
    /// The module was made from a dump given to that firmware (C3).
    case createdFrom = "created_from"
    /// A dump of that firmware holds the module byte for byte (C4).
    case sameBytes = "same_bytes"
}

/// A module tied to a firmware: confirmed, or proposed by the server.
public struct CatalogLink: Codable, Equatable, Sendable {
    public var module: SHA256Digest
    public var firmware: String
    public var confirmed: Bool
    /// A proposal's reason; kept once the proposal is confirmed.
    public var why: CatalogReason?
    /// A confirmed link's evidence, the account, the time and the quote.
    public var by: CatalogEvidence?
    public var account: String?
    public var at: String?
    public var quote: String?
    /// The dump this link gave to its firmware (§20.1 "The dump follows the
    /// first link"), taken back when the link is withdrawn.
    public var gaveDump: SHA256Digest?

    enum CodingKeys: String, CodingKey {
        case module, firmware, confirmed, why, by, account, at, quote
        case gaveDump = "gave_dump"
    }
}

/// Where a dump was cut from: an EC firmware in a BIOS image's flash
/// (CATALOG C5). The cut is the region `[offset, offset + size)` of the BIOS
/// dump.
public struct CatalogCut: Codable, Equatable, Sendable {
    public var from: SHA256Digest
    public var offset: Int
    public var size: Int

    public init(from: SHA256Digest, offset: Int, size: Int) {
        self.from = from
        self.offset = offset
        self.size = size
    }
}

/// Bytes the server was given, or knows only by the SHA-256 the app sent: a
/// source of bytes, never a node of the catalogue.
public struct CatalogDump: Codable, Equatable, Sendable {
    public var sha256: SHA256Digest
    /// The file's name, as a note.
    public var file: String?
    /// The firmware it was given to; nil while none.
    public var firmware: String?
    public var cut: CatalogCut?
    /// Whether the server holds the bytes: a dump known only by the app's
    /// `dump_sha256` is not walked (C6).
    public var bytes: Bool
    /// Whether a link gave it to its firmware (§20.1 "The dump follows the
    /// first link"), not the console: such a dump goes back when no confirmed
    /// link of a module made from it remains there.
    public var byLink: Bool?

    enum CodingKeys: String, CodingKey {
        case sha256, file, firmware, cut, bytes
        case byLink = "by_link"
    }

    public init(sha256: SHA256Digest, file: String? = nil, firmware: String? = nil, cut: CatalogCut? = nil,
                bytes: Bool = true) {
        self.sha256 = sha256
        self.file = file
        self.firmware = firmware
        self.cut = cut
        self.bytes = bytes
    }
}

/// Which dump a module was made from (`ghidra_create`, §20.2).
public struct CatalogMade: Codable, Equatable, Sendable {
    public var module: SHA256Digest
    public var dump: SHA256Digest
    /// The dump's profile where it is known: an EC module of an `ec` dump may
    /// give its dump to its firmware, one cut from a BIOS dump never does.
    public var dumpProfile: CatalogProfile?

    enum CodingKeys: String, CodingKey {
        case module, dump
        case dumpProfile = "dump_profile"
    }
}

public struct CatalogBook: Codable, Equatable, Sendable {
    public var schema: Int
    public var devices: [CatalogDevice]
    public var firmware: [CatalogFirmware]
    public var links: [CatalogLink]
    public var dumps: [CatalogDump]
    public var made: [CatalogMade]
    public var nextID: Int

    public static let currentSchema = 1

    enum CodingKeys: String, CodingKey {
        case schema, devices, firmware, links, dumps, made
        case nextID = "next_id"
    }

    public init(devices: [CatalogDevice] = [], firmware: [CatalogFirmware] = [], links: [CatalogLink] = [],
                dumps: [CatalogDump] = [], made: [CatalogMade] = [], nextID: Int = 1) {
        self.schema = Self.currentSchema
        self.devices = devices
        self.firmware = firmware
        self.links = links
        self.dumps = dumps
        self.made = made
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
        links = try container.decode([CatalogLink].self, forKey: .links)
        dumps = try container.decode([CatalogDump].self, forKey: .dumps)
        made = try container.decode([CatalogMade].self, forKey: .made)
        nextID = try container.decode(Int.self, forKey: .nextID)
    }

    public func device(_ id: String) -> CatalogDevice? { devices.first { $0.id == id } }
    public func firmware(_ id: String) -> CatalogFirmware? { firmware.first { $0.id == id } }
    public func dump(_ sha256: SHA256Digest) -> CatalogDump? { dumps.first { $0.sha256 == sha256 } }
    public func dumps(of firmware: String) -> [CatalogDump] { dumps.filter { $0.firmware == firmware } }
    public func links(of module: SHA256Digest) -> [CatalogLink] { links.filter { $0.module == module } }
    public func links(in firmware: String) -> [CatalogLink] { links.filter { $0.firmware == firmware } }
    public func link(_ module: SHA256Digest, _ firmware: String) -> CatalogLink? {
        links.first { $0.module == module && $0.firmware == firmware }
    }
    /// The dump the module was last made from.
    public func madeFrom(_ module: SHA256Digest) -> CatalogMade? { made.last { $0.module == module } }
}

/// Why the book refused a change: a code of TOOL_CONTRACTS §20.1, or of the
/// console's forms.
public enum CatalogRefusal: Error, Equatable, CustomStringConvertible {
    case noDevice(String)
    case noFirmware(String)
    case noDump(String)
    case noLink
    case wrongKind
    case noWord
    case noBoard
    case badField(String)
    case inUse(String)

    public var code: String {
        switch self {
        case .noDevice: return "no_device"
        case .noFirmware: return "no_firmware"
        case .noDump: return "no_dump"
        case .noLink: return "no_link"
        case .wrongKind: return "wrong_kind"
        case .noWord: return "no_word"
        case .noBoard: return "no_board"
        case .badField: return "bad_field"
        case .inUse: return "in_use"
        }
    }

    public var description: String {
        switch self {
        case .noDevice(let id): return "no device \(id)"
        case .noFirmware(let id): return "no firmware \(id)"
        case .noDump(let hex): return "no dump \(hex)"
        case .noLink: return "no such link"
        case .wrongKind: return "an EC module is linked only to an ec firmware, a PE32/TE module only to a uefi one"
        case .noWord: return "a link needs its evidence and a quote of it"
        case .noBoard: return "the model and the board are named, or marked unknown on the person's word"
        case .badField(let what): return what
        case .inUse(let what): return what
        }
    }
}

/// A firmware as a link call describes it (§20.1 `device`).
public struct CatalogDeviceSpec: Equatable, Sendable {
    public var vendor: String?
    public var model: String?
    public var board: String?
    public var version: String?
    public var chip: String?
    /// The fields the person said are not known: any of "vendor", "model",
    /// "board".
    public var unknown: Set<String>

    public init(vendor: String? = nil, model: String? = nil, board: String? = nil, version: String? = nil,
                chip: String? = nil, unknown: Set<String> = []) {
        self.vendor = vendor
        self.model = model
        self.board = board
        self.version = version
        self.chip = chip
        self.unknown = unknown
    }
}

/// Who links, on what evidence (§20.1 `word`, `quote`).
public struct CatalogWord: Equatable, Sendable {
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

public enum CatalogTarget: Equatable, Sendable {
    case firmware(String)
    case device(CatalogDeviceSpec)
}

/// What a link call did (§20.1 "Answers").
public struct CatalogLinkResult: Equatable, Sendable {
    public var link: CatalogLink
    public var madeDevice: String?
    public var madeFirmware: String?
    public var gaveDump: SHA256Digest?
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

    private func checkDevices(_ ids: [String]) throws {
        guard !ids.isEmpty else { throw CatalogRefusal.badField("a firmware is some device's") }
        for id in ids where device(id) == nil { throw CatalogRefusal.noDevice(id) }
        guard Set(ids).count == ids.count else { throw CatalogRefusal.badField("a device is named twice") }
    }

    // MARK: - Devices

    /// Any field may be unknown, and set later (CATALOG "Device").
    @discardableResult
    public mutating func addDevice(vendor: String? = nil, model: String? = nil, board: String? = nil,
                                   note: String? = nil) throws -> CatalogDevice {
        let device = CatalogDevice(id: mint("dev"), vendor: try Self.text(vendor, "the vendor"),
                                   model: try Self.text(model, "the model"), board: try Self.text(board, "the board"),
                                   note: try Self.text(note, "the note"))
        devices.append(device)
        return device
    }

    /// Filling a field in moves no module and merges no device.
    public mutating func setDevice(_ id: String, vendor: String?, model: String?, board: String?,
                                   note: String?) throws {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { throw CatalogRefusal.noDevice(id) }
        devices[index].vendor = try Self.text(vendor, "the vendor")
        devices[index].model = try Self.text(model, "the model")
        devices[index].board = try Self.text(board, "the board")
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

    public mutating func removeDevice(_ id: String) throws {
        guard device(id) != nil else { throw CatalogRefusal.noDevice(id) }
        guard !firmware.contains(where: { $0.devices.contains(id) }) else {
            throw CatalogRefusal.inUse("device \(id) still has firmware")
        }
        devices.removeAll { $0.id == id }
    }

    // MARK: - Firmware

    @discardableResult
    public mutating func addFirmware(version: String?, profile: CatalogProfile, chip: String? = nil,
                                     devices: [String]) throws -> CatalogFirmware {
        try checkDevices(devices)
        let made = CatalogFirmware(id: mint("fw"), version: try Self.text(version, "the version"), profile: profile,
                                   chip: try Self.text(chip, "the chip"), devices: devices)
        firmware.append(made)
        return made
    }

    /// The version and the chip may be filled in later: an instance keeps its
    /// modules. The profile is the firmware's for good.
    public mutating func setFirmware(_ id: String, version: String?, chip: String?, devices: [String]) throws {
        guard let index = firmware.firstIndex(where: { $0.id == id }) else { throw CatalogRefusal.noFirmware(id) }
        try checkDevices(devices)
        firmware[index].version = try Self.text(version, "the version")
        firmware[index].chip = try Self.text(chip, "the chip")
        firmware[index].devices = devices
    }

    public mutating func removeFirmware(_ id: String) throws {
        guard firmware(id) != nil else { throw CatalogRefusal.noFirmware(id) }
        guard links(in: id).isEmpty, dumps(of: id).isEmpty else {
            throw CatalogRefusal.inUse("firmware \(id) still has links or dumps")
        }
        firmware.removeAll { $0.id == id }
    }

    // MARK: - Dumps

    /// A dump as its bytes arrive, or as the app names it by its SHA-256
    /// (`bytes` false). A dump recorded again keeps what was written, and
    /// learns that its bytes are here.
    public mutating func record(dump sha256: SHA256Digest, file: String?, bytes: Bool = true, cut: CatalogCut? = nil) {
        if let index = dumps.firstIndex(where: { $0.sha256 == sha256 }) {
            if dumps[index].file == nil { dumps[index].file = file }
            if bytes { dumps[index].bytes = true }
            return
        }
        dumps.append(CatalogDump(sha256: sha256, file: file, cut: cut, bytes: bytes))
    }

    /// Gives a dump to a firmware, or, with nil, to none.
    public mutating func give(_ sha256: SHA256Digest, to id: String?) throws {
        guard let index = dumps.firstIndex(where: { $0.sha256 == sha256 }) else {
            throw CatalogRefusal.noDump(sha256.hex)
        }
        if let id, firmware(id) == nil { throw CatalogRefusal.noFirmware(id) }
        dumps[index].firmware = id
        dumps[index].byLink = nil
    }

    // MARK: - Links

    /// `ghidra_create` made `module` from `dump` (§20.2): recorded, and the
    /// proposal it brings, if the dump was given to a firmware. Nil when no
    /// proposal comes.
    @discardableResult
    public mutating func made(_ module: SHA256Digest, isEC: Bool, from dump: SHA256Digest,
                              dumpProfile: CatalogProfile?) throws -> CatalogLink? {
        // One record per module and dump, the newest last: a module present
        // in two dumps is made from both.
        made.removeAll { $0.module == module && $0.dump == dump }
        made.append(CatalogMade(module: module, dump: dump, dumpProfile: dumpProfile))
        guard let given = self.dump(dump)?.firmware, let source = firmware(given) else { return nil }
        let wanted = CatalogProfile.of(moduleIsEC: isEC)
        if source.profile == wanted { return propose(module, to: given, why: .createdFrom) }
        // An EC image of a BIOS flash is not the BIOS's (C5): the device's
        // ec firmware already holding that module, or a new instance.
        guard isEC, source.profile == .uefi else { return nil }
        let holding = firmware.first { candidate in
            candidate.profile == .ec && !Set(candidate.devices).isDisjoint(with: source.devices)
                && link(module, candidate.id) != nil
        }
        let target = try holding ?? addFirmware(version: nil, profile: .ec, devices: source.devices)
        return propose(module, to: target.id, why: .createdFrom)
    }

    /// A proposal, unless the module already has a link there.
    @discardableResult
    public mutating func propose(_ module: SHA256Digest, to id: String, why: CatalogReason) -> CatalogLink? {
        if let existing = link(module, id) { return existing }
        guard firmware(id) != nil else { return nil }
        let proposal = CatalogLink(module: module, firmware: id, confirmed: false, why: why)
        links.append(proposal)
        return proposal
    }

    /// Links a module, or confirms its proposal (§20.1).
    @discardableResult
    public mutating func link(_ module: SHA256Digest, isEC: Bool, to target: CatalogTarget,
                              word: CatalogWord) throws -> CatalogLinkResult {
        let quote = try Self.text(word.quote, "the quote")
        if word.by != .console, quote == nil { throw CatalogRefusal.noWord }
        let profile = CatalogProfile.of(moduleIsEC: isEC)
        var madeDevice: String?
        var madeFirmware: String?
        let id: String
        switch target {
        case .firmware(let wanted):
            guard let found = firmware(wanted) else { throw CatalogRefusal.noFirmware(wanted) }
            guard found.profile == profile else { throw CatalogRefusal.wrongKind }
            id = wanted
        case .device(let spec):
            let vendor = try Self.text(spec.vendor, "the vendor")
            let model = try Self.text(spec.model, "the model")
            let board = try Self.text(spec.board, "the board")
            let version = try Self.text(spec.version, "the version")
            for (field, value) in [("vendor", vendor), ("model", model), ("board", board)] where value == nil {
                guard spec.unknown.contains(field), word.by == .agentPerson || word.by == .console else {
                    throw CatalogRefusal.noBoard
                }
            }
            // An empty field never matches: such a device is reached only by
            // its firmware's id.
            let known = vendor != nil && model != nil && board != nil
            let device = known ? devices.first {
                $0.isKnown && Self.same($0.vendor, vendor) && Self.same($0.model, model) && Self.same($0.board, board)
            } : nil
            let deviceID: String
            if let device {
                deviceID = device.id
            } else {
                deviceID = try addDevice(vendor: vendor, model: model, board: board).id
                madeDevice = deviceID
            }
            let candidates = firmware.filter { $0.devices.contains(deviceID) && $0.profile == profile }
            let found: CatalogFirmware?
            if let version {
                found = candidates.first { Self.same($0.version, version) }
            } else {
                // An instance holding a proposal for this module; else a new one.
                found = candidates.first { $0.version == nil && link(module, $0.id)?.confirmed == false }
            }
            if let found {
                id = found.id
            } else {
                id = try addFirmware(version: version, profile: profile, chip: spec.chip, devices: [deviceID]).id
                madeFirmware = id
            }
        }
        let stamp = { (link: inout CatalogLink) in
            link.confirmed = true
            link.by = word.by
            link.account = word.account
            link.at = word.at
            link.quote = quote
        }
        if let index = links.firstIndex(where: { $0.module == module && $0.firmware == id }) {
            if links[index].confirmed {
                return CatalogLinkResult(link: links[index], madeDevice: madeDevice, madeFirmware: madeFirmware,
                                         gaveDump: nil, unchanged: madeDevice == nil && madeFirmware == nil)
            }
            stamp(&links[index])
        } else {
            var link = CatalogLink(module: module, firmware: id, confirmed: false)
            stamp(&link)
            links.append(link)
        }
        let index = links.firstIndex { $0.module == module && $0.firmware == id }!
        // The dump follows the first link, where it is the firmware's kind.
        var gave: SHA256Digest?
        if let origin = madeFrom(module), let at = dumps.firstIndex(where: { $0.sha256 == origin.dump }),
           dumps[at].firmware == nil, !isEC || origin.dumpProfile == .ec {
            dumps[at].firmware = id
            dumps[at].byLink = true
            links[index].gaveDump = origin.dump
            gave = origin.dump
        }
        return CatalogLinkResult(link: links[index], madeDevice: madeDevice, madeFirmware: madeFirmware,
                                 gaveDump: gave, unchanged: false)
    }

    /// Withdraws a link, confirmed or proposed. The dump it gave is taken
    /// back unless a confirmed link of another module made from that dump
    /// remains there; an instance left with nothing goes.
    public mutating func withdraw(_ module: SHA256Digest, from id: String) throws {
        guard let index = links.firstIndex(where: { $0.module == module && $0.firmware == id }) else {
            throw CatalogRefusal.noLink
        }
        links.remove(at: index)
        // A dump a link gave goes back once no confirmed link of a module made
        // from it remains there, whichever link gave it; the proposals it
        // brought go with it.
        for at in dumps.indices where dumps[at].firmware == id && dumps[at].byLink == true {
            let from = Set(made.filter { $0.dump == dumps[at].sha256 }.map(\.module))
            guard !from.contains(where: { link($0, id)?.confirmed == true }) else { continue }
            dumps[at].firmware = nil
            dumps[at].byLink = nil
            links.removeAll { !$0.confirmed && $0.firmware == id && $0.why == .createdFrom && from.contains($0.module) }
        }
        if let found = firmware(id), found.version == nil, links(in: id).isEmpty, dumps(of: id).isEmpty {
            firmware.removeAll { $0.id == id }
        }
    }

    /// The console's one action: every proposal of a firmware confirmed.
    /// Returns how many.
    @discardableResult
    public mutating func confirmAll(in id: String, word: CatalogWord) throws -> Int {
        guard firmware(id) != nil else { throw CatalogRefusal.noFirmware(id) }
        var count = 0
        for index in links.indices where links[index].firmware == id && !links[index].confirmed {
            links[index].confirmed = true
            links[index].by = word.by
            links[index].account = word.account
            links[index].at = word.at
            links[index].quote = word.quote
            count += 1
        }
        return count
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

    /// Stores a computed composition; the server's, and a mirror's copy of it.
    public func writeComposition(_ composition: CatalogComposition) throws {
        try withLock {
            try atomicWrite(try encoder.encode(composition), to: compositionURL(composition.dump, walk: composition.walk))
        }
    }
}

