import Foundation

// The repository's catalogue (`Design/CATALOG.md`): the devices whose firmware
// the server holds, each firmware by version, the dumps it was given as, and
// what each dump holds. It is an index, not a source (CATALOG C7): no rule of
// a review reads it.
//
// The store keeps it in two places. `catalog/book.json` holds what people
// write — devices, firmware, which dump is which firmware's — and the
// server's proposals beside them. `catalog/compositions/` holds what the
// server computes from a dump's bytes, one file per dump and walk version
// (CATALOG C5): never written by a person, and computed again when the walk
// changes. Only the server writes either; the mirror carries both.

/// How the catalogue reads a dump (CATALOG "Firmware").
public enum CatalogProfile: String, Codable, CaseIterable, Sendable {
    /// A firmware image with UEFI volumes: its PE32/TE images are read.
    case uefi
    /// An embedded controller's image: its EC firmware is read.
    case ec
    /// Anything else (a USB controller's, a PD controller's, the PSP's):
    /// catalogued, nothing in it read as modules until a loader exists.
    case other
}

/// A model as its maker sells it. One board in two models is two devices.
public struct CatalogDevice: Codable, Equatable, Sendable {
    public var id: String
    public var vendor: String
    public var model: String
    public var board: String?
    public var note: String?

    public init(id: String, vendor: String, model: String, board: String? = nil, note: String? = nil) {
        self.id = id
        self.vendor = vendor
        self.model = model
        self.board = board
        self.note = note
    }
}

/// One version of one chip's firmware: the catalogue's node. Two firmware are
/// one only when the administrator gives a dump to a firmware already there;
/// equal version strings never merge by themselves (CATALOG "Firmware").
public struct CatalogFirmware: Codable, Equatable, Sendable {
    public var id: String
    /// Nil while nobody has set it: "version not set".
    public var version: String?
    public var profile: CatalogProfile
    /// An EC's controller (`IT8227E`), a BIOS's flash part; nil when not known.
    public var chip: String?
    /// The devices this build is the firmware of: one build can be two models'.
    public var devices: [String]

    public init(id: String, version: String? = nil, profile: CatalogProfile, chip: String? = nil,
                devices: [String] = []) {
        self.id = id
        self.version = version
        self.profile = profile
        self.chip = chip
        self.devices = devices
    }
}

/// Where a dump was cut from: an EC firmware in a BIOS image's flash
/// (CATALOG C2a). The cut is the region, `[offset, offset + size)` of the
/// BIOS dump.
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

/// What the server proposes of a dump from its bytes, for the administrator
/// to confirm (CATALOG C3). The person's word, once given, wins: a proposal
/// never overwrites a firmware's fields.
public struct CatalogProposal: Codable, Equatable, Sendable {
    public var profile: CatalogProfile?
    public var version: String?
    public var chip: String?
    /// EC regions found in a `uefi` dump's tree, each a cut to confirm.
    public var cuts: [CatalogCut]

    public init(profile: CatalogProfile? = nil, version: String? = nil, chip: String? = nil,
                cuts: [CatalogCut] = []) {
        self.profile = profile
        self.version = version
        self.chip = chip
        self.cuts = cuts
    }
}

/// Bytes the server was given: a source of a firmware, not a node.
public struct CatalogDump: Codable, Equatable, Sendable {
    public var sha256: SHA256Digest
    /// The name of the file the bytes came as: a note, never the node's name.
    public var file: String?
    /// The firmware it was given to; nil while the administrator has not.
    public var firmware: String?
    /// While it has no firmware, the devices it was set under ("version not
    /// set"); empty: "Device not set". Ignored once it has a firmware.
    public var devices: [String]
    public var cut: CatalogCut?
    public var proposal: CatalogProposal?

    public init(sha256: SHA256Digest, file: String? = nil, firmware: String? = nil, devices: [String] = [],
                cut: CatalogCut? = nil, proposal: CatalogProposal? = nil) {
        self.sha256 = sha256
        self.file = file
        self.firmware = firmware
        self.devices = devices
        self.cut = cut
        self.proposal = proposal
    }
}

