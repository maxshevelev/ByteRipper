import CodeAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the agent's tools need of a Ghidra host: the host in this process, or
/// a `byteripper-server` reached over the network. The answers are the owner's
/// JSON as it sent it.
public protocol GhidraBackend: Sendable {
    func listModules() async throws -> Data
    /// Make the module's project if it has none, and start its owner.
    func openImage(_ image: Data, name: String, document: String?, node: String?) async throws -> Data
    /// Start the owner of a module that already has a project.
    func openModule(_ module: SHA256Digest) async throws -> Data
    func readCall(_ module: SHA256Digest, _ call: String, query: [String: String]) async throws -> Data
    func writeCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data
    /// Asks what a write would do: the owner runs, no lease is taken.
    func previewCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data
    /// The review published; `options` carry the reasons the history keeps
    /// for the registry entries it adds to. Nothing here replaces a shared
    /// definition: an agreed proposal does, at the module's next publish.
    func publishModule(_ module: SHA256Digest, by: String, options: GhidraHost.PublishOptions) async throws -> Data
    /// What a publish would store, exported, and nothing written anywhere.
    func publishPreview(_ module: SHA256Digest, entryReasons: [String: String]) async throws -> Data
    /// The module taken into work: only its holder writes and publishes it,
    /// until it gives it back or an administrator closes the lease.
    func takeModule(_ module: SHA256Digest) async throws -> Data
    /// The module given back: what the lease changed published first, or with
    /// `discard` nothing published and the unpublished changes dropped.
    func releaseModule(_ module: SHA256Digest, by: String, discard: Bool) async throws -> Data
    /// The module against the library registry: its matches, the entries
    /// applied, a candidate taken or declined, one entry read.
    func library(_ module: SHA256Digest, _ request: GhidraHost.LibraryRequest) async throws -> Data
    /// The tagged library functions short of the bar, as the owner offers
    /// them; nil when no owner runs for the module — a body too short for
    /// Function ID to hash is a fact only Ghidra has.
    /// Whether the module's owner runs and holds a program the store has not
    /// got; nil when no owner runs for it.
    func ownerHasUnpublishedWrites(_ module: SHA256Digest) async throws -> Bool?
    /// The module's kept project let go: its owner stopped and the folder
    /// moved to the Trash. Nothing of the analysis store is touched.
    func forgetModule(_ module: SHA256Digest) async throws -> Data
    /// Where each module's last published analysis names a type.
    func typeUses(name: String, limit: Int) async throws -> Data
    /// A report about a tool, kept where the tools' maintainers read it.
    func reportIssue(_ report: IssueBook.Report) async throws -> Data
    /// This reporter's reports, with the answers of the resolved ones.
    func myIssues(_ query: IssueBook.Query) async throws -> Data
    /// The reporter's answer to a fix of its report: it works, or not and why.
    func confirmIssue(_ id: String, works: Bool, note: String?) async throws -> Data
    /// A call on the review board (`TicketBook`).
    func tickets(_ request: TicketBook.Request) async throws -> Data
    /// A call on the translated module descriptions.
    func translations(_ request: GhidraHost.TranslationRequest) async throws -> Data
    /// A call on the shared types' proposals (`TypeProposalBook`).
    func typeProposals(_ request: TypeProposalBook.Request) async throws -> Data
    /// The library of shared types named, or the types that have none (TOOL_CONTRACTS §16.1).
    func typeLibrary(_ request: GhidraHost.TypeLibraryRequest) async throws -> Data
    /// A review's name for a GUID, offered to the GUID registry.
    func addGuid(_ request: GhidraHost.GuidAddRequest) async throws -> Data
    /// Whether a create's origin is kept (TOOL_CONTRACTS §20.2): false where
    /// there is no server to keep a catalogue, so nothing hashes or walks a
    /// dump for nothing.
    var keepsCatalog: Bool { get }
    /// `openImage` with where the bytes came from, for the catalogue
    /// (TOOL_CONTRACTS §20.2): the answer carries `catalog`.
    func openImage(_ image: Data, name: String, document: String?, node: String?,
                   origin: CatalogOrigin?) async throws -> Data
    /// `code_catalog` (§20): its arguments as the tool took them, as JSON.
    func catalog(_ arguments: Data) async throws -> Data
    /// `code_catalog_link` (§20.1): its arguments as the tool took them, as JSON.
    func catalogLink(_ arguments: Data) async throws -> Data
}

