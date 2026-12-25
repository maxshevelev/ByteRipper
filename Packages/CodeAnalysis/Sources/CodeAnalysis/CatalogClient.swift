import Foundation

/// The catalogue as a reader of `code_catalog` sees it (TOOL_CONTRACTS §20):
/// the answer's JSON decoded, and the pages read to the end. The app's
/// Analysis Server tab draws its tree from it (`Design/CATALOG.md`, C12): the
/// boards and their firmware first, with counts only; a firmware's modules
/// when the firmware is opened; the modules with no board when "Unknown" is.
/// What a module is — its summary, its code — is read only when the reader
/// asks for it, from the store, not from here.
public struct CatalogClient: Sendable {
    /// One call of `code_catalog`: its arguments as JSON, its answer as JSON.
    public typealias Call = @Sendable (Data) async throws -> Data

    private let call: Call
    private let isStalePage: @Sendable (Error) -> Bool

    /// `isStalePage` tells a `stale_page` refusal: the catalogue changed
    /// between two pages, and the read starts again without `after`
    /// (TOOL_CONTRACTS §20).
    public init(call: @escaping Call, isStalePage: @escaping @Sendable (Error) -> Bool = { _ in false }) {
        self.call = call
        self.isStalePage = isStalePage
    }

    /// The catalogue's version is not the one this build reads: the tree
    /// would be a guess, so there is none.
    public struct OtherVersion: Error, Equatable, Sendable {
        public let server: Int
        public let reader: Int
        /// The server writes a newer catalogue than this build reads.
        public var serverIsNewer: Bool { server > reader }
    }

    /// The boards, each with its firmware and their counts, and the counts of
    /// the modules with no board.
    public func overview() async throws -> (boards: [Board], unknown: Counts) {
        let pages = try await pages([:])
        return (pages.flatMap { $0.boards ?? [] }, pages.compactMap(\.unknown).last ?? Counts())
    }

    /// The modules one firmware holds, in the server's order.
    public func modules(ofFirmware id: String) async throws -> [Module] {
        try await pages(["firmware": id]).flatMap { $0.firmware?.modules ?? [] }
    }

    /// The published modules no board holds yet.
    public func unknownModules() async throws -> [Module] {
        try await pages(["unknown": true]).flatMap { $0.modules ?? [] }
    }

    /// Every page of one question. A catalogue that changes between pages
    /// is read again from its first page, once; a second change is the
    /// caller's to retry.
    private func pages(_ arguments: [String: Any]) async throws -> [Page] {
        do {
            return try await pagesOnce(arguments)
        } catch where isStalePage(error) {
            return try await pagesOnce(arguments)
        }
    }

    /// The answer names a page already read as the one that follows: read
    /// on, it would never end.
    public struct SamePageAgain: Error {}

    private static func following(_ next: String?, read: inout Set<String>) throws -> String? {
        if let next, !read.insert(next).inserted { throw SamePageAgain() }
        return next
    }