/// What people write of the catalogue, and the server's proposals.
public struct CatalogBook: Codable, Equatable, Sendable {
    public var schema: Int
    public var devices: [CatalogDevice]
    public var firmware: [CatalogFirmware]
    public var dumps: [CatalogDump]
    /// The number the next id takes; an id is never given twice.
    public var nextID: Int

    public static let currentSchema = 1

    enum CodingKeys: String, CodingKey {
        case schema, devices, firmware, dumps
        case nextID = "next_id"
    }

    public init(devices: [CatalogDevice] = [], firmware: [CatalogFirmware] = [], dumps: [CatalogDump] = [],
                nextID: Int = 1) {
        self.schema = Self.currentSchema
        self.devices = devices
        self.firmware = firmware
        self.dumps = dumps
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
        nextID = try container.decode(Int.self, forKey: .nextID)
    }

    public func device(_ id: String) -> CatalogDevice? { devices.first { $0.id == id } }
    public func firmware(_ id: String) -> CatalogFirmware? { firmware.first { $0.id == id } }
    public func dump(_ sha256: SHA256Digest) -> CatalogDump? { dumps.first { $0.sha256 == sha256 } }

    /// The dumps given to a firmware.
    public func dumps(of firmware: String) -> [CatalogDump] { dumps.filter { $0.firmware == firmware } }
}

/// A change the book refuses, with the sentence the console shows.
public struct CatalogRefusal: Error, Equatable, CustomStringConvertible {
    public let description: String
    init(_ description: String) { self.description = description }
}

extension CatalogBook {
    private mutating func mint(_ prefix: String) -> String {
        defer { nextID += 1 }
        return "\(prefix)\(nextID)"
    }

