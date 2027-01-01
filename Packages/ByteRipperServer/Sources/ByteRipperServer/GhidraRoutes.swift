import CodeAnalysis
import Foundation
import GhidraHost
import HTTPService
import ServerConsole

/// The Ghidra role's routes, under `/ghidra/v1` (`Design/SERVER_PLAN.md` §6):
/// a module opened by its bytes, the owner's reads and writes by a closed
/// list, publish and release under the host's lease. No path of the server
/// is ever named in a request or an answer.
enum GhidraRoutes {
    static let prefix = "/ghidra/v1"

    /// The owner's read calls a client may make (`Design/GHIDRA_SHARED_PLAN.md` §7.1).
    static let reads: [String] = ["hello", "functions", "gaps", "function/", "disassembly/", "bytes", "xrefs", "data", "strings", "review", "type",
                                   "types", "description", "interfaces", "records", "unpublished", "profile", "groups", "sibling/match",
                                   "similar/match", "sibling/hint"]
    /// The owner's write calls, each under the host's lease.
    static let writes: Set<String> = ["rename/function", "rename/label", "create/function", "delete/function", "set/flow",
                                      "merge/functions", "clear/locals", "rename/variable",
                                      "rename/variables", "set/signature", "set/comment", "set/comments",
                                      "set/data", "set/description", "set/interfaces", "set/group", "set/record", "set/code-mode", "redecode", "set/equate",
                                      "function/extend", "ec/reapply", "sibling/transfer",
                                      "type", "save"]

    /// `ghidra.use` for every route; publish and release write into the store
    /// too, and need `cas.write` beside it (`Design/SERVER_HEADLESS_PLAN.md`
    /// decision 4).
    /// The console's Leases page: the same rows and the same close as the routes.
    static func consoleLeases(_ host: GhidraHost) -> ConsoleLeases {
        ConsoleLeases(list: {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return (try? encoder.encode(await host.leaseRows())) ?? Data("[]".utf8)
        }, close: { module, by in
            let digest = try digest(module)
            let closed = try await answer { try await host.closeLease(digest, by: by) }
            return try JSONEncoder().encode(closed)
        }, forget: { module, by in
            let digest = try digest(module)
            // The console's route has asked for `console.manage`.
            return try await answer {
                try await host.forget(digest, by: .init(holder: "the console", name: by, administers: true)).answer.encoded()
            }
        }, localHolder: localHolder, sources: {
            await host.moduleSources().map {
                ConsoleModuleSource(module: $0.module, name: $0.name, document: $0.document, holder: $0.holder)
            }
        })
    }

    /// The console's catalogue over the host's.
    static func consoleCatalog(_ host: GhidraHost) -> ConsoleCatalog {
        ConsoleCatalog(read: { arguments in
            try await answer { try await host.catalog(arguments) }
        }, describe: { body, by in
            try await answer { try await host.describeCatalogDump(body, by: by) }
        }, link: { body, by in
            try await answer { try await host.catalogLinkByConsole(body, by: by) }
        }, book: {
            try await answer { try await host.catalogBookJSON() }
        }, edit: { body in
            try await answer { try await host.editCatalog(body) }
        }, differences: { firmware in
            try await answer { try await host.catalogDifferences(firmware) }
        })
    }

    /// The console's Issues page over the host's reports.
    static func consoleIssues(_ host: GhidraHost) -> ConsoleIssues? {
        guard let book = host.issues else { return nil }
        return ConsoleIssues(list: { all in
            (try? IssueBook.encoder.encode(await book.list(all: all))) ?? Data("[]".utf8)
        }, listOf: { holders in
            (try? IssueBook.encoder.encode(await book.list(of: holders))) ?? Data("[]".utf8)
        }, resolve: { id, by, note in
            let resolved = try await answer { try await book.resolve(id, by: by, note: note) }
            return try IssueBook.encoder.encode(resolved)
        }, setStatus: { id, status, by, note, build in
            guard let known = IssueBook.Status(rawValue: status) else {
                throw HTTPError(.badRequest, "status is one of "
                    + IssueBook.Status.allCases.map(\.rawValue).joined(separator: ", "))
            }
            let moved = try await answer { try await book.setStatus(id, known, by: by, note: note, build: build) }
            return try IssueBook.encoder.encode(moved)
        })
    }