public extension GhidraBackend {
    /// A backend with no owner of its own to ask.
    func libraryShortfalls(_ module: SHA256Digest) async throws -> [GhidraHost.LibraryShortfall]? { nil }
}

/// A backend with no analysis server behind it — a test's stand-in. The calls
/// only a server or a host answers say so here. They are defaults of this
/// protocol and not of `GhidraBackend`, so a backend that passes calls on
/// (the app's, which reads the server's address per call) has to
/// pass every one: a forgotten one fails to compile instead of answering
/// "there is no analysis server" while there is one.
public protocol GhidraBackendWithoutServer: GhidraBackend {}

public extension GhidraBackendWithoutServer {
    func ownerHasUnpublishedWrites(_ module: SHA256Digest) async throws -> Bool? { nil }
    /// A backend that keeps no projects of its own.
    func forgetModule(_ module: SHA256Digest) async throws -> Data {
        throw GhidraHostError(.install, "this backend keeps no projects to forget")
    }
    func typeUses(name: String, limit: Int) async throws -> Data {
        throw GhidraHostError(.install, "this backend reads no store")
    }
    func reportIssue(_ report: IssueBook.Report) async throws -> Data {
        throw GhidraHostError(.install, "this backend keeps no reports: there is no analysis server to send it to. "
            + "Tell the person instead, with the call, its arguments and what came back.")
    }
    func myIssues(_ query: IssueBook.Query) async throws -> Data {
        throw GhidraHostError(.install, "this backend keeps no reports: there is no analysis server to read them from.")
    }
    func confirmIssue(_ id: String, works: Bool, note: String?) async throws -> Data {
        throw GhidraHostError(.install, "this backend keeps no reports: there is no analysis server to confirm one on.")
    }
    func tickets(_ request: TicketBook.Request) async throws -> Data {
        throw GhidraHostError(.install, "this backend keeps no review board: there is no analysis server to keep it.")
    }
    func translations(_ request: GhidraHost.TranslationRequest) async throws -> Data {
        throw GhidraHostError(.install, "this backend keeps no translations: there is no analysis server to keep them.")
    }
    func typeProposals(_ request: TypeProposalBook.Request) async throws -> Data {
        throw GhidraHostError(.install, "this backend keeps no type proposals: there is no analysis server to keep them.")
    }
    func typeLibrary(_ request: GhidraHost.TypeLibraryRequest) async throws -> Data {
        throw GhidraHostError(.install, "this backend keeps no shared types: there is no analysis server to keep them.")
    }
    func addGuid(_ request: GhidraHost.GuidAddRequest) async throws -> Data {
        throw GhidraHostError(.install, "this backend keeps no GUID registry: there is no analysis server to keep it.")
    }
    var keepsCatalog: Bool { false }
    func openImage(_ image: Data, name: String, document: String?, node: String?,
                   origin: CatalogOrigin?) async throws -> Data {
        try await openImage(image, name: name, document: document, node: node)
    }
    func catalog(_ arguments: Data) async throws -> Data {
        throw GhidraHostError(.install, "this backend keeps no catalogue: there is no analysis server to keep it.")
    }
    func catalogLink(_ arguments: Data) async throws -> Data {
        throw GhidraHostError(.install, "this backend keeps no catalogue: there is no analysis server to keep it.")
    }
}

public extension GhidraBackend {
    func releaseModule(_ module: SHA256Digest, by: String) async throws -> Data {
        try await releaseModule(module, by: by, discard: false)
    }