    private static func text(_ value: String?, _ what: String, required: Bool = false) throws -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            guard trimmed.count <= 200 else { throw CatalogRefusal("\(what) is longer than 200 characters") }
            return trimmed
        }
        if required { throw CatalogRefusal("\(what) is empty") }
        return nil
    }

    /// A device, with an id of its own.
    @discardableResult
    public mutating func addDevice(vendor: String, model: String, board: String? = nil,
                                   note: String? = nil) throws -> CatalogDevice {
        let device = CatalogDevice(id: mint("dev"), vendor: try Self.text(vendor, "the vendor", required: true)!,
                                   model: try Self.text(model, "the model", required: true)!,
                                   board: try Self.text(board, "the board"), note: try Self.text(note, "the note"))
        devices.append(device)
        return device
    }

    public mutating func setDevice(_ id: String, vendor: String, model: String, board: String?,
                                   note: String?) throws {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { throw CatalogRefusal("no device \(id)") }
        devices[index].vendor = try Self.text(vendor, "the vendor", required: true)!
        devices[index].model = try Self.text(model, "the model", required: true)!
        devices[index].board = try Self.text(board, "the board")
        devices[index].note = try Self.text(note, "the note")
    }

    /// A device goes only when nothing names it.
    public mutating func removeDevice(_ id: String) throws {
        guard device(id) != nil else { throw CatalogRefusal("no device \(id)") }
        if firmware.contains(where: { $0.devices.contains(id) })
            || dumps.contains(where: { $0.firmware == nil && $0.devices.contains(id) }) {
            throw CatalogRefusal("device \(id) still has firmware or dumps")
        }
        devices.removeAll { $0.id == id }
    }

    /// A dump whose bytes reached the server (CATALOG C3). A dump already
    /// there keeps what was written of it; only a file name it lacked is added.
    public mutating func record(dump sha256: SHA256Digest, file: String?, cut: CatalogCut? = nil) {
        if let index = dumps.firstIndex(where: { $0.sha256 == sha256 }) {
            if dumps[index].file == nil { dumps[index].file = file }
            return
        }
        dumps.append(CatalogDump(sha256: sha256, file: file, cut: cut))
    }

    /// The server's proposal for a dump; what people wrote stays.
    public mutating func propose(_ proposal: CatalogProposal, for sha256: SHA256Digest) {
        guard let index = dumps.firstIndex(where: { $0.sha256 == sha256 }) else { return }
        dumps[index].proposal = proposal
    }

    /// A dump with no firmware set under devices: "version not set" there.
    public mutating func setDevices(_ devices: [String], of sha256: SHA256Digest) throws {
        guard let index = dumps.firstIndex(where: { $0.sha256 == sha256 }) else {
            throw CatalogRefusal("no dump \(sha256.hex)")
        }
        try checkDevices(devices)
        dumps[index].devices = devices
    }

    private func checkDevices(_ ids: [String]) throws {
        for id in ids where device(id) == nil { throw CatalogRefusal("no device \(id)") }
        guard Set(ids).count == ids.count else { throw CatalogRefusal("a device is named twice") }
    }

    /// A firmware made for a dump: the dump is its first source.
    @discardableResult
    public mutating func addFirmware(for sha256: SHA256Digest, version: String?, profile: CatalogProfile,
                                     chip: String?, devices: [String]) throws -> CatalogFirmware {
        guard let index = dumps.firstIndex(where: { $0.sha256 == sha256 }) else {
            throw CatalogRefusal("no dump \(sha256.hex)")
        }
        guard dumps[index].firmware == nil else {
            throw CatalogRefusal("dump \(sha256.hex) is already \(dumps[index].firmware!)'s")
        }
        try checkDevices(devices)
        let made = CatalogFirmware(id: mint("fw"), version: try Self.text(version, "the version"), profile: profile,
                                   chip: try Self.text(chip, "the chip"), devices: devices)
        firmware.append(made)
        dumps[index].firmware = made.id
        dumps[index].devices = []
        return made
    }

    public mutating func setFirmware(_ id: String, version: String?, profile: CatalogProfile, chip: String?,
                                     devices: [String]) throws {
        guard let index = firmware.firstIndex(where: { $0.id == id }) else { throw CatalogRefusal("no firmware \(id)") }
        try checkDevices(devices)
        let version = try Self.text(version, "the version")
        guard version != nil || dumps(of: id).count <= 1 else {
            throw CatalogRefusal("firmware \(id) has several dumps; its version cannot be cleared")
        }
        firmware[index].version = version
        firmware[index].profile = profile
        firmware[index].chip = try Self.text(chip, "the chip")
        firmware[index].devices = devices
    }

    /// A dump given to a firmware already there: the one way two dumps become
    /// one firmware (CATALOG C4). A firmware left with no dump goes.
    public mutating func give(_ sha256: SHA256Digest, to id: String) throws {
        guard let index = dumps.firstIndex(where: { $0.sha256 == sha256 }) else {
            throw CatalogRefusal("no dump \(sha256.hex)")
        }
        guard let target = firmware(id) else { throw CatalogRefusal("no firmware \(id)") }
        // A dump joins a firmware by its version (C4); one whose version is
        // not set stands alone, one per dump (C3).
        guard target.version != nil || dumps(of: id) == [dumps[index]] else {
            throw CatalogRefusal("firmware \(id) has no version yet; set it before giving it another dump")
        }
        let before = dumps[index].firmware
        dumps[index].firmware = id
        dumps[index].devices = []
        if let before, before != id, dumps(of: before).isEmpty { firmware.removeAll { $0.id == before } }
    }

    /// A dump taken out of its firmware: it stands as "version not set" under
    /// the firmware's devices. A firmware left with no dump goes.
    public mutating func release(_ sha256: SHA256Digest) throws {
        guard let index = dumps.firstIndex(where: { $0.sha256 == sha256 }), let id = dumps[index].firmware else {
            throw CatalogRefusal("dump \(sha256.hex) is no firmware's")
        }
        dumps[index].devices = firmware(id)?.devices ?? []
        dumps[index].firmware = nil
        if dumps(of: id).isEmpty { firmware.removeAll { $0.id == id } }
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

// MARK: - A firmware's composition from its dumps (CATALOG C4)

/// One module of a firmware: the places its dumps hold it in, and which of
/// them hold it.
public struct CatalogMember: Equatable, Sendable {
    public var module: SHA256Digest
    public var name: String?
    public var kind: String
    /// Every place a dump holds it in, once each, in the order first met.
    public var places: [CatalogEntry]
    /// The dumps that hold it, by SHA-256.
    public var dumps: [SHA256Digest]
}

/// How one dump differs from the rest of its firmware at one place: a
/// module others hold there and it does not, or one it holds there where
/// others hold another (`instead`).
public struct CatalogDifference: Equatable, Sendable {
    public var module: SHA256Digest
    public var instead: SHA256Digest?
    /// The place, as an entry of the dump that holds `module` (or, for a
    /// lack, of a dump that holds it); nil when the caller does not tell it.
    public var at: CatalogEntry?

    public init(module: SHA256Digest, instead: SHA256Digest? = nil, at: CatalogEntry? = nil) {
        self.module = module
        self.instead = instead
        self.at = at
    }
}

public struct CatalogUnion: Equatable, Sendable {
    public var members: [CatalogMember]
    /// Each dump's differences from the rest, empty where it agrees.
    public var differs: [SHA256Digest: [CatalogDifference]]

    /// The union of the dumps' compositions: every module any dump holds,
    /// marked with the dumps that hold it. Nothing is picked: where they
    /// differ, each dump says how. An EC module's identity leaves out what
    /// lies past its extent, so two reads differing only there agree.
    public init(_ compositions: [CatalogComposition]) {
        var members: [CatalogMember] = []
        var at: [SHA256Digest: Int] = [:]
        // What each place holds in each dump.
        var byPlace: [String: [SHA256Digest: Set<SHA256Digest>]] = [:]
        for composition in compositions {
            for entry in composition.entries {
                let place = Self.place(entry)
                byPlace[place, default: [:]][composition.dump, default: []].insert(entry.module)
                if let index = at[entry.module] {
                    if !members[index].places.contains(where: { Self.place($0) == place }) {
                        members[index].places.append(entry)
                    }
                    if !members[index].dumps.contains(composition.dump) { members[index].dumps.append(composition.dump) }
                } else {
                    at[entry.module] = members.count
                    members.append(CatalogMember(module: entry.module, name: entry.name, kind: entry.kind,
                                                 places: [entry], dumps: [composition.dump]))
                }
            }
        }
        for index in members.indices { members[index].dumps.sort { $0.hex < $1.hex } }
        // Place by place: what the others hold there and this dump does not
        // is a lack, or, where this dump holds something else there, the
        // module it holds instead.
        var entryAt: [String: [SHA256Digest: CatalogEntry]] = [:]
        for composition in compositions {
            for entry in composition.entries { entryAt[Self.place(entry), default: [:]][entry.module] = entry }
        }
        var differs: [SHA256Digest: [CatalogDifference]] = [:]
        for composition in compositions {
            var found: [CatalogDifference] = []
            for place in byPlace.keys.sorted() {
                let held = byPlace[place] ?? [:]
                let mine = held[composition.dump] ?? []
                let others = held.filter { $0.key != composition.dump }.values
                    .reduce(into: Set<SHA256Digest>()) { $0.formUnion($1) }
                let missing = others.subtracting(mine).sorted { $0.hex < $1.hex }
                let extra = mine.subtracting(others).sorted { $0.hex < $1.hex }
                for other in missing {
                    if extra.isEmpty {
                        found.append(CatalogDifference(module: other, at: entryAt[place]?[other]))
                    } else {
                        for own in extra {
                            found.append(CatalogDifference(module: own, instead: other, at: entryAt[place]?[own]))
                        }
                    }
                }
            }
            differs[composition.dump] = found
        }
        self.members = members
        self.differs = differs
    }

    /// A place as two dumps compare it: in a `uefi` dump the path of names,
    /// each with its occurrence among the siblings of that name; in an `ec`
    /// one the offset.
    static func place(_ entry: CatalogEntry) -> String {
        if let path = entry.path {
            let occurrence = entry.occurrence ?? []
            return "path:" + path.indices.map {
                path[$0] + "#\($0 < occurrence.count ? occurrence[$0] : 0)"
            }.joined(separator: "\u{1F}")
        }
        return "offset:\(entry.offset ?? 0)"
    }
}