    private func pagesOnce(_ arguments: [String: Any]) async throws -> [Page] {
        var pages: [Page] = []
        var after: String?
        var read: Set<String> = []
        repeat {
            var request = arguments
            request["limit"] = 200
            if let after { request["after"] = after }
            let data = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])
            let page = try JSONDecoder().decode(Page.self, from: try await call(data))
            guard page.catalogueVersion == CatalogBook.currentSchema else {
                throw OtherVersion(server: page.catalogueVersion, reader: CatalogBook.currentSchema)
            }
            pages.append(page)
            after = try Self.following(page.next, read: &read)
        } while after != nil
        return pages
    }

    /// The ids of the firmware a module stands under, as the tree lists it:
    /// those its links name (§20, `module`). A source — a dump it was found
    /// in — ties nothing by itself. Empty for a module no board holds yet.
    public func firmwareIDs(ofModule module: SHA256Digest) async throws -> Set<String> {
        func once() async throws -> Set<String> {
            var ids: Set<String> = []
            var after: String?
            var read: Set<String> = []
            repeat {
                var request: [String: Any] = ["module": module.hex, "limit": 200]
                if let after { request["after"] = after }
                let data = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])
                let page = try JSONDecoder().decode(ModulePage.self, from: try await call(data))
                guard page.catalogueVersion == CatalogBook.currentSchema else {
                    throw OtherVersion(server: page.catalogueVersion, reader: CatalogBook.currentSchema)
                }
                ids.formUnion((page.links ?? []).compactMap(\.firmware?.id))
                after = try Self.following(page.next, read: &read)
            } while after != nil
            return ids
        }
        do {
            return try await once()
        } catch where isStalePage(error) {
            return try await once()
        }
    }

    // MARK: - The answer

    /// A firmware's modules by readiness.
    public struct Counts: Decodable, Equatable, Sendable {
        public var mechanical = 0
        public var partial = 0
        public var complete = 0
        public var total: Int { mechanical + partial + complete }

        public init(mechanical: Int = 0, partial: Int = 0, complete: Int = 0) {
            self.mechanical = mechanical
            self.partial = partial
            self.complete = complete
        }
    }

    /// A board's node: the board, or the board and a model where the board's
    /// firmware differ between models; `title` says which.
    public struct Board: Decodable, Equatable, Sendable {
        public let id: String
        public let board: String
        public let model: String?
        public let title: String
        public let firmware: [Firmware]
        /// The devices the board's firmware were read from: a laptop's maker
        /// and model where the console was told them. Nil from a server that
        /// does not say.
        public let devices: [Device]?
    }

    /// A device a dump was read from.
    public struct Device: Decodable, Equatable, Sendable {
        public let id: String
        public let vendor: String?
        public let model: String?
        public let note: String?
    }

    public struct Firmware: Decodable, Equatable, Sendable {
        public let id: String
        /// `uefi` or `ec`.
        public let profile: String
        public let version: String?
        /// "BIOS dump", "EC dump" or "Not identified" where no version is known.
        public let instance: String?
        public let chip: String?
        public let counts: Counts
        let modules: [Module]?

        /// What the tree calls it: its version, or the instance's name.
        public var title: String { version ?? instance ?? id }
        public var isEC: Bool { profile == "ec" }
    }

    public struct Module: Decodable, Equatable, Sendable {
        public let module: SHA256Digest
        public let name: String
        public let readiness: ReviewProgress
        /// `EC` for an EC image; nil for a UEFI module.
        public let kind: String?
        public let revision: Int?

        enum CodingKeys: String, CodingKey { case module, name, readiness, kind, revision }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let hex = try container.decode(String.self, forKey: .module)
            guard let digest = SHA256Digest(hex: hex) else {
                throw DecodingError.dataCorruptedError(forKey: .module, in: container,
                                                       debugDescription: "not a SHA-256: \(hex)")
            }
            module = digest
            name = try container.decode(String.self, forKey: .name)
            let word = try container.decode(String.self, forKey: .readiness)
            guard let readiness = ReviewProgress.allCases.first(where: { $0.catalogName == word }) else {
                throw DecodingError.dataCorruptedError(forKey: .readiness, in: container,
                                                       debugDescription: "no readiness \(word)")
            }
            self.readiness = readiness
            kind = try container.decodeIfPresent(String.self, forKey: .kind)
            revision = try container.decodeIfPresent(Int.self, forKey: .revision)
        }

        public var isEC: Bool { kind == "EC" }
    }

    /// A module's answer: its links, each naming a firmware.
    struct ModulePage: Decodable {
        struct Entry: Decodable {
            struct Named: Decodable { let id: String }
            let firmware: Named?
        }
        let catalogueVersion: Int
        let links: [Entry]?
        let next: String?

        enum CodingKeys: String, CodingKey {
            case catalogueVersion = "catalogue_version", links, next
        }
    }

    struct Page: Decodable {
        let catalogueVersion: Int
        let boards: [Board]?
        let unknown: Counts?
        let firmware: Firmware?
        let modules: [Module]?
        let next: String?

        enum CodingKeys: String, CodingKey {
            case catalogueVersion = "catalogue_version", boards, unknown, firmware, modules, next
        }
    }
}
