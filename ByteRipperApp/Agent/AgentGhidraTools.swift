import AgentDocuments
import AgentKit
import CodeAnalysis
import Foundation
import GhidraHost
import UEFITool
import UEFIToolUI

/// The review tools of Ghidra on the app's own MCP server
/// (`Design/SERVER_PLAN.md` §6.4), relayed to the server Settings ▸ Code
/// Analysis names, so an agent goes from a UEFI node to a rename on one
/// connection. `ghidra_create` takes a node of an open dump and sends its
/// bytes — `GhidraNodeOpen`, which `byteripper-server` serves too
/// (`Packages/AgentDocuments`).
///
/// The list is fixed while the app runs, like every list here; which server
/// answers is decided at each call, so a change of the setting needs no
/// restart. Modules are reviewed on an analysis server only: its Ghidra is
/// patched, and the app ships none. With no server named, a call says so.
@MainActor
final class AgentGhidraTools {
    private let desk: AgentDesk

    init(desk: AgentDesk) {
        self.desk = desk
    }

    nonisolated func tools() -> [AgentTool] {
        GhidraNodeOpen.tools(backend: CurrentGhidraBackend(), documents: desk,
                             description: Self.openDescription,
                             document: "The dump the node is in. Default: the focused one.")
    }

    /// `ghidra_create` by a node, in the app's words.
    private nonisolated static let openDescription = """
            Opens a module for a review in Ghidra and answers its owner's `hello`: program, functions, \
            unpublished changes. Give the PE32/TE image `node` of a dump (`uefi_find` with \
            `name: "PE32 image"` or `"TE image"` lists them) and its `document`: its bytes go to \
            Ghidra, whose project is made the first time — seconds for a PEIM, a minute for a large \
            DXE driver. A module seen before opens by `module`, the SHA-256 the answer gives. Ghidra is \
            the analysis server's, which Settings ▸ Code Analysis names; without one the tool \
            refuses. Then read, rename, type and comment with the other `ghidra_` tools and \
            `ghidra_publish`: every ByteRipper reading shows the result. A review aims at C that reads \
            like source — enums for constants, structures for pointer walks, comments a source would \
            have; the rules are the review kit's, offered as resources when an analysis server is \
            named: `byteripper://kit/ghidra-review/SKILL.md`, then the module's kind's \
            (`ghidra-uefi/SKILL.md` or `ghidra-ec/SKILL.md`).
            """
}

/// The `byteripper-server` the setting names, at the moment of each call.
struct CurrentGhidraBackend: GhidraBackend {
    /// The app's own, unless a test hands it another.
    @MainActor static var location: CodeAnalysisLocation = .shared

    private func resolve() async throws -> GhidraBackend {
        guard let server = await MainActor.run(body: { Self.location.server }) else {
            throw GhidraHostError(.install, "Modules are reviewed on an analysis server, and this Mac is connected to none: "
                + "choose the server and enter its token in Settings ▸ Code Analysis.")
        }
        return GhidraRemote(base: server.url, token: server.token)
    }

    func listModules() async throws -> Data { try await resolve().listModules() }
    func openImage(_ image: Data, name: String, document: String?, node: String?) async throws -> Data {
        try await resolve().openImage(image, name: name, document: document, node: node)
    }
    func openImage(_ image: Data, name: String, document: String?, node: String?,
                   origin: CatalogOrigin?) async throws -> Data {
        try await resolve().openImage(image, name: name, document: document, node: node, origin: origin)
    }
    /// Always a server: without one, every call is refused before it starts.
    var keepsCatalog: Bool { true }
    func catalog(_ arguments: Data) async throws -> Data { try await resolve().catalog(arguments) }
    func catalogLink(_ arguments: Data) async throws -> Data { try await resolve().catalogLink(arguments) }
    func openModule(_ module: SHA256Digest) async throws -> Data { try await resolve().openModule(module) }
    func readCall(_ module: SHA256Digest, _ call: String, query: [String: String]) async throws -> Data {
        try await resolve().readCall(module, call, query: query)
    }
    func writeCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data {
        try await resolve().writeCall(module, call, body: body)
    }
    func previewCall(_ module: SHA256Digest, _ call: String, body: Data) async throws -> Data {
        try await resolve().previewCall(module, call, body: body)
    }
    func publishModule(_ module: SHA256Digest, by: String,
                       options: GhidraHost.PublishOptions) async throws -> Data {
        try await resolve().publishModule(module, by: by, options: options)
    }
    // Every call of the protocol is passed on. `GhidraBackend` has no
    // defaults for them — those are `GhidraBackendWithoutServer`'s — so one
    // left out fails to compile; before, `ghidra_type_uses`, `ghidra_forget`
    // and the type proposals answered "no server" here while there was one.
    func publishPreview(_ module: SHA256Digest, entryReasons: [String: String]) async throws -> Data {
        try await resolve().publishPreview(module, entryReasons: entryReasons)
    }
    func ownerHasUnpublishedWrites(_ module: SHA256Digest) async throws -> Bool? {
        try await resolve().ownerHasUnpublishedWrites(module)
    }
    func forgetModule(_ module: SHA256Digest) async throws -> Data {
        try await resolve().forgetModule(module)
    }
    func typeUses(name: String, limit: Int) async throws -> Data {
        try await resolve().typeUses(name: name, limit: limit)
    }
    func addGuid(_ request: GhidraHost.GuidAddRequest) async throws -> Data {
        try await resolve().addGuid(request)
    }
    func takeModule(_ module: SHA256Digest) async throws -> Data {
        try await resolve().takeModule(module)
    }
    func releaseModule(_ module: SHA256Digest, by: String, discard: Bool) async throws -> Data {
        try await resolve().releaseModule(module, by: by, discard: discard)
    }
    func library(_ module: SHA256Digest, _ request: GhidraHost.LibraryRequest) async throws -> Data {
        try await resolve().library(module, request)
    }
    func reportIssue(_ report: IssueBook.Report) async throws -> Data {
        try await resolve().reportIssue(report)
    }

    func myIssues(_ query: IssueBook.Query) async throws -> Data {
        try await resolve().myIssues(query)
    }

    func confirmIssue(_ id: String, works: Bool, note: String?) async throws -> Data {
        try await resolve().confirmIssue(id, works: works, note: note)
    }

    func tickets(_ request: TicketBook.Request) async throws -> Data {
        try await resolve().tickets(request)
    }

    func translations(_ request: GhidraHost.TranslationRequest) async throws -> Data {
        try await resolve().translations(request)
    }

    func typeProposals(_ request: TypeProposalBook.Request) async throws -> Data {
        try await resolve().typeProposals(request)
    }

    func typeLibrary(_ request: GhidraHost.TypeLibraryRequest) async throws -> Data {
        try await resolve().typeLibrary(request)
    }
}