    /// The conflicts left in this module.
    func publishModule(_ module: SHA256Digest, by: String) async throws -> Data {
        try await publishModule(module, by: by, options: GhidraHost.PublishOptions())
    }

    func publishPreview(_ module: SHA256Digest) async throws -> Data {
        try await publishPreview(module, entryReasons: [:])
    }
}

/// The answer a backend gives about a publish — the host in this process and
/// a server alike.
public struct PublishAnswer: Codable, Sendable {
    public var manifest: AnalysisManifest?
    public var typeConflicts: [String]
    public var typeConflictsTaken: [String]
    public var typeConflictOrigins: [String: String]
    /// What the library registry made of the module's library functions.
    public var library: LibraryWriteResult?
    public var staleLinks: [GhidraHost.StaleLink]?
    /// The kept project the store holds for this revision now.
    public var project: ProjectRecord?
    /// What did not go as it should, each with its code: the revision is stored either way.
    public var warnings: [GhidraHost.PublishWarning]?
    /// The first step of the publish still to be done in the project, and why:
    /// the revision is stored, and the module's next call goes on with it.
    public var unfinished: GhidraHost.UnfinishedPublish?
    /// The shared types' version the publish made, when it changed the archive.
    public var typesVersion: Int?
    /// The shared types the publish replaced without a vote, as their author.
    public var typesTakenAsOrigin: [String]?
    /// Taken types brought to the shared archive's version before the export.
    public var typesRefreshed: [GhidraHost.TakenRefreshed]?
    public var typesCameAlong: [GhidraHost.CameAlong]?
    /// Taken types the archive no longer holds: the review's own again.
    public var typesReturned: [String]?
    public var typesAdopted: [String]?
    /// Types this module wrote, the library's from this publish on (§16.1 L2).
    public var typesHeld: [String]?
    public var typesRenamed: [GhidraHost.RenamedType]?
    public var typesSetAside: [GhidraHost.SetAsideType]?
    /// Types the archive withdrew as a library's, with the library's type each
    /// is: unfinished work of this review until what uses them is retyped.
    public var typesReturnedAs: [String: String]?
    public var typeMigration: String?
    /// The registry entries the publish replaced without a vote, as their author.
    public var libraryTakenAsOrigin: [String]?
    /// Registry entries this module's edit of a temporary did not change,
    /// because other modules hold them.
    public var libraryKeptInModule: [String]?
    /// Functions the publish linked to the registry entries that hold their bodies.
    public var libraryLinked: [GhidraHost.LibraryLinked]?
    /// Functions that were an entry's and are the module's own, each with the fact that says so.
    public var libraryUnlinked: [GhidraHost.LibraryUnlinked]?
    /// EDK2 functions whose `Evidence:` line does not hold at the pinned tag.
    public var evidence: [GhidraHost.EvidenceWarning]?
    public var evidenceUnchecked: String?
    public var evidenceChecked: Int?
    /// The profile's gates as the stored revision meets them — reported,
    /// never a refusal: `records_answered` with the gated records not yet
    /// complete or none. Nil for a profile without record gates.
    public var gates: Gates?
    /// Writes that came after the publish read the program: in no revision yet.
    public var unpublishedWrites: Int?
    /// A done that could not give the module back, and what to do.
    public var keptInWork: String?
    /// A done without a publish, or one that dropped the changes: the agreed
    /// proposals that wait for the module's publish (TOOL_CONTRACTS §9.1).
    public var proposalsWaiting: [GhidraHost.WaitingProposal]?

    public struct Gates: Codable, Sendable {
        public var recordsAnswered: RecordsGate?

        private enum CodingKeys: String, CodingKey {
            case recordsAnswered = "records_answered"
        }
    }