    /// The console's Tickets page over the host's review board.
    static func consoleTickets(_ host: GhidraHost) -> ConsoleTickets? {
        guard let book = host.tickets else { return nil }
        return ConsoleTickets(list: {
            (try? TicketBook.encoder.encode(await book.list().map(TicketBook.Listed.init))) ?? Data("[]".utf8)
        }, listOf: { holders in
            (try? TicketBook.encoder.encode(await book.list(of: holders).map(TicketBook.Listed.init))) ?? Data("[]".utf8)
        }, force: { module, remark, status, close, note, by in
            var value: TicketBook.Status?
            if let status {
                guard let known = TicketBook.Status(rawValue: status) else {
                    throw HTTPError(.badRequest, "no status \(status)")
                }
                value = known
            }
            let ticket = try await answer { try await book.force(module: module, remark: remark, status: value,
                                                                  close: close, note: note, by: by) }
            return try TicketBook.encoder.encode(TicketBook.Listed(ticket))
        }, removeStray: { module in
            let ticket = try await answer { try await host.removeStrayTicket(module) }
            return try TicketBook.encoder.encode(TicketBook.Listed(ticket))
        }, proposals: host.typeProposals.map { proposals in
            { (try? TicketBook.encoder.encode(await proposals.list().map(TypeProposalBook.Listed.init))) ?? Data("[]".utf8) }
        }, decide: host.typeProposals.map { _ in
            { id, agree, note, by in
                let proposal = try await answer { try await host.decideProposal(id, agree: agree, note: note, by: by) }
                return try TicketBook.encoder.encode(TypeProposalBook.Listed(proposal))
            }
        })
    }

    /// Who holds a module taken on the server's own MCP socket.
    static let localHolder = "local MCP"

    static func routes(host: GhidraHost, kit: ReviewKit? = nil,
                       published: @escaping @Sendable () async -> Void) -> HTTPRouter {
        var router = HTTPRouter()

        // A review's name for a GUID, offered to the GUID registry by whoever
        // the token is. The store changes, so the feed looks again.
        router.add("POST", "\(prefix)/guids", maxBodyBytes: 64 << 10, access: .rights([.ghidraUse])) { request in
            let offer = try request.json(GhidraHost.GuidAddRequest.self)
            let data = try await answer { try await host.addGuid(offer, by: holder(request)) }
            if offer.dryRun != true { await published() }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }

        // Open to an account at `analyse` too (`mayReport`).
        // A report about a tool, by whoever the token is; an administrator
        // lists them and marks one resolved (`IssueBook`).
        router.add("POST", "\(prefix)/issues", maxBodyBytes: 256 << 10, access: .token) { request in
            try await report(request, to: host)
        }
        // The token's own reports, open and resolved, with the answers.
        router.add("GET", "\(prefix)/issues/mine", access: .token) { request in
            try mayReport(request)
            let data = try await answer { try await host.myIssues(by: holder(request), try .init(items: request.query)) }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }
        // The reporter's answer to a fix: only the token that reported it.
        router.add("POST", "\(prefix)/issues/:id/confirm", maxBodyBytes: 32 << 10, access: .token) { request in
            try await confirm(request, to: host)
        }
        // The review board: every call one route, the caller's holder the
        // token's name, the agent's own name in the request (`TicketBook`).
        router.add("POST", "\(prefix)/tickets", maxBodyBytes: 256 << 10, access: .rights([.ghidraUse])) { request in
            let call = try request.json(TicketBook.Request.self)
            let data = try await answer { try await host.ticketCall(call, holder: holder(request)) }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }
        // The translated module descriptions, drafts included: for accounts
        // that review alone. The body holds a whole text of 256 KiB as JSON.
        router.add("POST", "\(prefix)/translations", maxBodyBytes: 1 << 20, access: .rights([.ghidraUse])) { request in
            let call = try request.json(GhidraHost.TranslationRequest.self)
            let data = try await answer {
                try await GhidraHost.$publisher.withValue(publisher(request)) { try await host.translations(call) }
            }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }
        // Agents' proposals to replace shared types, and their votes
        // (`TypeProposalBook`): the holder is the token's name.
        router.add("POST", "\(prefix)/type-proposals", maxBodyBytes: 256 << 10, access: .rights([.ghidraUse])) { request in
            let call = try request.json(TypeProposalBook.Request.self)
            let data = try await answer { try await host.typeProposalCall(call, holder: holder(request)) }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }
        // A shared type's library (TOOL_CONTRACTS §16.1): named in the
        // archive's next version, or the types that have none.
        router.add("POST", "\(prefix)/type-library", maxBodyBytes: 64 << 10, access: .rights([.ghidraUse])) { request in
            let call = try request.json(GhidraHost.TypeLibraryRequest.self)
            let data = try await answer { try await host.typeLibraryCall(call, holder: holder(request)) }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }
        router.add("GET", "\(prefix)/issues", access: .rights([.admin])) { request in
            guard let book = host.issues else { throw HTTPError(.notFound, "this server keeps no reports") }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"],
                                body: try IssueBook.encoder.encode(await book.list(all: request.query["all"] == "1")))
        }

