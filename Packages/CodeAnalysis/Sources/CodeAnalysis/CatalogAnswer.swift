import Foundation

// The catalogue's answer (`Design/CATALOG.md` C8, C9; TOOL_CONTRACTS §20): the
// book and the store's published modules read as the tree the console's
// Catalogue page, the app's Analysis Server tab and `code_catalog` all show.
// Pure: it reads what it is given, walks no dump and decodes no artifact.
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
        /// With no version: "BIOS dump", "EC dump", numbered when the device
        /// has more than one.
        public var instance: String?
        public var profile: CatalogProfile
        public var chip: String?
        public var devices: [String]
        public var counts: Counts
        /// With `device` or `firmware`: the confirmed published modules.
        public var modules: [Module]?
    }

    public struct Device: Equatable, Sendable {
        public var id: String
        public var vendor: String?
        public var model: String?
        public var board: String?
        public var note: String?
        public var firmware: [Firmware]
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
        public var confirmed: Bool
        public var why: CatalogReason?
        public var by: CatalogEvidence?
    }

    public struct NotLinked: Equatable, Sendable {
        public var module: SHA256Digest
        public var name: String
        public var readiness: ReviewProgress
        public var proposals: Int
    }

    public struct Proposal: Equatable, Sendable {
        public var module: SHA256Digest
        public var name: String
        public var firmware: Named
        public var why: CatalogReason?
    }

    public enum Refusal: Error, Equatable {
        case badModule, noDevice, noFirmware, noModule

        /// The `code` §20's table gives it.
        public var code: String {
            switch self {
            case .badModule: return "bad_module"
            case .noDevice: return "no_device"
            case .noFirmware: return "no_firmware"
            case .noModule: return "no_module"
            }
        }
    }

    let book: CatalogBook
    let published: [SHA256Digest: CatalogModuleState]
    let instances: [String: String]

    public init(book: CatalogBook, published: [SHA256Digest: CatalogModuleState]) {
        self.book = book
        self.published = published
        self.instances = Self.instanceNames(book)
    }

    /// "BIOS dump", "EC dump", "Dump": an instance's name by its profile,
    /// numbered in the book's order among its first device's instances of
    /// that profile when there are several.
    static func instanceNames(_ book: CatalogBook) -> [String: String] {
        var names: [String: String] = [:]
        var groups: [String: [String]] = [:]
        for firmware in book.firmware where firmware.version == nil {
            groups["\(firmware.devices.first ?? "")|\(firmware.profile.rawValue)", default: []].append(firmware.id)
        }
        for firmware in book.firmware where firmware.version == nil {
            let base: String
            switch firmware.profile {
            case .uefi: base = "BIOS dump"
            case .ec: base = "EC dump"
            case .other: base = "Dump"
            }
            let group = groups["\(firmware.devices.first ?? "")|\(firmware.profile.rawValue)"] ?? []
            names[firmware.id] = group.count > 1 ? "\(base) \((group.firstIndex(of: firmware.id) ?? 0) + 1)" : base
        }
        return names
    }

    // MARK: - The four questions

    /// Every device with its firmware and their counts, by vendor, model and
    /// board, an unknown one after the known.
    public func devices() -> [Device] {
        func key(_ text: String?) -> String { text.map { "0" + $0.lowercased() } ?? "1" }
        return book.devices
            .sorted { (key($0.vendor), key($0.model), key($0.board), $0.id) < (key($1.vendor), key($1.model), key($1.board), $1.id) }
            .map { device(of: $0, modules: false) }
    }

    public func device(_ id: String) throws -> Device {
        guard let record = book.device(id) else { throw Refusal.noDevice }
        return device(of: record, modules: true)
    }

    public func firmware(_ id: String) throws -> Firmware {
        guard let record = book.firmware(id) else { throw Refusal.noFirmware }
        return answer(record, modules: true)
    }

    /// A published module's links, confirmed and proposed; `text` is its
    /// SHA-256 or a prefix only one published module has.
    public func module(_ text: String) throws -> (module: SHA256Digest, links: [Link]) {
        let module = try resolve(text)
        let links = book.links(of: module).compactMap { link -> Link? in
            guard let firmware = book.firmware(link.firmware) else { return nil }
            return Link(firmware: named(firmware), confirmed: link.confirmed, why: link.why,
                        by: link.confirmed ? link.by : nil)
        }
        return (module, links)
    }

    func resolve(_ text: String) throws -> SHA256Digest {
        let wanted = text.lowercased()
        guard !wanted.isEmpty, wanted.count <= 64, wanted.allSatisfy(\.isHexDigit) else { throw Refusal.badModule }
        let matches = published.keys.filter { $0.hex.hasPrefix(wanted) }
        guard !matches.isEmpty else { throw Refusal.noModule }
        guard matches.count == 1, let module = matches.first else { throw Refusal.badModule }
        return module
    }

    // MARK: - The first page's lists

    /// Published modules with no confirmed link (C8), with their proposals'
    /// count.
    public func notLinked() -> [NotLinked] {
        published.compactMap { module, state -> NotLinked? in
            let links = book.links(of: module)
            guard !links.contains(where: \.confirmed) else { return nil }
            return NotLinked(module: module, name: state.name, readiness: state.readiness, proposals: links.count)
        }.sorted { ($0.name, $0.module.hex) < ($1.name, $1.module.hex) }
    }

    /// Every proposal of a published module; one of a module not yet
    /// published waits, unlisted.
    public func proposals() -> [Proposal] {
        book.links.filter { !$0.confirmed }.compactMap { link -> Proposal? in
            guard let state = published[link.module], let firmware = book.firmware(link.firmware) else { return nil }
            return Proposal(module: link.module, name: state.name, firmware: named(firmware), why: link.why)
        }
    }

    // MARK: - Building

    private func named(_ firmware: CatalogFirmware) -> Named {
        Named(id: firmware.id, version: firmware.version, instance: instances[firmware.id], devices: firmware.devices)
    }

    private func device(of record: CatalogDevice, modules: Bool) -> Device {
        Device(id: record.id, vendor: record.vendor, model: record.model, board: record.board, note: record.note,
               firmware: book.firmware.filter { $0.devices.contains(record.id) }.map { answer($0, modules: modules) })
    }

    private func answer(_ record: CatalogFirmware, modules: Bool) -> Firmware {
        var counts = Counts()
        var rows: [Module] = []
        for link in book.links(in: record.id) where link.confirmed {
            guard let state = published[link.module] else { continue }
            counts.add(state.readiness)
            rows.append(Module(module: link.module, name: state.name, kind: state.kind, readiness: state.readiness,
                               revision: state.revision))
        }
        rows.sort { ($0.name, $0.module.hex) < ($1.name, $1.module.hex) }
        return Firmware(id: record.id, version: record.version, instance: instances[record.id], profile: record.profile,
                        chip: record.chip, devices: record.devices, counts: counts, modules: modules ? rows : nil)
    }
}