    public init(_ publication: GhidraHost.Publication?) {
        manifest = publication?.manifest
        typeConflicts = publication?.typeConflicts ?? []
        typeConflictsTaken = publication?.typeConflictsTaken ?? []
        typeConflictOrigins = publication?.typeConflictOrigins ?? [:]
        library = publication?.library
        library?.became = nil
        staleLinks = publication.map(\.staleLinks).flatMap { $0.isEmpty ? nil : $0 }
        project = publication?.project
        warnings = publication.flatMap { $0.warnings.isEmpty ? nil : $0.warnings }
        unfinished = publication?.unfinished
        typesVersion = publication?.typesVersion
        typesTakenAsOrigin = publication.flatMap { $0.typesTakenAsOrigin.isEmpty ? nil : $0.typesTakenAsOrigin }
        typesRefreshed = publication.flatMap { $0.typesRefreshed.isEmpty ? nil : $0.typesRefreshed }
        typesCameAlong = publication.flatMap { $0.typesCameAlong.isEmpty ? nil : $0.typesCameAlong }
        typesReturned = publication.flatMap { $0.typesReturned.isEmpty ? nil : $0.typesReturned }
        typesAdopted = publication.flatMap { $0.typesAdopted.isEmpty ? nil : $0.typesAdopted }
        typesHeld = publication.flatMap { $0.typesHeld.isEmpty ? nil : $0.typesHeld }
        typesRenamed = publication.flatMap { $0.typesRenamed.isEmpty ? nil : $0.typesRenamed }
        typesSetAside = publication.flatMap { $0.typesSetAside.isEmpty ? nil : $0.typesSetAside }
        typesReturnedAs = publication.flatMap { $0.typesReturnedAs.isEmpty ? nil : $0.typesReturnedAs }
        typeMigration = publication?.typeMigration
        libraryTakenAsOrigin = publication.flatMap { $0.libraryTakenAsOrigin.isEmpty ? nil : $0.libraryTakenAsOrigin }
        libraryKeptInModule = publication.flatMap { $0.libraryKeptInModule.isEmpty ? nil : $0.libraryKeptInModule }
        libraryLinked = publication.flatMap { $0.libraryLinked.isEmpty ? nil : $0.libraryLinked }
        libraryUnlinked = publication.flatMap { $0.libraryUnlinked.isEmpty ? nil : $0.libraryUnlinked }
        evidence = publication.map(\.evidence).flatMap { $0.isEmpty ? nil : $0 }
        evidenceUnchecked = publication?.evidenceUnchecked
        evidenceChecked = publication.flatMap { $0.evidenceChecked > 0 ? $0.evidenceChecked : nil }
        unpublishedWrites = publication?.unpublishedWrites
        gates = publication?.manifest.reading.flatMap(RecordsGate.of(reading:)).map { Gates(recordsAnswered: $0) }
    }

    private enum CodingKeys: String, CodingKey {
        case manifest
        case typeConflicts = "type_conflicts"
        case typeConflictsTaken = "type_conflicts_taken"
        case typeConflictOrigins = "type_conflict_origins"
        case library
        case staleLinks = "stale_links"
        case project
        case warnings
        case unfinished
        case typesVersion = "types_version"
        case typesTakenAsOrigin = "types_taken_as_origin"
        case typesRefreshed = "types_refreshed"
        case typesCameAlong = "types_came_along"
        case typesReturned = "types_returned"
        case typesAdopted = "types_adopted"
        case typesHeld = "types_held"
        case typesRenamed = "types_renamed"
        case typesSetAside = "types_set_aside"
        case typesReturnedAs = "types_returned_as"
        case typeMigration = "type_migration"
        case libraryTakenAsOrigin = "library_taken_as_origin"
        case libraryKeptInModule = "library_kept_in_module"
        case libraryLinked = "library_linked"
        case libraryUnlinked = "library_unlinked"
        case evidence
        case evidenceUnchecked = "evidence_unchecked"
        case evidenceChecked = "evidence_checked"
        case gates
        case unpublishedWrites = "unpublished_writes"
        case keptInWork = "kept_in_work"
        case proposalsWaiting = "proposals_waiting"
    }
}