        // Whether an owner has the module open, and whether that program
        // holds writes the store has not got: what `code_query` answers as
        // `live` and `unpublished_writes`. Asking starts no owner.
        router.add("GET", "\(prefix)/live/:module", access: .rights([.ghidraUse])) { request in
            let module = try digest(request.parameters["module"])
            let unpublished = try await answer { try await host.ownerHasUnpublishedWrites(module) }
            return .json(GhidraLive(live: unpublished != nil, unpublishedWrites: unpublished))
        }

        // The review kit (`ReviewKit`): the manifest, then each file by its
        // path. A server whose folder has no kit says so, and a client then
        // offers its agents nothing.
        router.add("GET", "\(prefix)/kit", access: .rights([.ghidraUse])) { _ in
            guard let kit else { throw HTTPError(.notFound, "this server has no review kit") }
            return .json(kit.manifest)
        }
        router.add("GET", "\(prefix)/kit/*path", access: .rights([.ghidraUse])) { request in
            let path = request.parameters["path"] ?? ""
            guard let text = kit?.texts[path] else { throw HTTPError(.notFound, "\(path) is not a file of the review kit") }
            return .bytes(Data(text.utf8), type: "text/markdown; charset=utf-8")
        }

        router.add("GET", "\(prefix)/modules", access: .rights([.ghidraUse])) { _ in
            .json(await host.summaries())
        }

