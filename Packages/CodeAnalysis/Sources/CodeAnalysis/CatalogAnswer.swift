import Foundation

// The catalogue's answer (`Design/CATALOG.md` C4, C6, C9; TOOL_CONTRACTS §20):
// the device book, the dumps' compositions and the store's published modules
// read as the tree the console's Catalogue page, the app's Analysis Server tab
// and `code_catalog` all show. Pure: it reads what it is given, computes no
// composition and decodes no artifact. Paging and the arguments' own refusals
// are the tool's.

/// A published module as the catalogue shows it, from its newest manifest:
/// the server keeps one per module as publishes change, never reading every
/// manifest at a call (§20 "Cost").
public struct CatalogModuleState: Equatable, Sendable {
    public var name: String
    public var readiness: ReviewProgress
    public var revision: Int?

    public init(name: String, readiness: ReviewProgress, revision: Int?) {
        self.name = name
        self.readiness = readiness
        self.revision = revision
    }

    /// The navigator's circle read by the one function it uses itself.
    public init(manifest: AnalysisManifest) {
        self.init(name: manifest.module.name, readiness: manifest.reviewProgress, revision: manifest.reading?.rev)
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

/// What the catalogue answers from.
public struct CatalogSource: Sendable {
    public var book: CatalogBook
    /// The compositions that are ready, by dump.
    public var compositions: [SHA256Digest: CatalogComposition]
    /// The dumps whose composition is still being read.
    public var computing: Set<SHA256Digest>
    /// Every published module, by its SHA-256.
    public var published: [SHA256Digest: CatalogModuleState]

    public init(book: CatalogBook, compositions: [SHA256Digest: CatalogComposition],
                computing: Set<SHA256Digest> = [], published: [SHA256Digest: CatalogModuleState]) {
        self.book = book
        self.compositions = compositions
        self.computing = computing
        self.published = published
    }
}

public struct CatalogAnswer {
    public struct Counts: Equatable, Sendable {
        public var mechanical = 0, partial = 0, complete = 0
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
        public var kind: String
        public var readiness: ReviewProgress
        public var revision: Int?
        public var places: [CatalogEntry]
        public var dumps: [SHA256Digest]
    }

    public struct Origin: Equatable, Sendable {
        public var sha256: SHA256Digest
        public var file: String?
        public var offset: Int
    }

    public struct Dump: Equatable, Sendable {
        public var sha256: SHA256Digest
        public var file: String?
        public var from: Origin?
        public var differs: [CatalogDifference]
    }

    public struct Firmware: Equatable, Sendable {
        /// The record's id; for a dump given no firmware yet, `dump:` and its
        /// SHA-256, so each stands on its own as "version not set" (C3).
        public var id: String
        public var version: String?
        /// With no version: the name of its dump, which tells two apart.
        public var file: String?
        public var profile: CatalogProfile
        public var chip: String?
        public var devices: [String]
        public var counts: Counts
        /// With `device` or `firmware`.
        public var modules: [Module]?
        /// With `firmware`.
        public var dumps: [Dump]?
    }

    public struct Device: Equatable, Sendable {
        public var id: String
        public var vendor: String
        public var model: String
        public var board: String?
        public var note: String?
        public var firmware: [Firmware]
    }

    public struct Named: Equatable, Sendable {
        public var sha256: SHA256Digest
        public var file: String?
    }

    public struct Unknown: Equatable, Sendable {
        public var module: SHA256Digest
        public var name: String
        public var readiness: ReviewProgress
    }

    public struct Membership: Equatable, Sendable {
        public var id: String
        public var version: String?
        public var devices: [String]
    }

    public enum Refusal: Error, Equatable {
        case badModule, noDevice, noFirmware, noModule, computing

        /// The `code` §20's table gives it.
        public var code: String {
            switch self {
            case .badModule: return "bad_module"
            case .noDevice: return "no_device"
            case .noFirmware: return "no_firmware"
            case .noModule: return "no_module"
            case .computing: return "catalogue_computing"
            }
        }
    }

    let source: CatalogSource
    /// Every firmware the catalogue lists: the records, then each dump with a
    /// device and no firmware.
    let firmware: [Listed]

    struct Listed {
        var id: String
        var version: String?
        var file: String?
        var profile: CatalogProfile
        var chip: String?
        var devices: [String]
        var dumps: [CatalogDump]
    }

    public init(_ source: CatalogSource) {
        self.source = source
        var listed: [Listed] = source.book.firmware.map { record in
            let dumps = source.book.dumps(of: record.id)
            return Listed(id: record.id, version: record.version,
                          file: record.version == nil ? dumps.first?.file : nil, profile: record.profile,
                          chip: record.chip, devices: record.devices, dumps: dumps)
        }
        for dump in source.book.dumps where dump.firmware == nil && !dump.devices.isEmpty {
            let profile = source.compositions[dump.sha256]?.profile ?? dump.proposal?.profile ?? .other
            listed.append(Listed(id: "dump:" + dump.sha256.hex, version: nil, file: dump.file, profile: profile,
                                 chip: nil, devices: dump.devices, dumps: [dump]))
        }
        firmware = listed
    }

    // MARK: - The three questions

    /// Every device with its firmware and their counts, sorted by vendor and
    /// model.
    public func devices() -> [Device] {
        source.book.devices
            .sorted { ($0.vendor, $0.model, $0.id) < ($1.vendor, $1.model, $1.id) }
            .map { device(of: $0, modules: false) }
    }

    public func device(_ id: String) throws -> Device {
        guard let record = source.book.device(id) else { throw Refusal.noDevice }
        return device(of: record, modules: true)
    }

    public func firmware(_ id: String) throws -> Firmware {
        guard let listed = firmware.first(where: { $0.id == id }) else { throw Refusal.noFirmware }
        guard !listed.dumps.contains(where: { source.computing.contains($0.sha256) }) else {
            throw Refusal.computing
        }
        return answer(listed, modules: true, dumps: true)
    }

    /// The firmware a module is in, or nil when it is in none (Source
    /// unknown). `text` is its SHA-256 or a prefix only one published module
    /// has.
    public func module(_ text: String) throws -> (module: SHA256Digest, firmware: [Membership]?) {
        let wanted = text.lowercased()
        guard !wanted.isEmpty, wanted.count <= 64, wanted.allSatisfy(\.isHexDigit) else { throw Refusal.badModule }
        let matches = source.published.keys.filter { $0.hex.hasPrefix(wanted) }
        guard !matches.isEmpty else { throw Refusal.noModule }
        guard matches.count == 1, let module = matches.first else { throw Refusal.badModule }
        // Any dump being read may hold it.
        guard source.computing.isEmpty else { throw Refusal.computing }
        let found = firmware.filter { members(of: $0).contains { $0.module == module } }
            .map { Membership(id: $0.id, version: $0.version, devices: $0.devices) }
        return (module, found.isEmpty ? nil : found)
    }

    // MARK: - The first page's lists

    /// Dumps with no device: neither given one nor given to a firmware that
    /// has one.
    public func deviceNotSet() -> [Named] {
        source.book.dumps.filter { dump in
            if let id = dump.firmware { return source.book.firmware(id)?.devices.isEmpty ?? true }
            return dump.devices.isEmpty
        }.map { Named(sha256: $0.sha256, file: $0.file) }
    }

    /// Published modules no ready composition names (C6). Empty while a dump
    /// is being read: it may hold any of them, and a module whose only dumps
    /// are being read is not listed yet.
    public func sourceUnknown() -> [Unknown] {
        guard source.computing.isEmpty else { return [] }
        let named = Set(source.compositions.values.flatMap { $0.entries.map(\.module) })
        return source.published.filter { !named.contains($0.key) }
            .map { Unknown(module: $0.key, name: $0.value.name, readiness: $0.value.readiness) }
            .sorted { ($0.name, $0.module.hex) < ($1.name, $1.module.hex) }
    }

    public func computing() -> [Named] {
        source.book.dumps.filter { source.computing.contains($0.sha256) }.map { Named(sha256: $0.sha256, file: $0.file) }
    }

    // MARK: - Building

    private func device(of record: CatalogDevice, modules: Bool) -> Device {
        Device(id: record.id, vendor: record.vendor, model: record.model, board: record.board, note: record.note,
               firmware: firmware.filter { $0.devices.contains(record.id) }.map { answer($0, modules: modules, dumps: false) })
    }

    /// The ready compositions of a firmware's dumps, as one union.
    private func union(of listed: Listed) -> CatalogUnion {
        CatalogUnion(listed.dumps.compactMap { source.compositions[$0.sha256] })
    }

    /// The published members of a firmware: an image no module is published
    /// of is never listed.
    private func members(of listed: Listed) -> [CatalogMember] {
        union(of: listed).members.filter { source.published[$0.module] != nil }
    }

    private func answer(_ listed: Listed, modules: Bool, dumps: Bool) -> Firmware {
        let union = union(of: listed)
        var counts = Counts()
        var rows: [Module] = []
        for member in union.members {
            guard let state = source.published[member.module] else { continue }
            counts.add(state.readiness)
            rows.append(Module(module: member.module, name: state.name, kind: member.kind, readiness: state.readiness,
                               revision: state.revision, places: member.places, dumps: member.dumps))
        }
        var answered = Firmware(id: listed.id, version: listed.version, file: listed.file, profile: listed.profile,
                                chip: listed.chip, devices: listed.devices, counts: counts)
        if modules { answered.modules = rows }
        if dumps {
            answered.dumps = listed.dumps.map { dump in
                let origin = dump.cut.map {
                    Origin(sha256: $0.from, file: source.book.dump($0.from)?.file, offset: $0.offset)
                }
                return Dump(sha256: dump.sha256, file: dump.file, from: origin,
                            differs: published(union.differs[dump.sha256] ?? []))
            }
        }
        return answered
    }

    /// A dump's differences as the catalogue tells them: of published modules
    /// only. A dump holding an unpublished image where another dump holds a
    /// published module lacks that module, as far as the catalogue shows.
    private func published(_ differences: [CatalogDifference]) -> [CatalogDifference] {
        var told: [CatalogDifference] = []
        for difference in differences {
            let held = source.published[difference.module] != nil
            let told1: CatalogDifference?
            if let instead = difference.instead {
                let other = source.published[instead] != nil
                told1 = held && other ? difference
                    : !held && other ? CatalogDifference(module: instead, at: difference.at) : nil
            } else {
                told1 = held ? difference : nil
            }
            if let told1, !told.contains(told1) { told.append(told1) }
        }
        return told
    }
}