extension GhidraHost: GhidraBackend {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    public func listModules() async throws -> Data {
        try Self.encode(await summaries())
    }

    public func openImage(_ image: Data, name: String, document: String?, node: String?) async throws -> Data {
        try await openImage(image, name: name, document: document, node: node, origin: nil)
    }

    public nonisolated var keepsCatalog: Bool { true }

    public func openImage(_ image: Data, name: String, document: String?, node: String?,
                          origin: CatalogOrigin?) async throws -> Data {
        // Made, it has its source too, whatever becomes of the call (M15).
        try await Self.toItsEnd { try await self.openImageSteps(image, name: name, document: document, node: node, origin: origin) }
    }

    private func openImageSteps(_ image: Data, name: String, document: String?, node: String?,
                                origin: CatalogOrigin?) async throws -> Data {
        let state = try await create(module: image, name: name, source: .init(document: document, node: node),
                                     patience: makingPatience)
        let module = Self.moduleDigest(of: image)
        let hello = Self.merging(Self.merging(try await read(module, "/v1/hello"), Self.ecCreated(state)), Self.ecRewritten(image))
        guard let origin else { return hello }
        let catalog = await recordCatalogSource(module: module, isEC: state.module.kind == "EC", origin: origin)
        return Self.merging(hello, ["catalog": catalog ?? NSNull()])
    }

    /// A JSON object with more keys beside its own.
    static func merging(_ data: Data, _ keys: [String: Any]) -> Data {
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return data }
        for (key, value) in keys { object[key] = value }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? data
    }

    public func catalog(_ arguments: Data) async throws -> Data {
        try await catalog(try Self.catalogQuery(arguments))
    }

    public func catalogLink(_ arguments: Data) async throws -> Data {
        try await catalogLink(try Self.catalogLinkRequest(arguments))
    }

    public func openModule(_ module: SHA256Digest) async throws -> Data {
        withECRAM(try await read(module, "/v1/hello"), of: module)
    }

    /// An owner's hello with an EC module's RAM block beside it (W11).
    public func withECRAM(_ hello: Data, of module: SHA256Digest) -> Data {
        guard let state = try? project(module).state() else { return hello }
        let said = Self.ecCreated(state)
        return said.isEmpty ? hello : Self.merging(hello, said)
    }

    public func readCall(_ module: SHA256Digest, _ call: String, query: [String: String]) async throws -> Data {
        let suffix = query.isEmpty ? "" : "?" + FormQuery.encode(query)
        let data = await throughRegistry(try await read(module, "/v1/\(call)\(suffix)"), module: module, call: call)
        return call == "interfaces" ? await namedByGuidRegistry(data) : data
    }

    public func writeCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data {
        try await write(module, "/v1/\(call)", body: body)
    }

    public func previewCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data {
        try await preview(module, "/v1/\(call)", body: body)
    }

    public func publishModule(_ module: SHA256Digest, by: String,
                              options: GhidraHost.PublishOptions) async throws -> Data {
        try await publishForClient(module, by: by, options: options)
    }

    public func publishPreview(_ module: SHA256Digest, entryReasons: [String: String]) async throws -> Data {
        try await previewForClient(module, entryReasons: entryReasons)
    }

    public func takeModule(_ module: SHA256Digest) async throws -> Data {
        try await takeForClient(module)
    }

    public func library(_ module: SHA256Digest, _ request: GhidraHost.LibraryRequest) async throws -> Data {
        try await library(module, request, holder: nil)
    }

    public func releaseModule(_ module: SHA256Digest, by: String, discard: Bool) async throws -> Data {
        try await releaseForClient(module, by: by, discard: discard)
    }

    public func forgetModule(_ module: SHA256Digest) async throws -> Data {
        let name = Self.publisher?.account.map { "\($0) (token \(callerHolder))" } ?? callerHolder
        return try await forget(module, by: .init(holder: nil, name: name, administers: Self.callerAdministers)).answer.encoded()
    }

    /// Offered by this host's own holder — the server's local MCP.
    public func addGuid(_ request: GhidraHost.GuidAddRequest) async throws -> Data {
        try await addGuid(request, by: callerHolder)
    }

    /// Reported by this host's own holder — the server's local MCP.
    public func reportIssue(_ report: IssueBook.Report) async throws -> Data {
        try await reportIssue(report, by: callerHolder)
    }

    public nonisolated func reportIssue(_ report: IssueBook.Report, by reporter: String,
                                        limit: IssueBook.OpenLimit? = nil, outside: Bool = false) async throws -> Data {
        guard let issues else {
            throw GhidraHostError(.install, "this host keeps no reports: there is no analysis server to send it to. "
                + "Tell the person instead, with the call, its arguments and what came back.")
        }
        return try IssueBook.encoder.encode(try await issues.report(report, by: reporter, limit: limit, outside: outside))
    }

    public func myIssues(_ query: IssueBook.Query) async throws -> Data {
        try await myIssues(by: callerHolder, query)
    }

    public func confirmIssue(_ id: String, works: Bool, note: String?) async throws -> Data {
        try await confirmIssue(id, works: works, note: note, by: callerHolder)
    }

    /// Called by this host's own holder — the server's local MCP.
    public func tickets(_ request: TicketBook.Request) async throws -> Data {
        try await ticketCall(request, holder: callerHolder)
    }

    public func typeProposals(_ request: TypeProposalBook.Request) async throws -> Data {
        try await typeProposalCall(request, holder: callerHolder)
    }

    public func typeLibrary(_ request: GhidraHost.TypeLibraryRequest) async throws -> Data {
        try await typeLibraryCall(request, holder: callerHolder)
    }

    public nonisolated func myIssues(by reporter: String, _ query: IssueBook.Query) async throws -> Data {
        guard let issues else {
            throw GhidraHostError(.install, "this host keeps no reports: there is no analysis server to read them from.")
        }
        return try await issues.mine(reporter, query)
    }

    public nonisolated func confirmIssue(_ id: String, works: Bool, note: String?, by reporter: String,
                                         outside: Bool = false) async throws -> Data {
        guard let issues else {
            throw GhidraHostError(.install, "this host keeps no reports: there is no analysis server to confirm one on.")
        }
        return try IssueBook.encoder.encode(try await issues.confirm(id, by: reporter, works: works, note: note, outside: outside))
    }
}