        // Open a module by its bytes: its project is made the first time —
        // tens of seconds for a large DXE driver — and its owner started.
        router.add("POST", "\(prefix)/modules", access: .rights([.ghidraUse])) { request in
            guard !request.body.isEmpty else { throw HTTPError(.badRequest, "send the module's bytes as the body") }
            // Where the bytes came from, for the catalogue (§20.2): the dump's
            // SHA-256 and file in the query. The body is the image; the dump's
            // composition comes before, by `catalog/composition`.
            let image = request.body
            let origin = try request.query["dump_sha256"].map { text -> CatalogOrigin in
                guard let dump = SHA256Digest(hex: text) else { throw HTTPError(.badRequest, "dump_sha256 is a SHA-256") }
                return CatalogOrigin(dump: dump, file: request.query["dump_file"].flatMap { $0.isEmpty ? nil : $0 },
                                     cut: request.query["dump_cut"] == "1")
            }
            // An EC image (kind EC) is named by its version string; `phase`
            // and `uefi` are a UEFI module's and do not apply to it.
            let name = request.query["name"].flatMap { $0.isEmpty ? nil : $0 }
                ?? GhidraHost.ecModuleName(image) ?? "module"
            guard name.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0) }) else {
                throw HTTPError(.badRequest, "a module's name is letters, digits, '.', '_' and '-'")
            }
            let phase = try request.query["phase"].map { text -> GhidraHost.Phase in
                guard let phase = GhidraHost.Phase(rawValue: text) else {
                    throw HTTPError(.badRequest, "phase is pei or dxe")
                }
                return phase
            }
            let source = ProjectState.Source(path: nil, document: request.query["document"], node: request.query["node"])
            let uefi = request.query["uefi"] != "0", caller = request.principal?.name
            let module = GhidraHost.moduleDigest(of: image)
            // Made, it has its source too, whatever becomes of the call (M15).
            // The owner's hello, as a host on this Mac answers `ghidra_create`:
            // the program, its functions, `changed`, `writes_lost`, the
            // language patch. What the project adds goes beside it.
            let (state, hello, catalog) = try await GhidraHost.toItsEnd {
                let state = try await answer {
                    try await host.create(module: image, name: name, source: source, phase: phase,
                                          uefi: uefi, patience: await host.makingPatience)
                }
                let hello = try await answer { try await host.read(module, "/v1/hello") }
                guard let origin else { return (state, hello, Data?.none) }
                let catalog = await GhidraHost.$caller.withValue(caller) {
                    await host.recordCatalogSource(module: module, isEC: state.module.kind == "EC", origin: origin)
                }
                return (state, hello, try catalog.map { try JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed]) })
            }
            let opened = try JSONEncoder().encode(Opened(module: module.hex, name: state.module.name, kind: state.module.kind,
                                                         phase: state.module.phase, reviewed: state.reviewed,
                                                         published: state.published))
            var merged = (try? JSONSerialization.jsonObject(with: hello)) as? [String: Any] ?? [:]
            // An EC module's RAM block, and a warning where it is assumed (W11).
            for (key, value) in GhidraHost.ecCreated(state) { merged[key] = value }
            for (key, value) in GhidraHost.ecRewritten(image) { merged[key] = value }
            if origin != nil {
                merged["catalog"] = try catalog.map { try JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) } ?? NSNull()
            }
            for (key, value) in (try JSONSerialization.jsonObject(with: opened)) as? [String: Any] ?? [:]
            where merged[key] == nil {
                merged[key] = value
            }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"],
                                body: try JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys]))
        }

        router.add("GET", "\(prefix)/modules/:module/*call", access: .rights([.ghidraUse])) { request in
            let module = try digest(request.parameters["module"])
            let call = request.parameters["call"] ?? ""
            guard reads.contains(where: { $0.hasSuffix("/") ? call.hasPrefix($0) && call.count > $0.count : call == $0 }) else {
                throw HTTPError(.notFound, "\(call) is not a read of the bridge")
            }
            // A match kept as a file writes on the server: a token that may write.
            if call == "similar/match", let principal = request.principal,
               URLComponents(string: "x" + query(request))?.queryItems?.contains(where: { $0.name == "pairs_file" }) == true {
                try principal.require(.casWrite)
            }
            let data = try await answer {
                await host.throughRegistry(try await host.read(module, "/v1/\(call)" + query(request),
                                                               holder: holder(request)),
                                           module: module, call: call)
            }
            if call == "unpublished" { return HTTPResponse(.ok, headers: ["content-type": "application/json"],
                                                           body: hidingPaths(inPublishOf: data)) }
            // `ghidra_create` by `module` reads this one: it says the RAM too.
            return HTTPResponse(.ok, headers: ["content-type": "application/json"],
                                body: call == "hello" ? await host.withECRAM(data, of: module) : data)
        }

        router.add("POST", "\(prefix)/modules/:module/write/*call", access: .rights([.ghidraUse])) { request in
            let module = try digest(request.parameters["module"])
            let call = request.parameters["call"] ?? ""
            guard writes.contains(call) else { throw HTTPError(.notFound, "\(call) is not a write of the bridge") }
            let data = try await answer(request) {
                try await host.write(module, "/v1/\(call)", body: request.body, holder: holder(request))
            }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }

        router.add("POST", "\(prefix)/modules/:module/preview/*call", access: .rights([.ghidraUse])) { request in
            let module = try digest(request.parameters["module"])
            let call = request.parameters["call"] ?? ""
            guard call == "preview/equate" else { throw HTTPError(.notFound, "\(call) is not a preview of the bridge") }
            let data = try await answer(request) {
                try await host.preview(module, "/v1/\(call)", body: request.body, holder: holder(request))
            }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }

        // A module's name set again: an administrator's, for a module created
        // under a wrong one.
        router.add("POST", "\(prefix)/modules/:module/name", maxBodyBytes: 4096, access: .rights([.admin])) { request in
            struct Naming: Decodable { let name: String }
            let module = try digest(request.parameters["module"])
            let naming = try request.json(Naming.self)
            let was = try await answer { try await host.renameModule(module, to: naming.name) }
            let body = try JSONSerialization.data(withJSONObject: ["module": module.hex, "name": naming.name
                .trimmingCharacters(in: .whitespacesAndNewlines), "was": was], options: [.sortedKeys])
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: body)
        }
        router.add("POST", "\(prefix)/modules/:module/publish", access: .rights([.ghidraUse, .casWrite])) { request in
            let module = try digest(request.parameters["module"])
            // A shared type or a registry entry is replaced by an agreed
            // proposal alone, which the publish applies; a publish carries no
            // replacement of its own.
            let options = GhidraHost.PublishOptions(entryReasons: Self.entryReasons(request))
            // `dry_run`: what the publish would store, exported and answered —
            // nothing is written, so the store's right is not needed for it.
            if let dryRun = request.query["dry_run"], dryRun != "0", !dryRun.isEmpty {
                let data = try await answer {
                    try await asked(by: request) {
                        try await host.previewForClient(module, entryReasons: options.entryReasons, holder: holder(request))
                    }
                }
                return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
            }
            let data = try await answer {
                try await asked(by: request) {
                    try await host.publishForClient(module, by: by(request), options: options, holder: holder(request),
                                                    stored: published)
                }
            }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }

        router.add("POST", "\(prefix)/modules/:module/release", access: .rights([.ghidraUse, .casWrite])) { request in
            let module = try digest(request.parameters["module"])
            let discard = request.query["discard"] == "1"
            let data = try await answer {
                try await asked(by: request) {
                    try await host.releaseForClient(module, by: by(request), holder: holder(request), discard: discard,
                                                    stored: published)
                }
            }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }

        // The module against the library registry: read, applied under the
        // host's lease like any write, an entry declined or read.
        router.add("POST", "\(prefix)/modules/:module/library", access: .rights([.ghidraUse])) { request in
            let module = try digest(request.parameters["module"])
            let asked: GhidraHost.LibraryRequest
            do {
                asked = try JSONDecoder().decode(GhidraHost.LibraryRequest.self, from: request.body)
            } catch {
                throw HTTPError(.badRequest, "the body is {\"action\": \"status\" | \"apply\" | \"decline\" | \"entry\", …}")
            }
            // A citation only adds; a change of the registry itself is a
            // proposal's, applied once agreed.
            let data = try await answer(request) { try await host.library(module, asked, holder: holder(request)) }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }

        router.add("POST", "\(prefix)/modules/:module/stop", access: .rights([.ghidraUse])) { request in
            let module = try digest(request.parameters["module"])
            // Another's module is not stopped under it: its calls would fail
            // while the program closes. An administrator may.
            if let held = await host.workLease(module), held.holder != holder(request),
               request.principal?.rights.contains(.admin) != true {
                throw HTTPError(.conflict, "the module is in work by \(held.holder) since \(held.since): only its "
                    + "holder or an administrator stops its Ghidra")
            }
            return .json(["stopped": await host.stop(module)])
        }

        // Where each module's stored analysis names a type: a read of the store
        // across modules, so it belongs to no one module and needs no owner.
        router.add("GET", "\(prefix)/type-uses", access: .rights([.ghidraUse])) { request in
            guard let name = request.query["name"], !name.isEmpty else {
                throw HTTPError(.badRequest, "name the type: ?name=")
            }
            let limit = request.query["limit"].flatMap(Int.init) ?? 200
            let data = try await answer { try await asked(by: request) { try await host.typeUses(name: name, limit: limit) } }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }

        // The kept project let go: the owner stopped, the folder and the
        // store's copy of the project moved to the Trash. The revisions, their
        // artifacts and the shared review types stay.
        // `cas.write` too: the store's kept copy of the project goes with it.
        router.add("DELETE", "\(prefix)/modules/:module", access: .rights([.ghidraUse, .casWrite])) { request in
            let module = try digest(request.parameters["module"])
            let forgotten = try await answer { try await host.forget(module, by: forgetCaller(request)) }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: forgotten.answer.encoded())
        }

        // The module taken into work by the token's holder (stage 2.4): only
        // it writes and publishes until it gives the module back — `release`
        // — or an administrator closes the lease.
        router.add("POST", "\(prefix)/modules/:module/lease", access: .rights([.ghidraUse])) { request in
            let module = try digest(request.parameters["module"])
            return HTTPResponse(.ok, headers: ["content-type": "application/json"],
                                body: try await answer { try await host.takeForClient(module, holder: holder(request)) })
        }

        // The UEFI pass's typing again over the reviewed modules, run once by
        // an administrator (the person's decision of 2026-11-22): each module
        // taken, typed where it has no type, published, given back. `modules`
        // limits it; the GET reads the table so far.
        router.add("POST", "\(prefix)/retype", maxBodyBytes: 64 << 10, access: .rights([.admin])) { request in
            struct Start: Decodable { var modules: [String]? }
            let start = request.body.isEmpty ? Start() : try request.json(Start.self)
            let modules = try start.modules?.map { try digest($0) }
            let by = request.principal?.name ?? "an administrator"
            try await answer { try await host.startRetype(modules, by: "retype run by \(by)") }
            return .json(await host.retypeProgress())
        }
        router.add("GET", "\(prefix)/retype", access: .rights([.admin])) { _ in
            .json(await host.retypeProgress())
        }

        // Modules published again so their C is what this server prints, with
        // nothing else of them changed (`Design/TOOL_CONTRACTS.md` §8.5): any
        // set an administrator names, by `modules` or by the `document` they
        // were made from, as each module recorded its name. The GET reads the
        // table so far; `stop` ends the job after the module in hand.
        router.add("POST", "\(prefix)/republish", maxBodyBytes: 1 << 20, access: .rights([.admin])) { request in
            struct Start: Decodable { var modules: [String]?; var firmware: String?; var document: String? }
            let start = try request.json(Start.self)
            guard start.document == nil else {
                throw HTTPError(.badRequest, "the republish job takes `firmware` (a catalogue firmware's id), not `document`")
            }
            var modules = try (start.modules ?? []).map { try digest($0) }
            // By firmware (CATALOG C10): every module linked under it, each
            // once; an `ec` or `other` firmware is never republished (§8.5).
            if let firmware = start.firmware {
                modules += try await answer { try await host.republishModules(firmware: firmware) }
            }
            var seen = Set<SHA256Digest>()
            modules = modules.filter { seen.insert($0).inserted }
            let by = request.principal?.name ?? "an administrator"
            try await answer { try await host.startRepublish(modules, by: "republish run by \(by)") }
            return .json(await host.republishProgress())
        }
        // The catalogue (TOOL_CONTRACTS §20, §20.1): every account reads it;
        // naming a module's firmware is a review account's.
        router.add("POST", "\(prefix)/catalog", maxBodyBytes: 1 << 16, access: .rights([.casRead])) { request in
            let data = try await answer { try await host.catalog(request.body) }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }
        router.add("POST", "\(prefix)/catalog/composition", maxBodyBytes: 8 << 20, access: .rights([.ghidraUse])) { request in
            let data = try await answer { try await host.recordComposition(request.body) }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }
        router.add("POST", "\(prefix)/catalog/link", maxBodyBytes: 1 << 16, access: .rights([.ghidraUse])) { request in
            let data = try await answer {
                try await GhidraHost.$caller.withValue(request.principal?.name) {
                    try await host.catalogLink(request.body)
                }
            }
            return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
        }

        router.add("GET", "\(prefix)/republish", access: .rights([.admin])) { _ in
            .json(await host.republishProgress())
        }
        router.add("POST", "\(prefix)/republish/stop", access: .rights([.admin])) { _ in
            await host.stopRepublish()
            return .json(await host.republishProgress())
        }

        // Every module in work, and the leases closed and not yet taken again.
        router.add("GET", "\(prefix)/leases", access: .rights([.ghidraUse])) { _ in
            .json(await host.leaseRows())
        }

        // An administrator's close: the holder's unpublished changes go with
        // the working project, and the holder is told at its next call.
        router.add("DELETE", "\(prefix)/leases/:module", access: .rights([.admin])) { request in
            let module = try digest(request.parameters["module"])
            let by = request.principal?.name ?? "an administrator"
            return .json(try await answer { try await host.closeLease(module, by: by) })
        }

        // Answers when the token's lease of the module ends, or after
        // `seconds` (at most 300): a client holding a module keeps one open
        // and hears at once that an administrator closed it.
        router.add("GET", "\(prefix)/leases/:module/wait", access: .rights([.ghidraUse])) { request in
            let module = try digest(request.parameters["module"])
            let seconds = min(300, max(1, request.query["seconds"].flatMap(Int.init) ?? 60))
            return .json(await host.waitForLeaseEnd(module, holder: holder(request), seconds: seconds))
        }
        return router
    }

    /// What a publish carries for the registry: the reasons this review adds
    /// to each entry it moves (`{"entry_reasons": {"<id>": "…"}}`), kept in
    /// the entry's history. An addition, never a replacement.
    static func entryReasons(_ request: HTTPRequest) -> [String: String] {
        let asked = request.body.isEmpty ? nil : try? JSONDecoder().decode(PublishBody.self, from: request.body)
        return asked?.entryReasons ?? [:]
    }

    /// A publish's body: the reasons for the entries it adds to.
    struct PublishBody: Decodable {
        var entryReasons: [String: String]?

        private enum CodingKeys: String, CodingKey {
            case entryReasons = "entry_reasons"
        }
    }

    struct Opened: Codable {
        var module: String
        var name: String
        var kind: String
        var phase: String?
        var reviewed: Bool
        var published: ProjectState.Published?
    }

    nonisolated(unsafe) static var projectsRoot = ServerPaths.projects
    nonisolated(unsafe) static var storeRoot = ServerPaths.store

    static func hidingPaths(_ text: String) -> String {
        text.replacingOccurrences(of: projectsRoot.path, with: "<projects>")
            .replacingOccurrences(of: storeRoot.path, with: "<store>")
            .replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    /// `ghidra_unpublished`'s `publish`, which gives a refusal's words inside an
    /// answer: the server's folders are hidden in it as in the refusal itself.
    static func hidingPaths(inPublishOf data: Data) -> Data {
        func hidden(_ value: Any) -> Any {
            switch value {
            case let text as String: hidingPaths(text)
            case let list as [Any]: list.map(hidden)
            case let object as [String: Any]: object.mapValues(hidden)
            default: value
            }
        }
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let publish = object["publish"] else { return data }
        object["publish"] = hidden(publish)
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? data
    }

    /// Who may report a problem with a tool: an account at `analyse` and above,
    /// and a token of nobody's with `ghidra.use` (`Design/SERVER_ACCOUNTS.md` §8).
    /// The public entrance's own route calls these two with `outside`.
    static func report(_ request: HTTPRequest, to host: GhidraHost,
                       limit: IssueBook.OpenLimit? = nil, outside: Bool = false) async throws -> HTTPResponse {
        try mayReport(request)
        let report = try request.json(IssueBook.Report.self)
        let data = try await answer { try await host.reportIssue(report, by: holder(request), limit: limit, outside: outside) }
        return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
    }

    static func confirm(_ request: HTTPRequest, to host: GhidraHost, outside: Bool = false) async throws -> HTTPResponse {
        try mayReport(request)
        let confirmation = try request.json(IssueBook.Confirmation.self)
        let data = try await answer {
            try await host.confirmIssue(request.parameters["id"] ?? "", works: confirmation.works,
                                        note: confirmation.note, by: holder(request), outside: outside)
        }
        return HTTPResponse(.ok, headers: ["content-type": "application/json"], body: data)
    }

    static func mayReport(_ request: HTTPRequest) throws {
        guard let principal = request.principal else { throw HTTPError(.unauthorized, "a token is needed") }
        if principal.account != nil, principal.mayAnalyse { return }
        try principal.require(.ghidraUse)
    }

    /// Who a request holds a module as: its token's name.
    static func holder(_ request: HTTPRequest) -> String {
        request.principal.map { Console.holder(token: $0.name) } ?? "an HTTP client"
    }

    /// Who a request lets a project go as: the token's own right decides
    /// (`Design/TOOL_CONTRACTS.md` §2.1), not its account's role.
    static func forgetCaller(_ request: HTTPRequest) -> GhidraHost.ForgetCaller {
        let holder = holder(request)
        return .init(holder: holder, name: request.principal?.login.map { "\($0) (\(holder))" } ?? holder,
                     administers: request.principal?.rights.contains(.admin) == true)
    }

    /// Who a request publishes as, by its token alone (`Design/TOOL_CONTRACTS.md` P17).
    static func publisher(_ request: HTTPRequest) -> RevisionPublisher? {
        request.principal.map { .agent(of: $0.login, token: $0.name) }
    }

    static func by(_ request: HTTPRequest) throws -> String {
        let by = request.query["by"] ?? "agent"
        guard by == "agent" || by == "person" else { throw HTTPError(.badRequest, "by is agent or person") }
        return by
    }

    static func digest(_ text: String?) throws -> SHA256Digest {
        guard let text, let digest = SHA256Digest(hex: text) else {
            throw HTTPError(.badRequest, "\(text ?? "nothing") is not a module's SHA-256")
        }
        return digest
    }

    static func query(_ request: HTTPRequest) -> String {
        guard !request.query.isEmpty else { return "" }
        return "?" + FormQuery.encode(request.query)
    }

    /// A publish of this request: published by its token's account, and its
    /// answer kept when its client has gone (TOOL_CONTRACTS §8.6, §8.7).
    static func asked<T>(by request: HTTPRequest, _ body: () async throws -> T) async rethrows -> T {
        let client = request.client
        return try await GhidraHost.$publisher.withValue(publisher(request)) {
            try await GhidraHost.$callerGone.withValue(client.map { client in { client.isGone() } }) { try await body() }
        }
    }

    /// The host's refusal as the status a client acts on. The server's own
    /// folders are not named to a client: the full words are in the server's
    /// log, and the answer says `<projects>` and `~` instead.
    /// With its request, a call that waits for a place ends when its client has gone.
    static func answer<T>(_ request: HTTPRequest? = nil, _ body: () async throws -> T) async throws -> T {
        do {
            let client = request?.client
            return try await GhidraHost.$patience.withValue(CallPatience()) {
                guard let client else { return try await body() }
                return try await GhidraHost.$callerGone.withValue({ client.isGone() }) { try await body() }
            }
        } catch let error as GhidraHostError {
            let message = hidingPaths(error.message)
            switch error.kind {
            case .refused:
                throw HTTPError(HTTPStatus(error.status == 0 ? 400 : error.status, "Refused"), message,
                                code: error.code)
            case .project:
                throw HTTPError(error.status == 404 ? .notFound : .unprocessable, message)
            case .install, .owner:
                throw HTTPError(.unavailable, message)
            }
        } catch let error as CodeAnalysisError {
            if case .storeUnreadable = error {
                throw HTTPError(.internalError, hidingPaths(error.description), code: "store_unreadable")
            }
            throw HTTPError(.conflict, error.description)
        }
    }
}
