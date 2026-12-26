import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// A replacement of a shared type agreed by agents: the module's holder
/// proposes, two other agents agree, and the module's next publish replaces
/// the shared type — not when the module's definition moved since — and the
/// module that wrote the shared copy is told on its ticket.
final class GhidraHostTypeProposalTests: XCTestCase {
    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testAnAgreedProposalIsAppliedByTheModulesNextPublish() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count >= 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set to two modules")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostTypeProposalTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let holder = "GhidraHostTypeProposalTests"
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: holder,
                                                   books: try ReviewBooks(in: directory)),
                              writer: store)
        let first = try Data(contentsOf: URL(fileURLWithPath: String(paths[0])))
        let second = try Data(contentsOf: URL(fileURLWithPath: String(paths[1])))
        let writer = SHA256Digest(data: first), proposer = SHA256Digest(data: second)
        _ = try await host.createCached(module: first, name: "Writer")
        _ = try await host.createCached(module: second, name: "Proposer")
        defer { Task { await host.stop(writer); await host.stop(proposer) } }
        func define(_ module: SHA256Digest, _ c: String) async throws {
            try await host.take(module)
            _ = try await host.write(module, "/v1/type", body: try JSONSerialization.data(withJSONObject: ["c": c, "library": "amd"]))
        }
        func call(_ request: TypeProposalBook.Request) async throws -> [String: Any] {
            try json(await host.typeProposalCall(request, holder: holder))
        }

        try await define(writer, "typedef struct _VOTE_PPI { unsigned int Size; void *Run; } VOTE_PPI;")
        _ = try await host.publish(writer, by: "agent")
        let proposed = "typedef struct _VOTE_PPI { unsigned int Size; unsigned int Flags; void *Run; } VOTE_PPI;"
        try await define(proposer, proposed)
        do {
            _ = try await host.publish(proposer, by: "agent")
            XCTFail("a replacement is refused")
        } catch let error as GhidraHostError {
            XCTAssertTrue("\(error)".contains("ghidra_type_propose"), "\(error)")
        }

        let proposal = try await call(.init(action: .propose, agent: "Reviewer", module: proposer.hex,
                                            reason: "Run is called through +0x08"))
        var id = try XCTUnwrap(proposal["id"] as? String)
        XCTAssertEqual(Set(proposal["names"] as? [String] ?? []), ["VOTE_PPI", "_VOTE_PPI"], "\(proposal)")
        XCTAssertTrue(((proposal["module_c"] as? [String: String])?["VOTE_PPI"] ?? "").contains("Flags"), "\(proposal)")
        XCTAssertFalse(((proposal["shared_c"] as? [String: String])?["VOTE_PPI"] ?? "").contains("Flags"), "\(proposal)")
        _ = try await call(.init(action: .vote, agent: "Verifier", id: id, choice: .agree))
        let agreed = try await call(.init(action: .vote, agent: "Review Manager", id: id, choice: .agree))
        XCTAssertEqual(agreed["state"] as? String, "agreed")

        // The module's definition moved after the vote: not what was agreed. The
        // refused publish closes the proposal, and says so.
        try await define(proposer, "typedef struct _VOTE_PPI { unsigned int Size; unsigned int Mode; void *Run; } VOTE_PPI;")
        do {
            _ = try await host.publish(proposer, by: "agent")
            XCTFail("a definition other than the agreed one is refused")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 409, "\(error)")
            XCTAssertTrue("\(error)".contains("proposal \(id) was not applied and is closed: the module no longer has"), "\(error)")
        }
        let closed = try await call(.init(action: .read, id: id))
        XCTAssertEqual(closed["state"] as? String, "rejected", "\(closed)")

        try await define(proposer, proposed)
        let anew = try await call(.init(action: .propose, agent: "Reviewer", module: proposer.hex,
                                        reason: "Run is called through +0x08"))
        id = try XCTUnwrap(anew["id"] as? String, "\(anew)")
        _ = try await call(.init(action: .vote, agent: "Verifier", id: id, choice: .agree))
        _ = try await call(.init(action: .vote, agent: "Review Manager", id: id, choice: .agree))
        // The dry run decides as the publish does: the agreed proposal, not a refusal.
        let preview = try json(await host.preview(proposer))
        XCTAssertEqual(preview["types_agreed"] as? [String], [id], "\(preview)")
        XCTAssertNil(preview["types_refused"], "\(preview)")
        let published = try await host.publish(proposer, by: "agent")
        XCTAssertTrue(published.typeConflictsTaken.contains("VOTE_PPI"), "\(published.typeConflictsTaken)")
        let shared = try json(await host.read(writer, "/v1/type?name=VOTE_PPI"))["shared"] as? [String: Any]
        XCTAssertTrue((shared?["c"] as? String ?? "").contains("Flags"), "\(String(describing: shared))")
        let applied = try await call(.init(action: .read, id: id))
        XCTAssertEqual(applied["state"] as? String, "applied")
        XCTAssertNotNil((applied["applied"] as? [String: Any])?["version"], "\(applied)")

        // The module that wrote the shared copy reads it on its ticket.
        var remark: TicketBook.Remark?
        for _ in 0..<60 {
            remark = await host.tickets?.ticket(writer.hex)?.remarks.first
            if remark != nil { break }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        let told = try XCTUnwrap(remark, "the writer's ticket has no remark")
        XCTAssertTrue(told.text.contains("VOTE_PPI") && told.text.contains(id), told.text)
        XCTAssertTrue(told.text.contains("take_shared"), "the remark names how to take the new definition: \(told.text)")
        let own = await host.tickets?.ticket(proposer.hex)?.remarks.first
        XCTAssertNil(own, "the proposer is not told of its own")
    }

    /// An agreed proposal and the author's own types in one publish: the
    /// proposal covers the names it lists, and a type the module itself wrote
    /// and no other holds is taken beside it, as it would be alone (issue
    /// df2e22df).
    func testAnAgreedProposalAndTheAuthorsOwnTypesGoTogether() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count >= 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set to two modules")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostMixedProposalTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let holder = "GhidraHostMixedProposalTests"
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: holder,
                                                   books: try ReviewBooks(in: directory)),
                              writer: store)
        let first = try Data(contentsOf: URL(fileURLWithPath: String(paths[0])))
        let second = try Data(contentsOf: URL(fileURLWithPath: String(paths[1])))
        let writer = SHA256Digest(data: first), proposer = SHA256Digest(data: second)
        _ = try await host.createCached(module: first, name: "Writer")
        _ = try await host.createCached(module: second, name: "Proposer")
        defer { Task { await host.stop(writer); await host.stop(proposer) } }
        func define(_ module: SHA256Digest, _ c: String) async throws {
            try await host.take(module)
            _ = try await host.write(module, "/v1/type", body: try JSONSerialization.data(withJSONObject: ["c": c, "library": "amd"]))
        }
        func call(_ request: TypeProposalBook.Request) async throws -> [String: Any] {
            try json(await host.typeProposalCall(request, holder: holder))
        }

        try await define(writer, "typedef struct _MIXED_PPI { unsigned int Size; void *Run; } MIXED_PPI;")
        _ = try await host.publish(writer, by: "agent")
        // The proposer's own type, in the shared archive as its own.
        try await define(proposer, "typedef struct _OWN_PPI { unsigned int Size; } OWN_PPI;")
        _ = try await host.publish(proposer, by: "agent")

        let proposed = "typedef struct _MIXED_PPI { unsigned int Size; unsigned int Flags; void *Run; } MIXED_PPI;"
        try await define(proposer, proposed)
        let proposal = try await call(.init(action: .propose, agent: "Reviewer", module: proposer.hex,
                                            reason: "Run is called through +0x08"))
        let id = try XCTUnwrap(proposal["id"] as? String)
        XCTAssertEqual(Set(proposal["names"] as? [String] ?? []), ["MIXED_PPI", "_MIXED_PPI"], "\(proposal)")
        _ = try await call(.init(action: .vote, agent: "Verifier", id: id, choice: .agree))
        let agreed = try await call(.init(action: .vote, agent: "Review Manager", id: id, choice: .agree))
        XCTAssertEqual(agreed["state"] as? String, "agreed")

        // After the vote, the author corrects its own type too.
        try await define(proposer, "typedef struct _OWN_PPI { unsigned int Size; unsigned int Mode; } OWN_PPI;")
        let preview = try json(await host.preview(proposer))
        XCTAssertEqual(preview["types_agreed"] as? [String], [id], "\(preview)")
        XCTAssertNil(preview["types_refused"], "\(preview)")
        XCTAssertTrue((preview["types_taken_as_origin"] as? [String] ?? []).contains("OWN_PPI"), "\(preview)")
        let published = try await host.publish(proposer, by: "agent")
        XCTAssertTrue(published.typeConflictsTaken.contains("MIXED_PPI"), "\(published.typeConflictsTaken)")
        XCTAssertTrue(published.typesTakenAsOrigin.contains("OWN_PPI"), "\(published.typesTakenAsOrigin)")
        let shared = try json(await host.read(writer, "/v1/type?name=OWN_PPI"))["shared"] as? [String: Any]
        XCTAssertTrue((shared?["c"] as? String ?? "").contains("Mode"), "\(String(describing: shared))")
        let applied = try await call(.init(action: .read, id: id))
        XCTAssertEqual(applied["state"] as? String, "applied")
    }

    /// TOOL_CONTRACTS §16.1 L2: a module that took a type changes it by a
    /// proposal with the type's C; once agreed, its next publish applies it.
    /// The proposal names the typedef alone, and the publish reads the
    /// structure's tag with it (issue 070f6c79); the archive's writer is the
    /// proposal's origin.
    /// TOOL_CONTRACTS §16.1 L2: an EC module proposes its own type that
    /// differs from the archive's chip type; agreed, its next publish puts the
    /// text into the archive and the module holds the type again.
    func testAnECModulesAgreedProposalOfItsOwnTypeReachesTheArchive() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_EC_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_EC_MODULE names no module")
        }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostECProposalTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let holder = "GhidraHostECProposalTests"
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: holder, books: try ReviewBooks(in: directory)),
                              writer: store)
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let board = GhidraHost.moduleDigest(of: image)
        _ = try await host.createCached(module: image, name: "Board", source: .init(document: "dump", node: "0"))
        defer { Task { await host.stop(board) } }
        func call(_ request: TypeProposalBook.Request) async throws -> [String: Any] {
            try json(await host.typeProposalCall(request, holder: holder))
        }
        try await host.take(board)
        _ = try await host.write(board, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef enum _ECP_CHIP_CMD { EcpRead = 0x80 } ECP_CHIP_CMD;", "library": "ite"]))
        for c in ["typedef struct _ECP_PART { int A; } ECP_PART;", "typedef struct _ECP_HOLD { ECP_PART Part; } ECP_HOLD;",
                  "typedef struct _ECP_ALONE { int A; } ECP_ALONE;"] {
            _ = try await host.write(board, "/v1/type", body: try JSONSerialization.data(withJSONObject: ["c": c, "library": "ite"]))
        }
        _ = try await host.publish(board, by: "agent")
        // The archive's version is another module's, as when another board wrote it.
        let project = await host.project(board)
        let bits = GhidraHost.typeGroup(try project.state())
        let current = try XCTUnwrap(try store.typeArchive(bits: bits)?.current)
        let sidecar = try await store.readObject(try XCTUnwrap(current.files["origin.json"]))
        var origins = try XCTUnwrap(JSONSerialization.jsonObject(with: sidecar) as? [String: Any])
        let other = String(repeating: "c", count: 64)
        for name in ["ECP_CHIP_CMD", "ECP_PART", "ECP_HOLD", "ECP_ALONE"].flatMap({ [$0, "_" + $0] }) where origins[name] != nil {
            origins[name] = ["module": other, "at": "2026-12-21T00:00:00Z", "library": "ite"]
        }
        var files = current.files
        files["origin.json"] = try await store.writeObject(try JSONSerialization.data(withJSONObject: origins))
        _ = try await store.writeTypeArchive(bits: bits, version: TypeArchiveVersion(
            version: current.version + 1, files: files, at: "2026-12-21T00:00:00Z", by: nil, module: board, rev: nil, reason: nil))
        await host.stop(board)
        try await host.take(board)
        // The module's own type now differs from the archive's (L5): not refused.
        _ = try await host.write(board, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef enum _ECP_CHIP_CMD { EcpRead = 0x80, EcpWrite = 0x81 } ECP_CHIP_CMD;"]))

        var request = TypeProposalBook.Request(action: .propose, agent: "Reviewer", module: board.hex,
                                               reason: "the chip takes 0x81 as the write command")
        request.c = "typedef enum _ECP_CHIP_CMD { EcpRead = 0x80, EcpWrite = 0x81 } ECP_CHIP_CMD;"
        let proposal = try await call(request)
        let id = try XCTUnwrap(proposal["id"] as? String, "\(proposal)")
        _ = try await call(.init(action: .vote, agent: "Verifier", id: id, choice: .agree))
        let agreed = try await call(.init(action: .vote, agent: "EC Manager", id: id, choice: .agree))
        XCTAssertEqual(agreed["state"] as? String, "agreed", "\(agreed)")

        _ = try await host.publish(board, by: "agent")
        let after = try json(await host.read(board, "/v1/type?name=ECP_CHIP_CMD"))
        let shared = after["shared"] as? [String: Any]
        XCTAssertTrue((shared?["c"] as? String ?? "").contains("EcpWrite"), "the archive took it: \(after)")
        let applied = try await call(.init(action: .read, id: id))
        XCTAssertEqual(applied["state"] as? String, "applied", "\(applied)")
        // Nothing is written after a publish: the program's copy is the
        // archive's, and the next publish's refresh takes it again.
        let unpublished = await host.holdsUnpublishedWrites(board)
        XCTAssertFalse(unpublished, "the apply wrote nothing the store has not got")
        _ = try await host.publish(board, by: "agent")
        let next = try json(await host.read(board, "/v1/type?name=ECP_CHIP_CMD"))
        XCTAssertEqual(next["held"] as? Bool, true, "the module holds it again: \(next)")

        // One proposal, two types: ECP_HOLD is made of a type this module holds
        // otherwise and stays its own, so ECP_ALONE does not go in either.
        _ = try await host.write(board, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef struct _ECP_PART { int A; int Ours; } ECP_PART;"]))
        var both = TypeProposalBook.Request(action: .propose, agent: "Reviewer", module: board.hex, reason: "both have a second field")
        both.c = "typedef struct _ECP_HOLD { ECP_PART Part; int Second; } ECP_HOLD; typedef struct _ECP_ALONE { int A; int Second; } ECP_ALONE;"
        both.descriptions = ["ECP_ALONE": "What stands alone."]
        let filed = try await call(both)
        let pair = try XCTUnwrap(filed["id"] as? String, "\(filed)")
        _ = try await call(.init(action: .vote, agent: "Verifier", id: pair, choice: .agree))
        _ = try await call(.init(action: .vote, agent: "EC Manager", id: pair, choice: .agree))
        let publication = try await host.publish(board, by: "agent")
        XCTAssertTrue("\(publication.warnings)".contains("ECP_HOLD is made of a type"), "\(publication.warnings)")
        let alone = try json(await host.read(board, "/v1/type?name=ECP_ALONE"))["shared"] as? [String: Any]
        XCTAssertFalse((alone?["c"] as? String ?? "Second").contains("Second"), "neither went in: \(String(describing: alone))")
        XCTAssertNil(alone?["description"], "nor its description")
        let waiting = try await call(.init(action: .read, id: pair))
        XCTAssertEqual(waiting["state"] as? String, "agreed", "\(waiting)")
    }

    /// TOOL_CONTRACTS §16.1 L7 through the server: the module's board is the
    /// catalogue's, told to a running owner when it changes. Real Ghidra: what
    /// is tried is the way from the catalogue to the owner and back.
    func testAModulesBoardIsReadFromTheCatalogueAtEachCall() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_EC_MODULE"], !path.isEmpty else {
            throw XCTSkip("GHIDRA_EC_MODULE names no module")
        }
        guard (try? GhidraInstall.find()) != nil else { throw XCTSkip("no Ghidra on this machine") }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostBoardTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: "GhidraHostBoardTests", books: try ReviewBooks(in: directory)),
                              writer: try ContentStore(root: directory.appendingPathComponent("store")))
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let module = GhidraHost.moduleDigest(of: image)
        _ = try await host.createCached(module: image, name: "Board", source: .init(document: "dump", node: "0"))
        defer { Task { await host.stop(module) } }
        func type(_ body: [String: Any]) async throws {
            _ = try await host.write(module, "/v1/type", body: try JSONSerialization.data(withJSONObject: body))
        }
        try await host.take(module)
        try await type(["c": "typedef struct _BRD_NET { int A; } BRD_NET;", "library": "board:NM-D562"])
        try await type(["c": "typedef struct _BRD_CHIP { BRD_NET *Net; } BRD_CHIP;", "library": "ite"])
        let first = try await host.publish(module, by: "agent")
        XCTAssertEqual(first.warnings.filter { $0.code == .boardMember }.count, 1, "\(first.warnings)")

        // No board is known: the type's name is another board's, whoever wrote it.
        try await type(["c": "typedef struct _BRD_NET { int A; int B; } BRD_NET;"])
        let second = try await host.publish(module, by: "agent")
        XCTAssertTrue(second.typeConflicts.contains("BRD_NET"), "\(second.typeConflicts)")
        XCTAssertTrue(second.typeConflictOrigins["BRD_NET"]?.hasPrefix("other_board NM-D562") == true, "\(second.typeConflictOrigins)")

        _ = await host.recordCatalogSource(module: module, isEC: true, origin: CatalogOrigin(dump: SHA256Digest(data: image)))
        _ = try await host.catalogLink(try GhidraHost.catalogLinkRequest(try JSONSerialization.data(withJSONObject: [
            "module": module.hex, "device": ["board": "nm-d562"], "word": "person", "quote": "the board is NM-D562"])))
        let third = try await host.publish(module, by: "agent")
        XCTAssertFalse(third.typeConflicts.contains("BRD_NET"), "\(third.typeConflictOrigins)")
        let shared = try json(await host.read(module, "/v1/type?name=BRD_NET"))["shared"] as? [String: Any]
        XCTAssertTrue((shared?["c"] as? String ?? "").contains("B;"), "the board's own image writes it: \(String(describing: shared))")
    }

    /// TOOL_CONTRACTS §16.1 L2: a module whose review keeps as its own an
    /// earlier version of the archive's type holds it, so the writer's way
    /// is closed while it waits for its next publish to bring the newer one
    /// (PeiCore 95bbc806's PEI_CORE_INSTANCE, 2026-12-21).
    func testAReviewKeepingAnEarlierVersionClosesTheWritersWay() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              !paths.isEmpty else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostEarlierVersionTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let holder = "GhidraHostEarlierVersionTests"
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: holder, books: try ReviewBooks(in: directory)),
                              writer: store)
        let image = try Data(contentsOf: URL(fileURLWithPath: String(paths[0])))
        let writer = SHA256Digest(data: image)
        _ = try await host.createCached(module: image, name: "Writer")
        defer { Task { await host.stop(writer) } }
        try await host.take(writer)
        _ = try await host.write(writer, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef struct _EARLY_RECORD { unsigned int Size; } EARLY_RECORD;", "library": "amd"]))
        _ = try await host.publish(writer, by: "agent")
        let earlier = try json(await host.read(writer, "/v1/type?name=EARLY_RECORD"))
        let earlierText = try XCTUnwrap((earlier["shared"] as? [String: Any])?["c"] as? String, "\(earlier)")
        // The writer's way: alone, its change goes into the archive as the next version.
        _ = try await host.write(writer, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef struct _EARLY_RECORD { unsigned int Size; unsigned int Flags; } EARLY_RECORD;"]))
        _ = try await host.publish(writer, by: "agent")
        let current = try json(await host.read(writer, "/v1/type?name=EARLY_RECORD"))
        XCTAssertTrue(((current["shared"] as? [String: Any])?["c"] as? String ?? "").contains("Flags"), "\(current)")

        // A review published before L2 keeps the first version as its own.
        let analyses = try await store.newestAnalyses()
        let manifest = try XCTUnwrap(analyses.first { $0.module.sha256 == writer })
        let waiting = ModuleIdentity(sha256: SHA256Digest(data: Data("Waiting".utf8)), size: 7, name: "Waiting",
                                     language: manifest.module.language)
        let review = try store.putObject(try JSONSerialization.data(withJSONObject: [
            "schema": 1, "functions": [:], "comments": [], "data": [:],
            "types": [["name": "EARLY_RECORD", "c": earlierText]]]))
        _ = try store.putAnalysis(module: waiting, recipe: manifest.recipe,
                                  artifact: try JSONSerialization.data(withJSONObject: ["functions": [], "types": []]),
                                  reading: AnalysisReading(rev: 1, review: review))
        let project = await host.project(writer)
        let bits = GhidraHost.typeGroup(try project.state())
        let blocking = try await host.writersWayBlocking(["EARLY_RECORD"], module: writer, bits: bits)
        XCTAssertEqual(blocking["EARLY_RECORD"], ["Waiting"], "\(blocking)")
    }

    func testAnAgreedChangeOfATakenTypeIsAppliedByTheModulesNextPublish() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count >= 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set to two modules")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostTakenProposalTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let holder = "GhidraHostTakenProposalTests"
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: holder,
                                                   books: try ReviewBooks(in: directory)),
                              writer: store)
        let first = try Data(contentsOf: URL(fileURLWithPath: String(paths[0])))
        let second = try Data(contentsOf: URL(fileURLWithPath: String(paths[1])))
        let writer = SHA256Digest(data: first), taker = SHA256Digest(data: second)
        _ = try await host.createCached(module: first, name: "Writer")
        _ = try await host.createCached(module: second, name: "Taker")
        defer { Task { await host.stop(writer); await host.stop(taker) } }
        func call(_ request: TypeProposalBook.Request) async throws -> [String: Any] {
            try json(await host.typeProposalCall(request, holder: holder))
        }

        try await host.take(writer)
        _ = try await host.write(writer, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef struct _TAKEN_PPI { unsigned int Size; void *Run; } TAKEN_PPI;", "library": "amd"]))
        _ = try await host.publish(writer, by: "agent")
        try await host.take(taker)
        _ = try await host.write(taker, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "name": "TAKEN_PPI", "take_shared": true]))

        var request = TypeProposalBook.Request(action: .propose, agent: "Reviewer", module: taker.hex,
                                               reason: "Flags is read at +0x04")
        request.c = "typedef struct _TAKEN_PPI { unsigned int Size; unsigned int Flags; void *Run; } TAKEN_PPI;"
        request.description = "The PPI the taker reads Flags of, at +0x04."
        let proposal = try await call(request)
        let id = try XCTUnwrap(proposal["id"] as? String, "\(proposal)")
        XCTAssertEqual(proposal["names"] as? [String], ["TAKEN_PPI"], "\(proposal)")
        XCTAssertEqual((proposal["origins"] as? [String: String])?["TAKEN_PPI"], writer.hex, "\(proposal)")
        _ = try await call(.init(action: .vote, agent: "Verifier", id: id, choice: .agree))
        let agreed = try await call(.init(action: .vote, agent: "Review Manager", id: id, choice: .agree))
        XCTAssertEqual(agreed["state"] as? String, "agreed")

        let dry = try json(await host.publishPreview(taker))
        XCTAssertEqual(dry["types_agreed"] as? [String], [id], "\(dry)")
        // The merge was over the program with the agreed text in it, and that text went again (M6).
        XCTAssertEqual(dry["before_type_steps"] as? Bool, true, "\(dry)")
        let foretold = try XCTUnwrap(dry["types_version"] as? Int, "\(dry)")
        let still = try json(await host.read(taker, "/v1/type?name=TAKEN_PPI"))["program"] as? [String: Any]
        XCTAssertFalse((still?["c"] as? String ?? "Flags").contains("Flags"), "\(String(describing: still))")
        let made = try await host.publish(taker, by: "agent")
        XCTAssertEqual(made.typesVersion, foretold)
        let shared = try json(await host.read(writer, "/v1/type?name=TAKEN_PPI"))["shared"] as? [String: Any]
        XCTAssertTrue((shared?["c"] as? String ?? "").contains("Flags"), "\(String(describing: shared))")
        XCTAssertEqual(shared?["description"] as? String, "The PPI the taker reads Flags of, at +0x04.",
                       "the agreed description goes with the text: \(String(describing: shared))")
        let applied = try await call(.init(action: .read, id: id))
        XCTAssertEqual(applied["state"] as? String, "applied", "\(applied)")

        // Descriptions of two types in one proposal, no C: the publish has
        // nothing else to do, and both reach the archive in one version.
        _ = try await host.write(writer, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef struct _SECOND_PPI { void *Stop; } SECOND_PPI;", "library": "amd"]))
        _ = try await host.publish(writer, by: "agent")
        _ = try await host.write(taker, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "name": "SECOND_PPI", "take_shared": true]))
        _ = try await host.publish(taker, by: "agent")
        var words = TypeProposalBook.Request(action: .propose, agent: "Reviewer", module: taker.hex, reason: "their callers")
        words.descriptions = ["TAKEN_PPI": "The PPI that runs.", "SECOND_PPI": "The PPI that stops."]
        let described = try await call(words)
        let wordsID = try XCTUnwrap(described["id"] as? String, "\(described)")
        XCTAssertEqual(described["description_only"] as? [String], ["SECOND_PPI", "TAKEN_PPI"], "\(described)")
        _ = try await call(.init(action: .vote, agent: "Verifier", id: wordsID, choice: .agree))
        _ = try await call(.init(action: .vote, agent: "Review Manager", id: wordsID, choice: .agree))
        _ = try await host.publish(taker, by: "agent")
        for (name, text) in words.descriptions ?? [:] {
            let now = try json(await host.read(writer, "/v1/type?name=\(name)"))["shared"] as? [String: Any]
            XCTAssertEqual(now?["description"] as? String, text, "\(String(describing: now))")
        }
        let done = try await call(.init(action: .read, id: wordsID))
        XCTAssertEqual(done["state"] as? String, "applied", "\(done)")

        // One type grows and the one it stands in is only described: the
        // holder's later field moves in the same publish, which is no change
        // of the archive by anybody else.
        _ = try await host.write(writer, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef struct _HOLDS_PPI { SECOND_PPI Inner; unsigned int Tail; } HOLDS_PPI;", "library": "amd"]))
        _ = try await host.publish(writer, by: "agent")
        _ = try await host.write(taker, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "name": "HOLDS_PPI", "take_shared": true]))
        _ = try await host.publish(taker, by: "agent")
        var grown = TypeProposalBook.Request(action: .propose, agent: "Reviewer", module: taker.hex, reason: "Start is read")
        grown.c = "typedef struct _SECOND_PPI { void *Stop; void *Start; } SECOND_PPI;"
        grown.descriptions = ["HOLDS_PPI": "The PPI and what follows it."]
        let growing = try await call(grown)
        let grownID = try XCTUnwrap(growing["id"] as? String, "\(growing)")
        _ = try await call(.init(action: .vote, agent: "Verifier", id: grownID, choice: .agree))
        _ = try await call(.init(action: .vote, agent: "Review Manager", id: grownID, choice: .agree))
        _ = try await host.publish(taker, by: "agent")
        let holds = try json(await host.read(writer, "/v1/type?name=HOLDS_PPI"))["shared"] as? [String: Any]
        XCTAssertEqual(holds?["description"] as? String, "The PPI and what follows it.", "\(String(describing: holds))")
        let inner = try json(await host.read(writer, "/v1/type?name=SECOND_PPI"))["shared"] as? [String: Any]
        XCTAssertTrue((inner?["c"] as? String ?? "").contains("Start"), "\(String(describing: inner))")
        let grew = try await call(.init(action: .read, id: grownID))
        XCTAssertEqual(grew["state"] as? String, "applied", "\(grew)")

        // The writer's description of a type is applied while the taker's copy
        // has the old one; the taker's change of its C does not bring that back.
        _ = try await host.publish(writer, by: "agent")
        func agree(_ request: TypeProposalBook.Request) async throws {
            let made = try await call(request)
            let id = try XCTUnwrap(made["id"] as? String, "\(made)")
            _ = try await call(.init(action: .vote, agent: "Verifier", id: id, choice: .agree))
            _ = try await call(.init(action: .vote, agent: "Review Manager", id: id, choice: .agree))
        }
        var newer = TypeProposalBook.Request(action: .propose, agent: "Reviewer", module: writer.hex, reason: "said better")
        newer.descriptions = ["TAKEN_PPI": "Said by the writer."]
        try await agree(newer)
        _ = try await host.publish(writer, by: "agent")
        var wider = TypeProposalBook.Request(action: .propose, agent: "Reviewer", module: taker.hex, reason: "Last is read")
        wider.c = "typedef struct _TAKEN_PPI { unsigned int Size; unsigned int Flags; void *Run; void *Last; } TAKEN_PPI;"
        try await agree(wider)
        _ = try await host.publish(taker, by: "agent")
        let both = try json(await host.read(writer, "/v1/type?name=TAKEN_PPI"))["shared"] as? [String: Any]
        XCTAssertTrue((both?["c"] as? String ?? "").contains("Last"), "\(String(describing: both))")
        XCTAssertEqual(both?["description"] as? String, "Said by the writer.", "\(String(describing: both))")

        // A function type is kept as it is printed, without `typedef`, and
        // applied from that (issue af9a5703).
        _ = try await host.write(writer, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef unsigned int SLOT_CALL(unsigned int Arg, void *Out);", "library": "amd"]))
        _ = try await host.publish(writer, by: "agent")
        _ = try await host.write(taker, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "name": "SLOT_CALL", "take_shared": true]))
        _ = try await host.publish(taker, by: "agent")
        var slot = TypeProposalBook.Request(action: .propose, agent: "Reviewer", module: taker.hex, reason: "four arguments")
        slot.c = "typedef unsigned int SLOT_CALL(void *This, unsigned short TokenId, unsigned int *Size, void *Out);"
        let slotted = try await call(slot)
        let slotID = try XCTUnwrap(slotted["id"] as? String, "\(slotted)")
        _ = try await call(.init(action: .vote, agent: "Verifier", id: slotID, choice: .agree))
        _ = try await call(.init(action: .vote, agent: "Review Manager", id: slotID, choice: .agree))
        let before = try json(await host.publishPreview(taker))
        XCTAssertEqual(before["types_agreed"] as? [String], [slotID], "\(before)")
        // Beside it a type of the taker's own that differs from the archive's
        // and nobody agreed to: the publish would be refused, and applies nothing.
        _ = try await host.write(writer, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef struct _APART_PPI { unsigned int Size; } APART_PPI;", "library": "amd"]))
        _ = try await host.write(taker, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef struct _APART_PPI { void *Own; void *Two; } APART_PPI;", "library": "amd"]))
        _ = try await host.publish(writer, by: "agent")
        let refused = try json(await host.publishPreview(taker))
        XCTAssertNotNil(refused["types_refused"], "\(refused)")
        XCTAssertNil(refused["types_agreed"], "\(refused)")
        _ = try await host.write(taker, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "name": "APART_PPI", "take_shared": true]))
        _ = try await host.publish(taker, by: "agent")
        let call4 = try json(await host.read(writer, "/v1/type?name=SLOT_CALL"))["shared"] as? [String: Any]
        XCTAssertTrue((call4?["c"] as? String ?? "").contains("TokenId"), "\(String(describing: call4))")
        let slotDone = try await call(.init(action: .read, id: slotID))
        XCTAssertEqual(slotDone["state"] as? String, "applied", "\(slotDone)")
    }

    /// TOOL_CONTRACTS §16.1 L2, "What becomes of an agreed proposal", and §9.1:
    /// an amendment is applied, one held already is closed though the publish is
    /// refused, and a done and a take name the one that waits. In Ghidra, since
    /// the texts compared are the ones its archive prints after a merge.
    func testEachPublishSettlesTheAgreedProposals() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"), paths.count >= 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set to two modules")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostSettledProposalTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let holder = "GhidraHostSettledProposalTests"
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: holder, books: try ReviewBooks(in: directory)),
                              writer: try ContentStore(root: directory.appendingPathComponent("store")))
        let first = try Data(contentsOf: URL(fileURLWithPath: String(paths[0])))
        let second = try Data(contentsOf: URL(fileURLWithPath: String(paths[1])))
        let writer = SHA256Digest(data: first), taker = SHA256Digest(data: second)
        _ = try await host.createCached(module: first, name: "Writer")
        _ = try await host.createCached(module: second, name: "Taker")
        defer { Task { await host.stop(writer); await host.stop(taker) } }
        func call(_ request: TypeProposalBook.Request) async throws -> [String: Any] {
            try json(await host.typeProposalCall(request, holder: holder))
        }
        func type(_ module: SHA256Digest, _ body: [String: Any]) async throws {
            _ = try await host.write(module, "/v1/type", body: try JSONSerialization.data(withJSONObject: body))
        }
        func shared(_ name: String) async throws -> String {
            (try json(await host.read(writer, "/v1/type?name=\(name)"))["shared"] as? [String: Any])?["c"] as? String ?? ""
        }
        func agree(_ id: String) async throws {
            _ = try await call(.init(action: .vote, agent: "Verifier", id: id, choice: .agree))
            _ = try await call(.init(action: .vote, agent: "Review Manager", id: id, choice: .agree))
        }
        func propose(_ c: String) async throws -> [String: Any] {
            var request = TypeProposalBook.Request(action: .propose, agent: "Reviewer", module: taker.hex, reason: "read at 0x10")
            request.c = c
            return try await call(request)
        }

        try await host.take(writer)
        try await type(writer, ["c": "typedef struct _SET_PPI { unsigned int Size; void *Run; } SET_PPI; "
            + "typedef enum _SET_KIND { SET_A = 1, SET_B = 2 } SET_KIND;", "library": "amd"])
        _ = try await host.publish(writer, by: "agent")
        try await host.take(taker)
        for name in ["SET_PPI", "SET_KIND"] { try await type(taker, ["name": name, "take_shared": true]) }
        _ = try await host.publish(taker, by: "agent")

        // A comment alone, and a member more, in one proposal.
        do {
            _ = try await propose("typedef enum _SET_KIND { SET_A = 1 } SET_KIND;")
            XCTFail("a member was left out")
        } catch { XCTAssertTrue("\(error)".contains("SET_B"), "\(error)") }
        let made = try await propose("typedef struct _SET_PPI { unsigned int Size; // in bytes\n void *Run; } SET_PPI; "
            + "typedef enum _SET_KIND { SET_A = 1, SET_B = 2, SET_C = 3 } SET_KIND;")
        let id = try XCTUnwrap(made["id"] as? String, "\(made)")
        try await agree(id)
        let given = try json(await host.releaseForClient(taker, by: "agent", holder: holder))
        XCTAssertNil(given["manifest"], "nothing to publish: \(given)")
        XCTAssertEqual((given["proposals_waiting"] as? [[String: Any]])?.first?["id"] as? String, id, "\(given)")
        let taken = try json(await host.takeForClient(taker, holder: holder))
        XCTAssertEqual((taken["proposals_waiting"] as? [[String: Any]])?.first?["types"] as? [String], ["SET_KIND", "SET_PPI"], "\(taken)")
        let dry = try json(await host.publishPreview(taker))
        XCTAssertEqual(dry["types_agreed"] as? [String], [id], "\(dry)")
        _ = try await host.publish(taker, by: "agent")
        let applied = try await call(.init(action: .read, id: id))
        XCTAssertEqual(applied["state"] as? String, "applied", "\(applied)")

        // A comment of one type and a description of another, in one proposal.
        var both = TypeProposalBook.Request(action: .propose, agent: "Reviewer", module: taker.hex, reason: "said by the caller")
        both.c = "typedef struct _SET_PPI { unsigned int Size; void *Run; // starts it\n } SET_PPI;"
        both.descriptions = ["SET_KIND": "What is set."]
        let mixed = try await call(both), mixedID = try XCTUnwrap(mixed["id"] as? String, "\(mixed)")
        XCTAssertEqual(mixed["kept"] as? [String: [String]], ["SET_PPI": ["Size"]], "\(mixed)")
        try await agree(mixedID)
        _ = try await host.publish(taker, by: "agent")
        let mixedAfter = try await call(.init(action: .read, id: mixedID))
        XCTAssertEqual(mixedAfter["state"] as? String, "applied", "\(mixedAfter)")
        let kind = try json(await host.read(writer, "/v1/type?name=SET_KIND"))["shared"] as? [String: Any]
        XCTAssertEqual(kind?["description"] as? String, "What is set.", "\(String(describing: kind))")
        let commented = try await shared("SET_PPI")
        XCTAssertTrue(commented.contains("starts it"), commented)
        let structure = try await shared("SET_PPI"), values = try await shared("SET_KIND")
        XCTAssertTrue(structure.contains("in bytes"), structure)
        XCTAssertTrue(values.contains("SET_C"), values)
        let again = try json(await host.takeForClient(taker, holder: holder))
        XCTAssertNil(again["proposals_waiting"], "\(again)")

        // The archive has it already: closed, and named by the refusal of the
        // publish that closed it.
        let book = try XCTUnwrap(host.typeProposals)
        let bits = try XCTUnwrap(applied["bits"] as? String, "\(applied)")
        var draft = TypeProposalBook.Draft(module: taker.hex, name: "Taker", bits: bits, names: ["SET_PPI"], moduleC: ["SET_PPI": structure],
                                           sharedC: ["SET_PPI": structure.replacingOccurrences(of: " // in bytes", with: "")], origins: [:])
        draft.taken = true
        let late = try await book.propose(draft, reason: "the same", by: .init(author: "Reviewer", holder: holder))
        try await agree(late.id)
        try await type(writer, ["c": "typedef struct _APART_PPI { unsigned int Size; } APART_PPI;", "library": "amd"])
        try await type(taker, ["c": "typedef struct _APART_PPI { void *Own; void *Two; } APART_PPI;", "library": "amd"])
        _ = try await host.publish(writer, by: "agent")
        let told = try json(await host.publishPreview(taker))
        XCTAssertTrue("\(told["warnings"] ?? "")".contains("proposal \(late.id) will not be applied and will be closed"), "\(told)")
        let open = await book.proposal(late.id)
        XCTAssertEqual(open?.state, .agreed, "a dry run closes nothing")
        do {
            _ = try await host.publish(taker, by: "agent")
            XCTFail("APART_PPI is another module's")
        } catch { XCTAssertTrue("\(error)".contains("proposal \(late.id) was not applied and is closed"), "\(error)") }
        let closed = await book.proposal(late.id)
        XCTAssertEqual(closed?.state, .rejected)
        XCTAssertTrue(closed?.decided?.note?.contains("hold it already, version") == true, "\(String(describing: closed?.decided))")
    }

    /// TOOL_CONTRACTS §16.1 L2: a type the module wrote is held once the archive
    /// has it as written; its writer changes it alone while no other module of
    /// its width holds it, and is refused, with the holder named, once one does.
    func testTheWriterOfAHeldTypeChangesItAloneUntilAnotherModuleHoldsIt() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count >= 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set to two modules")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostWritersWayTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let holder = "GhidraHostWritersWayTests"
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"), idle: 300,
                                                   holder: holder,
                                                   books: try ReviewBooks(in: directory)),
                              writer: store)
        let first = try Data(contentsOf: URL(fileURLWithPath: String(paths[0])))
        let second = try Data(contentsOf: URL(fileURLWithPath: String(paths[1])))
        let writer = SHA256Digest(data: first), taker = SHA256Digest(data: second)
        _ = try await host.createCached(module: first, name: "Writer")
        _ = try await host.createCached(module: second, name: "Taker")
        defer { Task { await host.stop(writer); await host.stop(taker) } }

        try await host.take(writer)
        _ = try await host.write(writer, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef struct _WRITTEN_PPI { unsigned int Size; void *Run; } WRITTEN_PPI;", "library": "amd"]))
        _ = try await host.publish(writer, by: "agent")
        let held = try await host.publish(writer, by: "agent")
        XCTAssertTrue(held.typesHeld.contains("WRITTEN_PPI"), "\(held.typesHeld)")

        // The writer alone: its change is taken by its next publish.
        _ = try await host.write(writer, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef struct _WRITTEN_PPI { unsigned int Size; unsigned int Flags; void *Run; } WRITTEN_PPI;"]))
        _ = try await host.publish(writer, by: "agent")
        var shared = try json(await host.read(writer, "/v1/type?name=WRITTEN_PPI"))["shared"] as? [String: Any]
        XCTAssertTrue((shared?["c"] as? String ?? "").contains("Flags"), "\(String(describing: shared))")
        _ = try await host.publish(writer, by: "agent")

        // Another module holds it: the writer is refused, and told who holds it.
        try await host.take(taker)
        _ = try await host.write(taker, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "name": "WRITTEN_PPI", "take_shared": true]))
        let definition = try json(await host.read(writer, "/v1/type?name=WRITTEN_PPI&holders=true"))
        XCTAssertEqual(definition["shared_writer"] as? String, writer.hex, "\(definition)")
        XCTAssertEqual(definition["shared_writer_name"] as? String, "Writer", "\(definition)")
        XCTAssertEqual(definition["held"] as? Bool, true, "\(definition)")
        XCTAssertEqual(definition["holders"] as? [String], ["Taker"], "\(definition)")
        do {
            _ = try await host.write(writer, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
                "c": "typedef struct _WRITTEN_PPI { unsigned int Size; unsigned int Flags; unsigned int Mode; void *Run; } WRITTEN_PPI;"]))
            XCTFail("the writer changed a type another module holds")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.code, "taken_type", error.message)
            XCTAssertTrue(error.message.contains("Taker"), error.message)
        }
        // A call cannot say `writer_edit` itself.
        do {
            _ = try await host.write(writer, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
                "c": "typedef struct _WRITTEN_PPI { unsigned int Size; void *Run; } WRITTEN_PPI;", "writer_edit": true]))
            XCTFail("writer_edit from a call was taken")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.code, "taken_type", error.message)
        }
        // Nor to an equate; as `items`, whose enums are looked at before any operand.
        try await host.take(taker)
        _ = try await host.write(writer, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef enum _WRITTEN_IDS { WRITTEN_ONE = 1 } WRITTEN_IDS;", "library": "amd"]))
        _ = try await host.publish(writer, by: "agent")
        _ = try await host.write(taker, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "name": "WRITTEN_IDS", "take_shared": true]))
        let functions = try json(await host.read(taker, "/v1/functions"))["functions"] as? [[String: Any]]
        let entry = try XCTUnwrap(functions?.first?["entry"] as? String)
        let edit: [String: Any] = ["address": entry, "name": "WRITTEN_TWO", "value": "0x2", "enum": "WRITTEN_IDS"]
        do {
            _ = try await host.write(taker, "/v1/set/equate", body: try JSONSerialization.data(withJSONObject: [
                "items": [edit], "writer_edit": ["WRITTEN_IDS", "_WRITTEN_IDS"]]))
            XCTFail("writer_edit from an equate was taken")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.code, "taken_type", error.message)
            XCTAssertTrue(error.message.contains("was written by module"), error.message)
        }
        shared = try json(await host.read(writer, "/v1/type?name=WRITTEN_PPI"))["shared"] as? [String: Any]
        XCTAssertFalse((shared?["c"] as? String ?? "").contains("Mode"), "\(String(describing: shared))")
    }
}