/// A `byteripper-server`'s Ghidra role, over `/ghidra/v1`: what the app's
/// tools relay to when the analyses are kept on a server.
public struct GhidraRemote: GhidraBackend {
    public let base: URL
    private let token: String?
    private let session: URLSession

    public init(base: URL, token: String?, session: URLSession = .shared) {
        self.base = base
        self.token = token?.isEmpty == true ? nil : token
        self.session = session
    }

    public func listModules() async throws -> Data { try await call("GET", "modules") }

    public func openImage(_ image: Data, name: String, document: String?, node: String?) async throws -> Data {
        try await openImage(image, name: name, document: document, node: node, origin: nil)
    }

    public var keepsCatalog: Bool { true }

    /// The dumps whose composition went to which server, at which walk
    /// version: sent once per server and process.
    private static let compositionsSent = CompositionsSent()

    /// The create's body is the image, always: a server that does not know
    /// the catalogue ignores the query's `dump_sha256`, `dump_file` and
    /// `dump_cut`. The dump's composition goes before the first create from
    /// it, in a request of its own (`catalog/composition`), which such a
    /// server answers 404 (§20.2 `dump_modules`).
    public func openImage(_ image: Data, name: String, document: String?, node: String?,
                          origin: CatalogOrigin?) async throws -> Data {
        var query = ["name": name]
        query["document"] = document
        query["node"] = node
        if let origin {
            if let composition = origin.composition {
                let key = "\(base.absoluteString)|\(composition.dump.hex)|\(composition.walk)"
                if await !Self.compositionsSent.contains(key) {
                    do {
                        _ = try await call("POST", "catalog/composition", body: try JSONEncoder().encode(composition),
                                           timeout: 120)
                        await Self.compositionsSent.insert(key)
                    } catch let error as GhidraHostError where error.status == 404 {
                        // A server before the catalogue: the create is as it was.
                        await Self.compositionsSent.insert(key)
                    } catch {
                        // Not kept this time; asked again at the next create.
                    }
                }
            }
            query["dump_sha256"] = origin.dump.hex
            query["dump_file"] = origin.file
            if origin.cut { query["dump_cut"] = "1" }
        }
        return try await call("POST", "modules", query: query, body: image, timeout: 1800)
    }

    public func catalog(_ arguments: Data) async throws -> Data {
        try await call("POST", "catalog", body: arguments)
    }

    public func catalogLink(_ arguments: Data) async throws -> Data {
        try await call("POST", "catalog/link", body: arguments)
    }

    public func openModule(_ module: SHA256Digest) async throws -> Data {
        try await call("GET", "modules/\(module.hex)/hello")
    }

    public func readCall(_ module: SHA256Digest, _ call: String, query: [String: String]) async throws -> Data {
        try await self.call("GET", "modules/\(module.hex)/\(call)", query: query)
    }

    public func writeCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data {
        try await self.call("POST", "modules/\(module.hex)/write/\(call)", body: body)
    }

    public func previewCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data {
        try await self.call("POST", "modules/\(module.hex)/preview/\(call)", body: body)
    }

    public func forgetModule(_ module: SHA256Digest) async throws -> Data {
        try await call("DELETE", "modules/\(module.hex)")
    }

    public func typeUses(name: String, limit: Int) async throws -> Data {
        try await call("GET", "type-uses", query: ["name": name, "limit": String(limit)])
    }

    public func publishModule(_ module: SHA256Digest, by: String,
                              options: GhidraHost.PublishOptions) async throws -> Data {
        try await call("POST", "modules/\(module.hex)/publish", query: ["by": by],
                       body: try Self.publishBody(options.entryReasons), timeout: 3600)
    }

    /// A publish's body: the reasons for the entries it adds to, or nothing.
    private static func publishBody(_ entryReasons: [String: String]) throws -> Data {
        entryReasons.isEmpty ? Data()
            : try JSONSerialization.data(withJSONObject: ["entry_reasons": entryReasons], options: [.sortedKeys])
    }

    public func publishPreview(_ module: SHA256Digest, entryReasons: [String: String]) async throws -> Data {
        try await call("POST", "modules/\(module.hex)/publish", query: ["dry_run": "1"],
                       body: try Self.publishBody(entryReasons), timeout: 3600)
    }

    public func takeModule(_ module: SHA256Digest) async throws -> Data {
        try await call("POST", "modules/\(module.hex)/lease")
    }

    public func releaseModule(_ module: SHA256Digest, by: String, discard: Bool) async throws -> Data {
        var query = ["by": by]
        if discard { query["discard"] = "1" }
        return try await call("POST", "modules/\(module.hex)/release", query: query, timeout: 3600)
    }

    public func library(_ module: SHA256Digest, _ request: GhidraHost.LibraryRequest) async throws -> Data {
        try await call("POST", "modules/\(module.hex)/library", body: try JSONEncoder().encode(request),
                       timeout: 1800)
    }

    public func reportIssue(_ report: IssueBook.Report) async throws -> Data {
        try await call("POST", "issues", body: try JSONEncoder().encode(report), timeout: 30)
    }

    public func addGuid(_ request: GhidraHost.GuidAddRequest) async throws -> Data {
        try await call("POST", "guids", body: try JSONEncoder().encode(request), timeout: 30)
    }

    public func myIssues(_ query: IssueBook.Query) async throws -> Data {
        try await call("GET", "issues/mine", query: query.items, timeout: 20)
    }

    public func confirmIssue(_ id: String, works: Bool, note: String?) async throws -> Data {
        try await call("POST", "issues/\(id)/confirm",
                       body: try JSONEncoder().encode(IssueBook.Confirmation(works: works, note: note)), timeout: 20)
    }

    public func tickets(_ request: TicketBook.Request) async throws -> Data {
        try await call("POST", "tickets", body: try JSONEncoder().encode(request), timeout: 30)
    }

    /// The first list after a server's start reads every description.
    public func translations(_ request: GhidraHost.TranslationRequest) async throws -> Data {
        try await call("POST", "translations", body: try JSONEncoder().encode(request), timeout: 60)
    }

    /// A proposal reads the module's publish first: as long as a dry run.
    public func typeProposals(_ request: TypeProposalBook.Request) async throws -> Data {
        try await call("POST", "type-proposals", body: try JSONEncoder().encode(request), timeout: 3600)
    }

    public func typeLibrary(_ request: GhidraHost.TypeLibraryRequest) async throws -> Data {
        try await call("POST", "type-library", body: try JSONEncoder().encode(request), timeout: 120)
    }

    /// The server's answer: nil when no owner has the module open. A server
    /// older than the route answers 404, which is thrown: unknown, not "not
    /// open".
    public func ownerHasUnpublishedWrites(_ module: SHA256Digest) async throws -> Bool? {
        let live = try JSONDecoder().decode(GhidraLive.self, from: try await call("GET", "live/\(module.hex)", timeout: 20))
        return live.live ? (live.unpublishedWrites ?? false) : nil
    }

    /// The review kit's manifest (`ReviewKit.Manifest`), and one of its files.
    public func kitManifest() async throws -> Data { try await call("GET", "kit", timeout: 20) }
    public func kitFile(_ path: String) async throws -> Data { try await call("GET", "kit/\(path)", timeout: 20) }

    /// The kit's source for the app's `ReviewKitCache`.
    public var kitSource: ReviewKitCache.Source {
        ReviewKitCache.Source(manifest: { try await kitManifest() }, file: { try await kitFile($0) })
    }

    private func call(_ method: String, _ path: String, query: [String: String] = [:], body: Data? = nil,
                      timeout: TimeInterval = 600) async throws -> Data {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = (components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path)
            + "/ghidra/v1/" + path
        if !query.isEmpty {
            components.percentEncodedQuery = FormQuery.encode(query)
        }
        var request = URLRequest(url: components.url!)
        // Set, not given to `init`: see `GhidraHost.call`.
        request.timeoutInterval = timeout
        request.httpMethod = method
        request.httpBody = body ?? (method == "POST" ? Data() : nil)
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await ServerPatience.data(for: request, in: session)
        } catch {
            throw GhidraHostError(.owner, "the analysis server cannot be reached: \(error.localizedDescription)")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let failure = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = failure?["error"] as? String ?? ServerRedirect.message(status)
                ?? HTTPURLResponse.localizedString(forStatusCode: status)
            throw GhidraHostError(.refused, message, status: status, rights: failure?["rights"] as? [String] ?? [],
                                  code: failure?["code"] as? String)
        }
        return data
    }
}

/// `GET /ghidra/v1/live/:module`: whether an owner has the module open, and
/// whether its program holds writes the store has not got.
public struct GhidraLive: Codable, Equatable, Sendable {
    public let live: Bool
    public let unpublishedWrites: Bool?

    public init(live: Bool, unpublishedWrites: Bool?) {
        self.live = live
        self.unpublishedWrites = unpublishedWrites
    }

    enum CodingKeys: String, CodingKey {
        case live
        case unpublishedWrites = "unpublished_writes"
    }
}

/// The keys of the compositions a process sent, by server, dump and walk.
actor CompositionsSent {
    private var keys: Set<String> = []
    func contains(_ key: String) -> Bool { keys.contains(key) }
    func insert(_ key: String) { keys.insert(key) }
}
