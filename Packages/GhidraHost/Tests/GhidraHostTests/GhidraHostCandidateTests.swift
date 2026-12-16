import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// A library function lives in the registry: a review proposes candidates, and a
/// publish takes them all to the registry in one revision, or stores nothing. What
/// the registry cannot hold is the module's. Needs Ghidra and `GHIDRA_TYPE_MODULE`.
final class GhidraHostCandidateTests: XCTestCase {
    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    private func body(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    private func setUp(_ label: String) async throws -> (GhidraHost, ContentStore, SHA256Digest, URL) {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_TYPE_MODULE"] else {
            throw XCTSkip("GHIDRA_TYPE_MODULE is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostCandidateTests-\(label)-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostCandidateTests",
                                                   ticketsFile: directory.appendingPathComponent("private/tickets.json")),
                              writer: store)
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        _ = try await host.createCached(module: image, name: "Module")
        try await host.take(SHA256Digest(data: image))
        return (host, store, SHA256Digest(data: image), directory)
    }

    private func functions(_ host: GhidraHost, _ module: SHA256Digest) async throws -> [[String: Any]] {
        try json(await host.read(module, "/v1/functions"))["functions"] as? [[String: Any]] ?? []
    }

    private func propose(_ host: GhidraHost, _ module: SHA256Digest, _ address: String) async throws {
        _ = try await host.library(module, .init(action: .candidate, candidates: [.init(address: address, kind: "edk2")]))
    }

    /// Proposed, and published: what the registry made of it.
    @discardableResult
    private func move(_ host: GhidraHost, _ module: SHA256Digest, _ address: String) async throws -> LibraryWriteResult {
        try await propose(host, module, address)
        let published = try await host.publish(module, by: "agent")
        return try XCTUnwrap(published.library)
    }

    private func storedRow(of entry: String, in store: ContentStore, module: SHA256Digest) throws -> [String: Any]? {
        let manifest = try XCTUnwrap(try store.analysis(module: module))
        let list = try json(try store.object(manifest.artifact.sha256))["functions"] as? [[String: Any]] ?? []
        return list.first { $0["entry"] as? String == entry }
    }

    private func level(of entry: String, in store: ContentStore, module: SHA256Digest) throws -> String? {
        let manifest = try XCTUnwrap(try store.analysis(module: module))
        let artifact = try json(try store.object(manifest.artifact.sha256))
        let list = artifact["functions"] as? [[String: Any]] ?? []
        return list.first { $0["entry"] as? String == entry }?["review_level"] as? String
    }

    /// A candidate the registry does not take stops the publish: nothing is
    /// stored, and it stays stopped until the review resolves it. Taken off the
    /// list, the function is the module's, and the module publishes.
    func testACandidateTheRegistryDoesNotTakeStopsThePublish() async throws {
        let (host, store, module, directory) = try await setUp("bar")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { Task { await host.stop(module) } }
        let list = try await functions(host, module)
        let function = try XCTUnwrap(list.first { $0["size"] as? Int == 25 })
        let entry = try XCTUnwrap(function["entry"] as? String)
        let name = try XCTUnwrap(function["name"] as? String)
        try await propose(host, module, entry)
        let proposed = try json(await host.read(module, "/v1/function/\(entry)"))
        XCTAssertEqual((proposed["library_candidate"] as? [String: Any])?["kind"] as? String, "edk2")

        // Asking writes nothing, and says the same.
        let asked = try json(await host.publishPreview(module))
        XCTAssertTrue((asked["library_refused"] as? String)?.contains("\(name) at \(entry)") == true, "\(asked)")
        XCTAssertNil(try store.analysis(module: module))

        for _ in 0..<2 {
            do {
                _ = try await host.publish(module, by: "agent")
                XCTFail("short of the bar, the candidate stops the publish")
            } catch {
                XCTAssertTrue("\(error)".contains("\(name) at \(entry)"), "\(error)")
                XCTAssertTrue("\(error)".contains("short of the bar"), "\(error)")
                XCTAssertTrue("\(error)".contains("Nothing was stored"), "\(error)")
            }
            XCTAssertTrue(try store.libraryIndex().entries.isEmpty)
            XCTAssertNil(try store.analysis(module: module))
        }

        _ = try await host.library(module, .init(action: .candidate, remove: [entry]))
        let taken = try json(await host.read(module, "/v1/function/\(entry)"))
        XCTAssertNil(taken["library_candidate"])
        _ = try await host.publish(module, by: "agent")
        let row = try XCTUnwrap(try storedRow(of: entry, in: store, module: module))
        XCTAssertNil(row["registry"])
        XCTAssertNil(row["library_candidate"], "a candidate is the project's: no store holds it")
    }

    /// Candidates are gathered through a review and go in one publish, with one
    /// new revision, and no revision the store keeps names their text. A candidate
    /// alone is a change a done publishes.
    func testCandidatesGoInOnePublishWithOneRevision() async throws {
        let (host, store, module, directory) = try await setUp("one")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { Task { await host.stop(module) } }
        let list = try await functions(host, module)
        let entry = try XCTUnwrap(list.first { $0["size"] as? Int == 25 }?["entry"] as? String)
        _ = try await host.write(module, "/v1/set/signature", body: body([
            "address": entry, "signature": "EFI_GUID * CopyGuid(EFI_GUID * DestinationGuid, EFI_GUID * SourceGuid)",
            "storage": ["ECX:4", "EDX:4"], "by": "agent", "reason": "EDK2 BaseLib CopyGuid"]))
        _ = try await host.write(module, "/v1/set/comment", body: body([
            "address": entry, "kind": "plate", "text": "EDK2 BaseLib CopyGuid: the words of the entry."]))
        _ = try await host.write(module, "/v1/set/comment", body: body([
            "address": entry, "kind": "eol", "text": "first dword of the GUID"]))
        _ = try await host.publish(module, by: "agent")
        let before = try XCTUnwrap(try store.analysis(module: module)?.reading?.rev)
        XCTAssertTrue(try store.libraryIndex().entries.isEmpty, "a publish with no candidate offers nothing")
        XCTAssertNotNil(try storedRow(of: entry, in: store, module: module)?["name"], "it is the module's so far")

        try await propose(host, module, entry)
        XCTAssertNotNil(try store.analysis(module: module)?.reading, "proposing stores nothing")
        XCTAssertEqual(try store.analysis(module: module)?.reading?.rev, before)
        XCTAssertTrue(try store.libraryIndex().entries.isEmpty)
        let asked = try json(await host.publishPreview(module))
        XCTAssertEqual(((asked["library"] as? [String: Any])?["added"] as? [[String: Any]])?.first?["name"] as? String, "CopyGuid", "\(asked)")
        XCTAssertTrue(try store.libraryIndex().entries.isEmpty, "asking writes nothing")

        let released = try await host.release(module, by: "agent")
        let published = try XCTUnwrap(released, "a candidate is a change")
        let id = try XCTUnwrap(published.library?.added.first?.id)
        let manifest = try XCTUnwrap(try store.analysis(module: module))
        XCTAssertEqual(manifest.reading?.rev, before + 1, "one publish, one revision")
        XCTAssertEqual(try storedRow(of: entry, in: store, module: module)?["registry"] as? String, id)
        let revision = try XCTUnwrap(try store.reviewHistory(module: module)?.revisions.last)
        XCTAssertEqual(revision.rev, before + 1)
        let text = String(decoding: try store.object(try XCTUnwrap(revision.artifact)), as: UTF8.self)
        XCTAssertFalse(text.contains("the words of the entry"), "no revision names the entry's text")
        XCTAssertFalse(text.contains("library_candidate"))
        let after = try json(await host.read(module, "/v1/function/\(entry)"))
        XCTAssertNil(after["library_candidate"])
        let due = try json(await host.read(module, "/v1/unpublished"))
        XCTAssertEqual(due["total"] as? Int, 0, "a publish's own marks are no write of a review: \(due)")
    }

    /// A project of an older build is brought to the states of now when it is
    /// opened. Library tags go: a function it links keeps the kind on its link, and
    /// one with no entry is the module's, with nothing offered for it. A link with
    /// the older note of a change is edited, and one its review declined is none.
    /// None of it is a review's write.
    func testAnOlderProjectIsBroughtToTheStatesOfNow() async throws {
        let (host, store, module, directory) = try await setUp("tags")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { Task { await host.stop(module) } }
        let list = try await functions(host, module)
        let entry = try XCTUnwrap(list.first { $0["size"] as? Int == 25 }?["entry"] as? String)
        let others = list.filter { ($0["size"] as? Int ?? 0) > 25 }.compactMap { $0["entry"] as? String }
        let edited = try XCTUnwrap(others.first), declined = try XCTUnwrap(others.dropFirst().first)
        let writes = try json(await host.read(module, "/v1/hello"))["writes"] as? Int
        await host.stop(module)
        let script = directory.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: script, withIntermediateDirectories: true)
        try """
            import ghidra.app.script.GhidraScript;
            public class PlantTag extends GhidraScript {
                @Override public void run() throws Exception {
                    currentProgram.getFunctionManager().getFunctionAt(toAddr("\(entry)")).addTag("library.edk2");
                    currentProgram.getFunctionManager().getFunctionAt(toAddr("\(edited)")).addTag("library.amd");
                    ghidra.program.model.util.PropertyMapManager maps = currentProgram.getUsrPropertyManager();
                    ghidra.program.model.util.StringPropertyMap links = maps.createStringPropertyMap("ByteRipper.libraryEntry");
                    links.add(toAddr("\(edited)"), "{\\"id\\":\\"1a-00\\",\\"version\\":3,\\"digest\\":\\"00\\",\\"dirty\\":true}");
                    links.add(toAddr("\(declined)"), "{\\"id\\":\\"1a-01\\",\\"version\\":1,\\"digest\\":\\"00\\"}");
                    maps.createStringPropertyMap("ByteRipper.libraryDeclined").add(toAddr("\(declined)"), "1a-01");
                }
            }
            """.write(to: script.appendingPathComponent("PlantTag.java"), atomically: true, encoding: .utf8)
        let install = try GhidraInstall.find()
        let project = GhidraProject(root: directory.appendingPathComponent("projects"), module: module)
        let log = directory.appendingPathComponent("plant.log")
        let status = try Subprocess.run(install.analyzeHeadless,
            [project.folder.path, GhidraProject.name, "-process", "-noanalysis",
             "-scriptPath", script.path, "-postScript", "PlantTag.java"],
            log: log, timeout: 600, environment: install.environment)
        XCTAssertEqual(status, 0, (try? String(contentsOf: log, encoding: .utf8)) ?? "")

        let hello = try json(await host.read(module, "/v1/hello"))
        XCTAssertEqual(hello["writes"] as? Int, writes, "no review's write")
        let facts = try await host.identity(module, index: try store.libraryIndex()).facts.functions
        let kept = try XCTUnwrap(facts.first { $0.address == edited }?.mark)
        XCTAssertEqual(kept.id, "1a-00")
        XCTAssertEqual(kept.version, 3)
        XCTAssertTrue(kept.edited)
        let refused = try XCTUnwrap(facts.first { $0.address == declined })
        XCTAssertNil(refused.mark)
        XCTAssertEqual(refused.declined, ["1a-01"])
        let offered = try json(await host.read(module, "/v1/library"))
        let rows = ["entries", "below_bar"].flatMap { offered[$0] as? [[String: Any]] ?? [] }
        XCTAssertEqual(rows.first { $0["address"] as? String == edited }?["kind"] as? String, "amd", "\(rows)")
        // What the rest is about is the tag alone.
        _ = try await host.write(module, "/v1/library/decline", body: body(["address": edited, "id": "1a-00"]))
        _ = try await host.write(module, "/v1/set/comment", body: body([
            "address": entry, "kind": "plate", "text": "A word, so that something is published."]))
        _ = try await host.publish(module, by: "agent")
        let retired = try json(await host.read(module, "/v1/function/\(entry)"))
        XCTAssertEqual(retired["tags"] as? [String], [])
        XCTAssertTrue(try store.libraryIndex().entries.isEmpty, "an old tag offers nothing")
        XCTAssertNil(try storedRow(of: entry, in: store, module: module)?["registry"])
    }

    /// The whole of a move, on two real modules: reviewed, moved, and then no
    /// module stores the function's name or text; the other holder links at once,
    /// in the store, before anyone opens it.
    func testAMoveLeavesNoTextInAnyModule() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count == 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostCandidateTests-whole-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostCandidateTests",
                                                   ticketsFile: directory.appendingPathComponent("private/tickets.json")),
                              writer: store)
        let images = try paths.map { try Data(contentsOf: URL(fileURLWithPath: String($0))) }
        let reviewed = SHA256Digest(data: images[0]), other = SHA256Digest(data: images[1])
        _ = try await host.createCached(module: images[0], name: "Reviewed")
        try await host.take(SHA256Digest(data: images[0]))
        _ = try await host.createCached(module: images[1], name: "Other")
        try await host.take(SHA256Digest(data: images[1]))
        defer { Task { await host.stop(reviewed); await host.stop(other) } }
        let ours = try await functions(host, reviewed), theirs = try await functions(host, other)
        let copyGuid = try XCTUnwrap(ours.first { $0["size"] as? Int == 25 }?["entry"] as? String)
        let holder = try XCTUnwrap(theirs.first { $0["size"] as? Int == 25 }?["entry"] as? String)

        // The other module holds its own words on the same body, stored, before any entry.
        _ = try await host.write(other, "/v1/set/comment", body: body([
            "address": holder, "kind": "plate", "text": "The holder's words on this body."]))
        _ = try await host.publish(other, by: "agent")
        XCTAssertEqual(try storedRow(of: holder, in: store, module: other)?["registry"] as? String, nil)
        let heldBefore = try XCTUnwrap(try store.analysis(module: other))
        XCTAssertTrue(String(decoding: try store.object(try XCTUnwrap(heldBefore.reading?.review)), as: UTF8.self)
            .contains("The holder's words"))

        _ = try await host.write(reviewed, "/v1/set/signature", body: body([
            "address": copyGuid, "signature": "EFI_GUID * CopyGuid(EFI_GUID * DestinationGuid, EFI_GUID * SourceGuid)",
            "storage": ["ECX:4", "EDX:4"], "by": "agent", "reason": "EDK2 BaseLib CopyGuid"]))
        _ = try await host.write(reviewed, "/v1/set/comment", body: body([
            "address": copyGuid, "kind": "plate", "text": "EDK2 BaseLib CopyGuid: the plate of the entry."]))
        _ = try await host.write(reviewed, "/v1/set/comment", body: body([
            "address": copyGuid, "kind": "eol", "text": "first dword of the GUID"]))

        let moved = try await move(host, reviewed, copyGuid)
        let id = try XCTUnwrap(moved.added.first?.id)
        for (module, address) in [(reviewed, copyGuid), (other, holder)] {
            let row = try XCTUnwrap(try storedRow(of: address, in: store, module: module))
            XCTAssertEqual(row["registry"] as? String, id, "\(row.keys.sorted())")
            for field in ["name", "signature", "c", "c_spans", "name_reason", "review_level", "library_kind", "library_entry"] {
                XCTAssertNil(row[field], field)
            }
            let manifest = try XCTUnwrap(try store.analysis(module: module))
            let whole = String(decoding: try store.object(manifest.artifact.sha256), as: UTF8.self)
            XCTAssertFalse(whole.contains("the plate of the entry"))
            XCTAssertFalse(whole.contains("The holder's words"))
            if let review = manifest.reading?.review {
                let document = String(decoding: try store.object(review), as: UTF8.self)
                XCTAssertFalse(document.contains("the plate of the entry"))
                XCTAssertFalse(document.contains("The holder's words"))
            }
            // A reader gets the entry, in either module.
            let shown = try store.artifactToShow(for: manifest)
            let read = try XCTUnwrap(shown.functions.first { $0.entry == CodeAddress(hex: address) })
            XCTAssertEqual(read.name, "CopyGuid")
            XCTAssertEqual(read.reviewLevel, .library)
            // The instructions are the registry's too: the module holds none, and a
            // reader gets exactly what Ghidra shows at this module's addresses.
            XCTAssertNil(row["instructions"])
            let code = try XCTUnwrap(store.artifact(for: manifest).functions.first { $0.entry == CodeAddress(hex: address) }).instructions
            XCTAssertFalse(code.isEmpty)
            let real = try json(await host.read(module, "/v1/disassembly/\(address)?limit=\(code.count)"))
            let rows = try XCTUnwrap(real["instructions"] as? [[String: Any]])
            XCTAssertEqual(code.map { $0.address.description }, rows.compactMap { $0["address"] as? String })
            XCTAssertEqual(code.map { $0.bytes.map { String(format: "%02X", $0) }.joined(separator: " ") },
                           rows.compactMap { ($0["bytes"] as? String)?.uppercased() })
            XCTAssertEqual(code.map(\.text), rows.compactMap { $0["text"] as? String })
        }
        XCTAssertEqual(try store.relinkModules(dryRun: true), [])
        XCTAssertEqual(try store.libraryHoldings().map(\.ownBodiesInRegistry), [0, 0])
        XCTAssertEqual(try store.libraryHoldings().map(\.outOfFormat), [0, 0])

        // The holder's next publish replaces the rewritten analysis without a fuss,
        // and a second move of the same body has nothing to add.
        _ = try await host.library(other, .init(action: .apply))
        let again = try await host.publish(other, by: "agent")
        XCTAssertEqual(again.warnings, [])
        XCTAssertEqual(try store.libraryIndex().entries[id]?.version, 1)
        XCTAssertEqual(try storedRow(of: holder, in: store, module: other)?["registry"] as? String, id)
        // Bound and not dirty, its own words offer nothing and stay in its project;
        // so do the reviewed module's. A publish cleans no project.
        XCTAssertEqual(again.library?.conflicts.count ?? 0, 0)
        XCTAssertEqual(again.library?.updated.count ?? 0, 0)
        let holderRaw = try json(await host.read(other, "/v1/function/\(holder)"))
        XCTAssertEqual(holderRaw["plate"] as? String, "The holder's words on this body.")
        let sourceRaw = try json(await host.read(reviewed, "/v1/function/\(copyGuid)"))
        XCTAssertEqual(sourceRaw["plate"] as? String, "EDK2 BaseLib CopyGuid: the plate of the entry.")
        XCTAssertEqual((sourceRaw["comments"] as? [[String: Any]])?.first?["text"] as? String, "first dword of the GUID")

        // A function the registry holds takes no candidate mark: its own words
        // are offered to its entry, and replace what it says.
        try await propose(host, other, holder)
        do {
            _ = try await host.publish(other, by: "agent")
            XCTFail("a replacement nobody agreed to was taken")
        } catch {
            XCTAssertTrue("\(error)".contains(id), "\(error)")
        }
        XCTAssertEqual(try store.libraryIndex().entries[id]?.version, 1)
    }

    /// A body under Function ID's four instructions: the review names, comments
    /// and moves it, and another module's review binds it.
    func testAShortBodyMovesToTheRegistryAndIsBoundByAReview() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count == 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostCandidateTests-short-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostCandidateTests",
                                                   ticketsFile: directory.appendingPathComponent("private/tickets.json")),
                              writer: store)
        let images = try paths.map { try Data(contentsOf: URL(fileURLWithPath: String($0))) }
        let reviewed = SHA256Digest(data: images[0]), other = SHA256Digest(data: images[1])
        _ = try await host.createCached(module: images[0], name: "Reviewed")
        try await host.take(SHA256Digest(data: images[0]))
        _ = try await host.createCached(module: images[1], name: "Other")
        try await host.take(SHA256Digest(data: images[1]))
        defer { Task { await host.stop(reviewed); await host.stop(other) } }

        // The same few bytes, as a short function of both modules.
        func short(_ module: SHA256Digest) async throws -> [(entry: String, bytes: String)] {
            var found: [(entry: String, bytes: String)] = []
            let rows = try await functions(host, module)
            for row in rows where (row["size"] as? Int ?? 99) <= 8 && row["thunk"] as? Bool != true {
                guard let entry = row["entry"] as? String, let size = row["size"] as? Int,
                      let start = UInt64(entry.dropFirst(2), radix: 16) else { continue }
                let read = try json(await host.read(module, "/v1/disassembly/\(entry)?limit=4"))
                let units = (read["instructions"] as? [[String: Any]] ?? []).filter {
                    guard let at = ($0["address"] as? String).flatMap({ UInt64($0.dropFirst(2), radix: 16) }) else { return false }
                    return at < start + UInt64(size)
                }
                guard units.count < 4 else { continue }
                found.append((entry, units.compactMap { $0["bytes"] as? String }.joined(separator: " ")))
            }
            return found
        }
        let ours = try await short(reviewed), theirs = try await short(other)
        let pair = try XCTUnwrap(ours.lazy.compactMap { one in
            theirs.first { $0.bytes == one.bytes }.map { (one.entry, $0.entry) }
        }.first, "\(ours) \(theirs)")

        _ = try await host.write(reviewed, "/v1/rename/function", body: body([
            "address": pair.0, "name": "ShortBodyForTheTest", "by": "agent", "reason": "named for the test"]))
        do {
            try await move(host, reviewed, pair.0)
            XCTFail("short of the bar, it does not go")
        } catch {
            XCTAssertTrue("\(error)".contains("ShortBodyForTheTest"), "\(error)")
            XCTAssertTrue("\(error)".contains("short of the bar"), "\(error)")
        }
        _ = try await host.write(reviewed, "/v1/set/comment", body: body([
            "address": pair.0, "kind": "plate", "text": "A short library routine, for the test."]))
        _ = try await host.write(reviewed, "/v1/set/comment", body: body([
            "address": pair.0, "kind": "pre", "text": "Its one step."]))
        // A dry run counts the links the publish will store, the short body
        // the registry is about to take among them.
        try await propose(host, reviewed, pair.0)
        let dry = try json(await host.preview(reviewed))
        let moved = try await move(host, reviewed, pair.0)
        let id = try XCTUnwrap(moved.added.first { $0.name == "ShortBodyForTheTest" }?.id, "\(moved)")
        XCTAssertEqual(try storedRow(of: pair.0, in: store, module: reviewed)?["registry"] as? String, id)
        let links = try json(try store.object(try XCTUnwrap(try store.analysis(module: reviewed)).artifact.sha256))["functions"]
            as? [[String: Any]] ?? []
        XCTAssertEqual(dry["links"] as? Int, links.filter { $0["registry"] != nil }.count, "\(dry)")
        XCTAssertLessThan(try XCTUnwrap(Int(id.split(separator: "-")[0], radix: 16)), 4, id)

        // The author corrects its own entry while no other module holds it: no
        // vote, and the answer says so.
        _ = try await host.write(reviewed, "/v1/rename/function", body: body([
            "address": pair.0, "name": "ShortBodyCorrected", "by": "agent", "reason": "the author's correction"]))
        let own = try json(await host.preview(reviewed))
        XCTAssertEqual(own["library_taken_as_origin"] as? [String], ["ShortBodyForTheTest"], "\(own)")
        XCTAssertNil(own["library_refused"], "\(own)")
        let corrected = try await host.publish(reviewed, by: "agent")
        XCTAssertEqual(corrected.libraryTakenAsOrigin, ["ShortBodyForTheTest"])
        XCTAssertEqual(try store.libraryIndex().entries[id]?.name, "ShortBodyCorrected")

        // Nothing links by itself: the entry is a candidate, and the review binds it.
        let plain = try json(await host.library(other, .init(action: .apply)))
        let results = plain["results"] as? [[String: Any]] ?? []
        XCTAssertFalse(results.contains { $0["address"] as? String == pair.1 }, "\(plain)")
        let status = try json(await host.library(other, .init(action: .status)))
        let candidates = status["candidates"] as? [[String: Any]] ?? []
        let candidate = candidates.first { $0["address"] as? String == pair.1 && $0["id"] as? String == id }
        XCTAssertEqual(candidate?["state"] as? String, "short_candidate", "\(status)")
        XCTAssertEqual(candidate?["entry_name"] as? String ?? candidate?["name"] as? String != nil, true, "\(status)")

        let bound = try json(await host.library(other, .init(action: .apply, address: pair.1, id: id)))
        let row = (bound["results"] as? [[String: Any]] ?? []).first
        XCTAssertEqual(row?["marked"] as? Bool, true, "\(bound)")

        // A rename replaces what the entry says, so it is a proposal's. Agreed,
        // it is the entry's next version: the id and the bytes stay, and the
        // function stays bound in both modules.
        _ = try await host.publish(other, by: "agent")
        _ = try await host.write(reviewed, "/v1/rename/function", body: body([
            "address": pair.0, "name": "ShortBodyRenamed", "by": "agent", "reason": "the review knows better"]))
        do {
            _ = try await host.publish(reviewed, by: "agent")
            XCTFail("a rename of an entry another module links is not a publish's to make")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 409, "\(error)")
            // The author's own entry, but another module links it: the refusal names it.
            XCTAssertTrue("\(error)".contains("other modules hold them") && "\(error)".contains("Other"), "\(error)")
        }
        _ = try await host.agreedByAdministrator(reviewed, holder: "GhidraHostCandidateTests",
                                                 reason: "the review knows better")
        let renamed = try await host.publish(reviewed, by: "agent")
        XCTAssertEqual(renamed.library?.updated.map(\.id), [id], "\(String(describing: renamed.library))")
        let held = try store.libraryIndex().entries[id]
        XCTAssertEqual(held?.name, "ShortBodyRenamed")
        XCTAssertEqual(held?.variants.count, 1)
        // A reader of the other module reads the new name from the entry, at once.
        let shown = try store.artifactToShow(for: try XCTUnwrap(try store.analysis(module: other)))
        let there = shown.functions.first { $0.entry == CodeAddress(hex: pair.1) }
        XCTAssertEqual(there?.name, "ShortBodyRenamed")
    }

    /// A short body reaching its global at another address in another module
    /// (issue 33cc22d2): its bytes differ only in the reference's operand. It is
    /// a short candidate for the entry, bound by a review, and its module's
    /// publish keeps it the same entry: no refusal, no new entry. No module at
    /// hand holds such a pair, so two are made of `GHIDRA_X64_MODULE`: one
    /// function's start becomes `MOV [RIP + d], EDX; XOR EAX, EAX; RET`, its
    /// global at another place of `.data` in each.
    func testAShortBodyWithItsGlobalElsewhereIsBoundToTheSameEntry() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_X64_MODULE"] else {
            throw XCTSkip("GHIDRA_X64_MODULE is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostCandidateTests-masked-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostCandidateTests",
                                                   ticketsFile: directory.appendingPathComponent("private/tickets.json")),
                              writer: store)
        let original = try Data(contentsOf: URL(fileURLWithPath: path))
        let bytes = [UInt8](original)
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        // The PE's sections: an RVA's file offset, and where `.data` is.
        let pe = u32(0x3C), count = u16(pe + 6), optional = u16(pe + 20)
        var sections: [(name: String, rva: Int, size: Int, raw: Int)] = []
        for index in 0..<count {
            let at = pe + 24 + optional + 40 * index
            let name = String(decoding: bytes[at..<at + 8].prefix { $0 != 0 }, as: UTF8.self)
            sections.append((name, u32(at + 12), u32(at + 8), u32(at + 20)))
        }
        let data = try XCTUnwrap(sections.first { $0.name == ".data" }, "\(sections)")
        let text = try XCTUnwrap(sections.first { $0.name == ".text" }, "\(sections)")

        // A function of the module long enough to take the nine bytes.
        let source = SHA256Digest(data: original)
        _ = try await host.createCached(module: original, name: "Source")
        let rows = try await functions(host, source)
        await host.stop(source)
        let start = try XCTUnwrap(rows.lazy.compactMap { row -> Int? in
            guard row["thunk"] as? Bool != true, (row["size"] as? Int ?? 0) >= 16,
                  let entry = (row["entry"] as? String).flatMap({ Int($0.dropFirst(2), radix: 16) }),
                  entry >= text.rva, entry + 16 <= text.rva + text.size else { return nil }
            return entry
        }.first)
        func made(_ global: Int) -> Data {
            var copy = bytes
            let at = start - text.rva + text.raw
            let displacement = UInt32(truncatingIfNeeded: global - (start + 6))
            copy.replaceSubrange(at..<at + 9, with: [0x89, 0x15] + (0..<4).map {
                UInt8(truncatingIfNeeded: displacement >> (8 * UInt32($0))) } + [0x33, 0xC0, 0xC3])
            return Data(copy)
        }
        let globals = [data.rva + data.size - 0x40, data.rva + data.size - 0x88]
        let images = globals.map(made)
        let reviewed = SHA256Digest(data: images[0]), other = SHA256Digest(data: images[1])
        _ = try await host.createCached(module: images[0], name: "Reviewed")
        try await host.take(reviewed)
        _ = try await host.createCached(module: images[1], name: "Other")
        try await host.take(other)
        defer { Task { await host.stop(reviewed); await host.stop(other) } }
        // The global, named and typed by each module's review alike.
        for (module, global) in zip([reviewed, other], globals) {
            _ = try await host.write(module, "/v1/set/data", body: body([
                "address": "0x" + String(global, radix: 16, uppercase: true), "name": "mShortGlobalForTheTest",
                "type": "UINT32", "by": "agent", "reason": "the test's"]))
        }
        let entry = "0x" + String(start, radix: 16, uppercase: true)
        let pair = (entry, entry)
        for module in [reviewed, other] {
            let read = try json(await host.read(module, "/v1/disassembly/\(entry)?limit=4"))
            let units = read["instructions"] as? [[String: Any]] ?? []
            XCTAssertEqual(units.first?["bytes"] as? String == nil, false, "\(read)")
            XCTAssertFalse((units.first?["references"] as? [Any] ?? []).isEmpty, "no reference: \(read)")
        }

        _ = try await host.write(reviewed, "/v1/rename/function", body: body([
            "address": pair.0, "name": "ShortGlobalForTheTest", "by": "agent", "reason": "named for the test"]))
        _ = try await host.write(reviewed, "/v1/set/comment", body: body([
            "address": pair.0, "kind": "plate", "text": "A short library routine with a global, for the test."]))
        _ = try await host.write(reviewed, "/v1/set/signature", body: body([
            "address": pair.0, "by": "agent", "reason": "the test's",
            "signature": "UINTN ShortGlobalForTheTest(VOID *Context, UINT32 Mask)"]))
        _ = try await host.write(reviewed, "/v1/set/comment", body: body([
            "address": pair.0, "kind": "pre", "text": "Its one step."]))
        let moved = try await move(host, reviewed, pair.0)
        let id = try XCTUnwrap(moved.added.first { $0.name == "ShortGlobalForTheTest" }?.id, "\(moved)")
        let entriesBefore = try store.libraryIndex().entries.count

        // A candidate, and nothing links by itself.
        let status = try json(await host.library(other, .init(action: .status)))
        let candidate = (status["candidates"] as? [[String: Any]] ?? []).first {
            $0["address"] as? String == pair.1 && $0["id"] as? String == id
        }
        XCTAssertEqual(candidate?["state"] as? String, "short_candidate", "\(status)")

        let bound = try json(await host.library(other, .init(action: .apply, address: pair.1, id: id)))
        XCTAssertEqual((bound["results"] as? [[String: Any]] ?? []).first?["marked"] as? Bool, true, "\(bound)")

        // The publish keeps it the entry's: no refusal, no new entry.
        let published = try await host.publish(other, by: "agent")
        XCTAssertTrue(published.library?.added.isEmpty ?? true, "\(String(describing: published.library))")
        let index = try store.libraryIndex()
        XCTAssertEqual(index.entries.count, entriesBefore, "a new entry was made")
        XCTAssertEqual(index.entries[id]?.name, "ShortGlobalForTheTest")
        XCTAssertEqual(index.entries[id]?.variants.count, 2, "\(String(describing: published.library))")
        XCTAssertEqual(published.library?.variants?.map(\.id), [id], "\(String(describing: published.library))")
        let storedLink = try storedRow(of: pair.1, in: store, module: other)
        XCTAssertEqual(storedLink?["registry"] as? String, id, "\(String(describing: storedLink)) \(index.entries[id].map { "\($0.variants)" } ?? "")")
        let shown = try store.artifactToShow(for: try XCTUnwrap(try store.analysis(module: other)))
        XCTAssertEqual(shown.functions.first { $0.entry == CodeAddress(hex: pair.1) }?.name, "ShortGlobalForTheTest")
        // Applied, and the next look says so.
        let after = try json(await host.library(other, .init(action: .status)))
        let applied = (after["applied"] as? [[String: Any]] ?? []).first { $0["address"] as? String == pair.1 }
        XCTAssertEqual(applied?["id"] as? String, id, "\(after)")
    }

    /// A struct passed by value is copied onto the outgoing stack with REP
    /// MOVSD, and the decompiler shows the copy's dwords as `in_stack_…`
    /// slots of the frame that the function reads and never writes. Ghidra
    /// keeps no name on them, so they are its pieces, like a register's, and
    /// not locals a review left unnamed (issue 596d64b0). `IdeBusPei`'s
    /// AtapiPacketCommandIn (0x130B) passes IDE_BASE_REGISTERS that way.
    func testAByValueCopyOnTheOutgoingStackIsNotALocalToName() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_BYVALUE_MODULE"] else {
            throw XCTSkip("GHIDRA_BYVALUE_MODULE is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostCandidateTests-byvalue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostCandidateTests",
                                                   ticketsFile: directory.appendingPathComponent("private/tickets.json")),
                              writer: store)
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let module = SHA256Digest(data: image)
        _ = try await host.createCached(module: image, name: "IdeBusPei")
        try await host.take(module)
        defer { Task { await host.stop(module) } }
        var inStack: [String] = []
        var unclaimed: [String] = []
        for entry in ["0x130B", "0x1774", "0x1BCF"] {
            let read = try json(await host.read(module, "/v1/function/\(entry)"))
            let locals = read["locals"] as? [[String: Any]] ?? []
            let copies = locals.compactMap { local -> String? in
                guard let name = local["name"] as? String, name.hasPrefix("in_stack_"),
                      (local["storage"] as? String ?? "").hasPrefix("Stack[-") else { return nil }
                return name
            }
            inStack += copies
            let pieces = (read["leftovers"] as? [String: Any])?["fragment_names"] as? [String] ?? []
            unclaimed += copies.filter { !pieces.contains($0) }.map { "\(entry) \($0)" }
        }
        XCTAssertFalse(inStack.isEmpty, "the module no longer shows the by-value copies this test is about")
        XCTAssertEqual(unclaimed, [], "counted as locals to name")
    }

    /// A thunk has no body: it does not move. `PeiVariable` holds one.
    func testAThunkDoesNotMove() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_THUNK_MODULE"] else {
            throw XCTSkip("GHIDRA_THUNK_MODULE is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostCandidateTests-thunk-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostCandidateTests",
                                                   ticketsFile: directory.appendingPathComponent("private/tickets.json")),
                              writer: store)
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let module = SHA256Digest(data: image)
        _ = try await host.createCached(module: image, name: "Thunks")
        try await host.take(SHA256Digest(data: image))
        defer { Task { await host.stop(module) } }
        let list = try await functions(host, module)
        _ = list
        let exported = try json(await host.write(module, "/v1/export", body: Data()))
        let thunk = try XCTUnwrap((exported["functions"] as? [[String: Any]])?.first { $0["thunk"] as? Bool == true }?["entry"] as? String)
        do {
            try await move(host, module, thunk)
            XCTFail("a thunk has no body")
        } catch {
            XCTAssertTrue("\(error)".contains("no body"), "\(error)")
        }
        XCTAssertTrue(try store.libraryIndex().entries.isEmpty)
    }

    /// A thunk shares its target's prototype, so signing the thunk signs the
    /// target: the answer says so, naming the target with its signature
    /// before and after, rather than changing another function silently
    /// (issue 78d77e3f). `PeiVariable` holds a thunk.
    func testSigningAThunkSaysItSignedItsTarget() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_THUNK_MODULE"] else {
            throw XCTSkip("GHIDRA_THUNK_MODULE is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostCandidateTests-thunksig-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostCandidateTests",
                                                   ticketsFile: directory.appendingPathComponent("private/tickets.json")),
                              writer: store)
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        let module = SHA256Digest(data: image)
        _ = try await host.createCached(module: image, name: "Thunks")
        try await host.take(module)
        defer { Task { await host.stop(module) } }
        let exported = try json(await host.write(module, "/v1/export", body: Data()))
        let thunk = try XCTUnwrap((exported["functions"] as? [[String: Any]])?
            .first { $0["thunk"] as? Bool == true }?["entry"] as? String)
        let signed = try json(await host.write(module, "/v1/set/signature", body: JSONSerialization.data(withJSONObject: [
            "address": thunk, "signature": "UINT32 ThunkSigned(UINT32 First, UINT32 Second)", "by": "agent"])))
        let target = try XCTUnwrap(signed["thunk_of"] as? [String: Any], "\(signed)")
        XCTAssertNotEqual(target["entry"] as? String, thunk)
        func signature(_ side: String) -> String { (signed[side] as? [String: Any])?["signature"] as? String ?? "" }
        XCTAssertTrue(signature("after").contains("Second"), "\(signed)")
        XCTAssertFalse(signature("before").contains("Second"), "\(signed)")
        let read = try json(await host.read(module, "/v1/function/\(try XCTUnwrap(target["entry"] as? String))"))
        XCTAssertTrue((read["signature"] as? String ?? "").contains("Second"), "\(read)")
        XCTAssertEqual(read["name"] as? String, target["name"] as? String, "the name in the text is the thunk's")
    }

    func testANameOnTheOldListDoesNotMakeALibraryFunction() async throws {
        let (host, store, module, directory) = try await setUp("name")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { Task { await host.stop(module) } }
        let list = try await functions(host, module)
        let function = try XCTUnwrap(list.first { $0["size"] as? Int == 25 })
        let entry = try XCTUnwrap(function["entry"] as? String)
        _ = try await host.write(module, "/v1/rename/function", body: body([
            "address": entry, "name": "CpuPause", "by": "agent", "reason": "named for the test"]))
        let read = try json(await host.read(module, "/v1/function/\(entry)"))
        XCTAssertNil(read["library"], "\(read)")
        _ = try await host.publish(module, by: "agent")
        XCTAssertNotEqual(try level(of: entry, in: store, module: module), "library")
    }

    /// Entries a module only links are not a review of it: the field says false
    /// until the module's own review writes something.
    func testAModuleThatOnlyLinksEntriesIsNotReviewed() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count == 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostCandidateTests-link-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostCandidateTests",
                                                   ticketsFile: directory.appendingPathComponent("private/tickets.json")),
                              writer: store)
        let images = try paths.map { try Data(contentsOf: URL(fileURLWithPath: String($0))) }
        let reviewed = SHA256Digest(data: images[0]), other = SHA256Digest(data: images[1])
        _ = try await host.createCached(module: images[0], name: "Reviewed")
        try await host.take(SHA256Digest(data: images[0]))
        _ = try await host.createCached(module: images[1], name: "Other")
        try await host.take(SHA256Digest(data: images[1]))
        defer { Task { await host.stop(reviewed); await host.stop(other) } }

        let list = try await functions(host, reviewed)
        let copyGuid = try XCTUnwrap(list.first { $0["size"] as? Int == 25 }?["entry"] as? String)
        _ = try await host.write(reviewed, "/v1/set/signature", body: body([
            "address": copyGuid, "signature": "EFI_GUID * CopyGuid(EFI_GUID * DestinationGuid, EFI_GUID * SourceGuid)",
            "storage": ["ECX:4", "EDX:4"], "by": "agent", "reason": "EDK2 BaseLib CopyGuid"]))
        _ = try await host.write(reviewed, "/v1/set/comment", body: body([
            "address": copyGuid, "kind": "plate", "text": "EDK2 BaseLib CopyGuid: the plate of the entry."]))
        _ = try await host.write(reviewed, "/v1/set/comment", body: body([
            "address": copyGuid, "kind": "eol", "text": "first dword of the GUID"]))
        try await move(host, reviewed, copyGuid)

        _ = try await host.library(other, .init(action: .apply))
        func field() async throws -> Bool? {
            await host.summaries().first { $0.module == other.hex }?.reviewed
        }
        let afterLinks = try await field()
        XCTAssertEqual(afterLinks, false)
        let preview = try json(await host.publishPreview(other))
        XCTAssertEqual(preview["reviewed"] as? Bool, false, "\(preview)")
        let linked = try await host.publish(other, by: "agent")
        let afterPublish = try await field()
        XCTAssertEqual(afterPublish, false)

        let theirs = try await functions(host, other)
        let own = try XCTUnwrap(theirs.first { $0["size"] as? Int != 25 && ($0["size"] as? Int ?? 0) > 16 }?["entry"] as? String)
        _ = try await host.write(other, "/v1/set/comment", body: body(["address": own, "kind": "plate", "text": "This module's own."]))
        _ = try await host.publish(other, by: "agent")
        let afterReview = try await field()
        XCTAssertEqual(afterReview, true)
    }

    /// Function ID's plate on a fresh project: `__aullshr` in both Fp6 modules,
    /// moved to the registry from the first.
    private func aullshrInBoth() async throws -> (GhidraHost, ContentStore, SHA256Digest, SHA256Digest, String, String, String, URL) {
        let (host, store, reviewed, other, source, target, directory) = try await aullshrReviewed()
        let moved = try await move(host, reviewed, source)
        let id = try XCTUnwrap(moved.added.first { $0.name == "__aullshr" }?.id, "\(moved)")
        return (host, store, reviewed, other, source, target, id, directory)
    }

    /// The same, `__aullshr` reviewed to the bar in the first and not yet proposed.
    private func aullshrReviewed() async throws -> (GhidraHost, ContentStore, SHA256Digest, SHA256Digest, String, String, URL) {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count == 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostCandidateTests-fid-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                   idle: 300, holder: "GhidraHostCandidateTests",
                                                   ticketsFile: directory.appendingPathComponent("private/tickets.json")),
                              writer: store)
        let images = try paths.map { try Data(contentsOf: URL(fileURLWithPath: String($0))) }
        let reviewed = SHA256Digest(data: images[0]), other = SHA256Digest(data: images[1])
        _ = try await host.createCached(module: images[0], name: "Reviewed")
        try await host.take(SHA256Digest(data: images[0]))
        _ = try await host.createCached(module: images[1], name: "Other")
        try await host.take(SHA256Digest(data: images[1]))
        let ours = try await functions(host, reviewed), theirs = try await functions(host, other)
        let source = try XCTUnwrap(ours.first { $0["name"] as? String == "__aullshr" }?["entry"] as? String)
        let target = try XCTUnwrap(theirs.first { $0["name"] as? String == "__aullshr" }?["entry"] as? String)

        let plate = try json(await host.read(other, "/v1/function/\(target)"))["plate"] as? String
        XCTAssertTrue(plate?.hasPrefix("Library Function") == true, "\(String(describing: plate))")

        // As analysis left it, Function ID's plate is no review's: it does not go.
        do {
            try await move(host, reviewed, source)
            XCTFail("Function ID's plate is no review")
        } catch {
            XCTAssertTrue("\(error)".contains("plate"), "\(error)")
        }

        _ = try await host.write(reviewed, "/v1/set/signature", body: body([
            "address": source, "signature": "UINT64 __aullshr(UINT8 ShiftCount, UINT64 Value)",
            "storage": ["CL:1", "EDX:4,EAX:4"], "by": "agent", "reason": "MSVC runtime"]))
        _ = try await host.write(reviewed, "/v1/set/comment", body: body([
            "address": source, "kind": "plate", "text": "MSVC runtime: a 64-bit logical shift right."]))
        _ = try await host.write(reviewed, "/v1/set/comment", body: body([
            "address": source, "kind": "pre", "text": "The shift count is in CL."]))
        return (host, store, reviewed, other, source, target, directory)
    }

    /// What a publish leaves in the store, without what differs between two
    /// runs of the same: the project's id, the times.
    private func publishedState(_ store: ContentStore, _ module: SHA256Digest, _ host: GhidraHost) async throws -> [String: String] {
        func canonical(_ data: Data) -> String {
            func clean(_ value: Any) -> Any {
                if let object = value as? [String: Any] {
                    return object.filter { !["project", "recorded_at", "at", "analyzed_at", "created_at"].contains($0.key) }
                        .mapValues(clean)
                }
                if let list = value as? [Any] { return list.map(clean) }
                return value
            }
            guard let value = try? JSONSerialization.jsonObject(with: data) else { return SHA256Digest(data: data).hex }
            let text = (try? JSONSerialization.data(withJSONObject: clean(value), options: [.sortedKeys])) ?? data
            return SHA256Digest(data: text).hex
        }
        var state: [String: String] = [:]
        let index = try store.libraryIndex()
        for (id, entry) in index.entries {
            state["entry \(id)"] = "v\(entry.version) r\(entry.source.rev ?? -1) \(canonical(try store.object(entry.entry)))"
                + " " + entry.variants.map { "\($0.body.key):\($0.code.map { canonical((try? store.object($0)) ?? Data()) } ?? "-")" }
                    .sorted().joined(separator: ",")
            state["history \(id)"] = (try store.libraryHistory(id: id)?.versions ?? [])
                .map { "v\($0.version) r\($0.source.rev ?? -1) \($0.reason ?? "")" }.joined(separator: "; ")
        }
        let revisions = try store.reviewHistory(module: module)?.revisions ?? []
        state["revisions"] = revisions.map { revision in
            "r\(revision.rev) \(canonical(try! store.object(revision.review))) \(revision.artifact.map { canonical(try! store.object($0)) } ?? "-")"
        }.joined(separator: "; ")
        let manifest = try XCTUnwrap(try store.analysis(module: module))
        state["analysis"] = "\(canonical(try store.object(manifest.artifact.sha256))) r\(manifest.reading?.rev ?? -1)"
        let kept = try store.project(module: module)
        state["project"] = kept.map { "r\($0.rev) \(canonical(try! store.object($0.artifact)))" } ?? "-"
        let published = try await host.project(module).state().published
        state["state"] = "r\(published?.rev ?? -1) \(published?.artifact == manifest.artifact.sha256.hex)"
        state["journals"] = "\(try store.journals().count)"
        state["verify"] = store.verify().joined(separator: "; ")
        // The shared types' versions — not their bytes: Ghidra writes ids of its
        // own into an archive — and whether the copy beside the projects is the
        // current one.
        for bits in ContentStore.typeArchiveBits {
            let versions = try store.typeArchive(bits: bits)?.versions ?? []
            state["types \(bits)"] = versions.map {
                "v\($0.version) r\($0.rev ?? -1) by \($0.by ?? "-") +\($0.added.sorted()) ~\($0.amended.sorted())"
            }.joined(separator: "; ")
            if let current = versions.last {
                let kept = try Data(contentsOf: store.typeArchiveFolder(bits: bits, version: current.version)
                                        .appendingPathComponent("archive.gdt"))
                let beside = try? Data(contentsOf: await host.configuration.projectsRoot
                                           .appendingPathComponent("review-types-\(bits).gdt"))
                state["types \(bits) copy"] = "\(beside == kept)"
            }
        }
        return state
    }

    /// A publish stopped after any of its steps — the journal marking it done,
    /// or, as a crash between the write and the mark leaves it, not — is
    /// finished by the next server from its journal: the store steps when it
    /// starts, the owner's when the module is opened. What it leaves is what
    /// the same publish leaves when nothing stops it.
    func testAPublishStoppedAtAnyStepIsFinishedAsIfItHadNotStopped() async throws {
        // The review is made once; each stop publishes a copy of it.
        let (made, _, reviewed, other, source, _, original) = try await aullshrReviewed()
        defer { try? FileManager.default.removeItem(at: original) }
        try await propose(made, reviewed, source)
        // A type of the review's own, so the shared types get a version.
        _ = try await made.write(reviewed, "/v1/type", body: try JSONSerialization.data(withJSONObject: [
            "c": "typedef struct _STOP_TYPE { int Count; } STOP_TYPE;"]))
        _ = await made.stop(reviewed)
        _ = await made.stop(other)

        // `first`: by the steps of the first schema, whose journals may still
        // lie in a store.
        func run(_ stop: PublishStop?, first: Bool = false) async throws -> [String: String] {
            let directory = original.deletingLastPathComponent()
                .appendingPathComponent("GhidraHostCandidateTests-stop-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            try FileManager.default.copyItem(at: original, to: directory)
            let store = try ContentStore(root: directory.appendingPathComponent("store"))
            let host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                                       idle: 300, holder: "GhidraHostCandidateTests",
                                                       ticketsFile: directory.appendingPathComponent("private/tickets.json")),
                                  writer: store)
            try await host.take(reviewed)
            guard let stop else {
                // The dry run is the publish's own plan: the same decisions, and
                // nothing written.
                let before = try tree(store.root)
                let dry = try json(await host.publishPreview(reviewed))
                XCTAssertEqual(try tree(store.root), before, "a dry run writes nothing")
                let published = try await host.publish(reviewed, by: "agent")
                XCTAssertEqual((dry["artifact"] as? [String: Any])?["sha256"] as? String, published.manifest.artifact.sha256.hex)
                XCTAssertEqual((dry["document"] as? [String: Any])?["sha256"] as? String, published.manifest.reading?.review?.hex)
                XCTAssertEqual(dry["revision"] as? Int, published.manifest.reading?.rev)
                XCTAssertEqual(dry["types_version"] as? Int, published.typesVersion)
                for (key, rows) in [("added", published.library?.added), ("updated", published.library?.updated)] {
                    let said = ((dry["library"] as? [String: Any])?[key] as? [[String: Any]])?.compactMap { $0["name"] as? String }
                    XCTAssertEqual(said, rows?.map(\.name), key)
                }
                let state = try await publishedState(store, reviewed, host)
                _ = await host.stop(reviewed)
                return state
            }
            do {
                if first {
                    let record = try await host.owner(of: reviewed)
                    let found = try await host.settlement(reviewed, port: record.port)
                    _ = await host.settle(found.settlement, in: reviewed, index: found.index)
                    let plan = try await host.publishPlan(reviewed, record: record, by: "agent", entryReasons: [:],
                                                          settled: found.settlement, holding: true)
                    var journal = plan.decided
                    for object in journal.objects { try store.putObject(plan.draft.object(object)) }
                    try await host.writeDown(journal)
                    await host.setPublishStop(stop)
                    try await host.applyStoreSteps(&journal)
                    try await host.applyOwnerSteps(&journal, record: record)
                } else {
                    await host.setPublishStop(stop)
                    _ = try await host.publish(reviewed, by: "agent")
                }
                XCTFail("\(stop) did not stop the publish")
            } catch is PublishStopped {
            }
            XCTAssertEqual(try store.journals().count, 1, "\(stop): the journal stays")
            // As a server that stopped: its owners gone, a new host on the same folders.
            _ = await host.stop(reviewed)
            let again = GhidraHost(configuration: await host.configuration, writer: store)
            let found = try await again.recoverPublishes()
            XCTAssertEqual(found, .init(finished: 1), "\(stop)")
            _ = try await functions(again, reviewed)
            let state = try await publishedState(store, reviewed, again)
            _ = await again.stop(reviewed)
            return state
        }
        let whole = try await run(nil)
        XCTAssertEqual(whole["journals"], "0")
        XCTAssertEqual(whole["verify"], "")
        XCTAssertTrue(whole.contains { $0.key.hasPrefix("types ") && !$0.key.hasSuffix(" copy") && !$0.value.isEmpty },
                      "the publish makes a version of the shared types: \(whole.filter { $0.key.hasPrefix("types") })")
        func name(_ stop: PublishStop, _ first: Bool) -> String {
            stop.step.rawValue + (stop.file.map { "-\($0)" } ?? "") + (stop.marked ? "" : "-unmarked") + (first ? "-first" : "")
        }
        var stops = ([.files] + PublishJournal.Step.owner).map { (PublishStop(step: $0, marked: true), false) }
        stops += [0, 1, 3, nil].map { (PublishStop(step: .files, marked: false, file: $0), false) }
        stops += [.marks, .types, .project].map { (PublishStop(step: $0, marked: false), false) }
        stops += PublishJournal.Step.store.map { (PublishStop(step: $0, marked: true), true) }
        stops += [.library, .code, .revision, .equates, .analysis, .typeVersion].map { (PublishStop(step: $0, marked: false), true) }
        if let only = ProcessInfo.processInfo.environment["PUBLISH_STOP_ONLY"] {
            stops = stops.filter { name($0.0, $0.1) == only }
        }
        // Four at a time: each is a store and a project of its own.
        try await withThrowingTaskGroup(of: (String, [String: String]).self) { group in
            var waiting = stops[...]
            func start() {
                guard let stop = waiting.popFirst() else { return }
                let said = name(stop.0, stop.1)
                group.addTask { (said, try await run(stop.0, first: stop.1)) }
            }
            for _ in 0..<4 { start() }
            var done = 0
            while let (name, state) = try await group.next() {
                start()
                done += 1
                // Minutes in all: a line for each, so a run that hangs is told from one that works.
                print("STOP \(done)/\(stops.count) \(name)")
                for key in Set(whole.keys).union(state.keys).sorted() where whole[key] != state[key] {
                    XCTFail("\(name): \(key): \(state[key] ?? "nil") instead of \(whole[key] ?? "nil")")
                }
            }
        }
    }

    private func tree(_ folder: URL) throws -> [String: Data] {
        var found: [String: Data] = [:]
        for case let url as URL in try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)) {
            // The empty lock file comes with the first reader that takes it.
            if url.lastPathComponent != ".lock", let data = try? Data(contentsOf: url) { found[url.path] = data }
        }
        return found
    }

    /// A write made while a publish runs waits for the program to be read, is
    /// in no revision, and stays to be published.
    func testAWriteDuringAPublishIsNotInItAndStaysUnpublished() async throws {
        let (host, store, module, directory) = try await setUp("during")
        defer { try? FileManager.default.removeItem(at: directory) }
        let listed = try await functions(host, module)
        let entry = try XCTUnwrap(listed.first?["entry"] as? String)
        _ = try await host.write(module, "/v1/rename/function", body: body(["address": entry, "name": "BeforeThePublish", "by": "agent"]))
        let running = Task { try await host.publish(module, by: "agent") }
        while await !host.held.contains(module) { try await Task.sleep(nanoseconds: 2_000_000) }
        await host.setHoldPatience(0)
        do {
            _ = try await host.write(module, "/v1/rename/function", body: body(["address": entry, "name": "Never", "by": "agent"]))
            XCTFail("a write that cannot wait is told to come again")
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.status, 503)
        }
        await host.setHoldPatience(600)
        _ = try await host.write(module, "/v1/rename/function", body: body(["address": entry, "name": "DuringThePublish", "by": "agent"]))
        let published = try await running.value
        XCTAssertTrue(try store.artifact(for: published.manifest).functions.contains { $0.name == "BeforeThePublish" })
        let due = await host.holdsUnpublishedWrites(module)
        XCTAssertTrue(due)
        let next = try await host.publish(module, by: "agent")
        XCTAssertTrue(try store.artifact(for: next.manifest).functions.contains { $0.name == "DuringThePublish" })
        let left = await host.holdsUnpublishedWrites(module)
        XCTAssertFalse(left)
        _ = await host.stop(module)
    }

    /// Writes that keep coming while a publish commits and brings the project up
    /// with it: what is in no revision is never counted as published.
    func testWritesDuringTheLastStepsOfAPublishStayDue() async throws {
        let (host, store, module, directory) = try await setUp("busy")
        defer { try? FileManager.default.removeItem(at: directory) }
        let listed = try await functions(host, module)
        let entry = try XCTUnwrap(listed.first?["entry"] as? String)
        func rename(_ name: String) async throws {
            _ = try await host.write(module, "/v1/rename/function", body: body(["address": entry, "name": name, "by": "agent"]))
        }
        try await rename("Round_0")
        var last = 0
        let published = Rounds()
        for _ in 0..<3 {
            let running = Task {
                let made = try await host.publish(module, by: "agent")
                _ = await published.next()
                return made
            }
            let before = await published.count
            while await published.count == before {
                last += 1
                try await rename("Round_\(last)")
            }
            let made = try await running.value
            let stored = try XCTUnwrap(try store.artifact(for: made.manifest).functions.first { $0.entry.description == entry }?.name)
            let due = await host.holdsUnpublishedWrites(module)
            XCTAssertTrue(due || stored == "Round_\(last)", "\(stored) is stored, Round_\(last) is written")
        }
        _ = await host.stop(module)
    }

    /// A writer that changed the registry between the plan and the commit is
    /// not written over: the publish is planned again and holds both.
    func testAPublishWhoseRegistryMovedIsPlannedAgain() async throws {
        let (host, store, module, directory) = try await setUp("moved")
        defer { try? FileManager.default.removeItem(at: directory) }
        let listed = try await functions(host, module)
        let entry = try XCTUnwrap(listed.first?["entry"] as? String)
        _ = try await host.write(module, "/v1/rename/function", body: body(["address": entry, "name": "Planned", "by": "agent"]))
        let cited = LibraryChange(action: .cite, body: String(repeating: "a", count: 16) + "-64-" + String(repeating: "b", count: 16),
                                  file: "MdePkg/Library/BaseLib/Moved.c", line: 1)
        let rounds = Rounds()
        await host.setPlanned {
            if await rounds.next() == 1 { try store.changeLibrary(cited, by: "other") }
        }
        let published = try await host.publish(module, by: "agent")
        let count = await rounds.count
        XCTAssertEqual(count, 2)
        XCTAssertEqual(try store.libraryIndex().sources?.count, 1)
        XCTAssertTrue(try store.artifact(for: published.manifest).functions.contains { $0.name == "Planned" })
        XCTAssertEqual(try store.journals().count, 0)
        _ = await host.stop(module)
    }

    private actor Rounds {
        var count = 0
        func next() -> Int { count += 1; return count }
    }

    /// A step of the project that cannot be done leaves the revision stored and
    /// the step open. Before the state is written the module takes no write;
    /// with only the packed copy left it does; the next call finishes either.
    func testAProjectStepThatFailsIsDoneAtTheNextCall() async throws {
        let (host, store, module, directory) = try await setUp("unfinished")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = FileManager.default
        let listed = try await functions(host, module)
        let entry = try XCTUnwrap(listed.first?["entry"] as? String)
        func rename(_ name: String) async throws {
            _ = try await host.write(module, "/v1/rename/function", body: body(["address": entry, "name": name, "by": "agent"]))
        }
        let project = await host.project(module)
        await host.setRetryPause(steps: 0, project: 0)
        for (step, folder) in [("state", project.folder), ("project", store.privateURL.appendingPathComponent("projects/\(module.hex)"))] {
            try await rename("Before_\(step)")
            await host.setPlanned { try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path) }
            let published = try await host.publish(module, by: "agent")
            await host.setPlanned(nil)
            XCTAssertEqual(published.unfinished?.step, step, "\(String(describing: published.unfinished))")
            XCTAssertEqual(try store.journals().count, 1)
            XCTAssertTrue(try store.artifact(for: published.manifest).functions.contains { $0.name == "Before_\(step)" })
            if step == "state" {
                do {
                    try await rename("Refused")
                    XCTFail("the project has not followed its publish")
                } catch let error as GhidraHostError {
                    XCTAssertEqual(error.status, 503)
                }
            }
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            _ = try await functions(host, module)
            let left = await host.unfinished.count
            XCTAssertEqual(left, 0)
            XCTAssertEqual(try store.journals().count, 0)
            let due = await host.holdsUnpublishedWrites(module)
            XCTAssertFalse(due, step)
        }
        _ = await host.stop(module)
    }

    func testAPlateFunctionIDWroteDoesNotKeepAWholeMatchFromLinking() async throws {
        let (host, _, reviewed, other, _, target, id, directory) = try await aullshrInBoth()
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { Task { await host.stop(reviewed); await host.stop(other) } }
        let applied = try json(await host.library(other, .init(action: .apply)))
        let row = (applied["results"] as? [[String: Any]] ?? []).first { $0["address"] as? String == target }
        XCTAssertEqual(row?["marked"] as? Bool, true, "\(applied)")
        XCTAssertEqual(row?["mode"] as? String, "link", "\(applied)")
        XCTAssertEqual(row?["id"] as? String, id)
        let preview = try json(await host.publishPreview(other))
        XCTAssertNil(preview["library_refused"], "\(preview)")
    }

    /// A body taken out of the registry is the module's function again: it takes
    /// the entry's text as its own, and the next publish stores that, with no link.
    /// A publish keeps the project in the store's private part with the revision
    /// it published, without what belongs to one owner's run. A host with no
    /// folder for the module opens the store's one, the review in it; one whose
    /// Ghidra could not open it as it was made refuses, and unpacks nothing.
    func testAPublishKeepsTheProjectAndAnOpenWithNoFolderBringsItBack() async throws {
        let (host, store, module, directory) = try await setUp("kept")
        defer { try? FileManager.default.removeItem(at: directory) }
        let listed = try await functions(host, module)
        let entry = try XCTUnwrap(listed.first?["entry"] as? String)
        let name = "KeptName\(Int.random(in: 1000...9999))"
        _ = try await host.write(module, "/v1/rename/function", body: body(["address": entry, "name": name, "by": "agent"]))
        let published = try await host.publish(module, by: "agent")
        XCTAssertEqual(published.warnings, [])
        let record = try XCTUnwrap(published.project)
        let rev = try XCTUnwrap(published.manifest.reading?.rev)
        XCTAssertEqual(record.rev, rev)
        XCTAssertEqual(try store.project(module: module), record)
        let version = try await host.ghidra().version
        XCTAssertEqual(record.environment.ghidra, version)
        XCTAssertEqual(store.verify(), [])

        // What is in the file: the project and the state, nothing of the owner's run.
        let look = directory.appendingPathComponent("look")
        try ProjectPack.unpack(store.projectFile(module), into: look)
        let names = try FileManager.default.contentsOfDirectory(atPath: look.path)
        XCTAssertTrue(names.contains("module.gpr") && names.contains("module.rep") && names.contains("state.json"), "\(names)")
        XCTAssertFalse(names.contains { $0 == "owner.json" || $0.hasPrefix("module.lock") || $0.hasSuffix(".log") }, "\(names)")
        let state = try JSONDecoder().decode(ProjectState.self, from: Data(contentsOf: look.appendingPathComponent("state.json")))
        XCTAssertFalse(state.archive?.contains("/") ?? false, "the EDK2 archive is named, not placed")

        // No folder: the store's project comes back, with the review in it.
        await host.stop(module)
        let folder = await host.project(module).folder
        let aside = directory.appendingPathComponent("aside")
        try FileManager.default.moveItem(at: folder, to: aside)
        let back = try await functions(host, module)
        XCTAssertTrue(back.contains { $0["name"] as? String == name }, "the review came back with the project")
        await host.stop(module)

        // An install that would not open it as it was made: refused, nothing unpacked.
        var other = record
        other.environment.ghidra = "0.1"
        let url = store.privateURL.appendingPathComponent("projects/\(module.hex)/record.json")
        try JSONEncoder().encode(other).write(to: url)
        try FileManager.default.removeItem(at: folder)
        do {
            _ = try await host.read(module, "/v1/hello")
            XCTFail("a project made by another Ghidra is not opened")
        } catch {
            XCTAssertTrue("\(error)".contains("cannot open it as it was made"), "\(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    /// A folder whose last publish is the store's last revision is packed for
    /// it; one an owner holds, or one that is not that revision's project, is
    /// named and left; the folders are never changed.
    func testPackingKeepsEachFolderThatIsItsRevisionsProject() async throws {
        let (host, store, module, directory) = try await setUp("pack")
        defer { try? FileManager.default.removeItem(at: directory) }
        let listed = try await functions(host, module)
        let entry = try XCTUnwrap(listed.first?["entry"] as? String)
        _ = try await host.write(module, "/v1/rename/function",
                                 body: body(["address": entry, "name": "PackedName", "by": "agent"]))
        let published = try await host.publish(module, by: "agent")
        let rev = try XCTUnwrap(published.manifest.reading?.rev)
        // As a store from before keeping projects: nothing in the private part.
        try FileManager.default.removeItem(at: store.privateURL)
        func row() async throws -> GhidraHost.ProjectPacking {
            let rows = try await host.packProjects(apply: false).modules
            return try XCTUnwrap(rows.first { $0.module == module.hex })
        }
        let held = try await row()
        XCTAssertTrue(held.status.contains("an owner holds it"), held.status)

        await host.stop(module)
        let folder = await host.project(module).folder
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        let would = try await row()
        XCTAssertEqual(would.status, "would pack")
        XCTAssertEqual(would.rev, rev)
        XCTAssertNil(try store.project(module: module), "a list packs nothing")

        let packed = try await host.packProjects(apply: true)
        XCTAssertEqual(packed.modules.first { $0.module == module.hex }?.status, "packed")
        XCTAssertTrue(packed.applied)
        let record = try XCTUnwrap(try store.project(module: module))
        XCTAssertEqual(record.rev, rev)
        XCTAssertEqual(record.artifact, published.manifest.artifact.sha256)
        XCTAssertEqual(store.verify(), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), before,
                       "the folder is read, not changed")
        let again = try await row()
        XCTAssertEqual(again.status, "kept already")

        // A folder made afresh after the revision published nothing: it is not that revision's project.
        let project = await host.project(module)
        var state = try project.state()
        state.published = nil
        try project.write(state)
        let fresh = try await row()
        XCTAssertTrue(fresh.status.contains("is not the project of revision \(rev)"), fresh.status)
    }

    /// An entry from before entries held their function — one a take-out kept
    /// and a restore brought back — as the registry's index lists it.
    private func withoutItsFunction(_ id: String, in store: ContentStore, directory: URL) throws {
        let url = directory.appendingPathComponent("store/library/index.json")
        var index = try json(try Data(contentsOf: url))
        var entries = try XCTUnwrap(index["entries"] as? [String: Any])
        var row = try XCTUnwrap(entries[id] as? [String: Any])
        let held = try XCTUnwrap(SHA256Digest(hex: try XCTUnwrap(row["entry"] as? String)))
        var object = try json(try store.object(held))
        XCTAssertNotNil(object["function"])
        object["function"] = nil
        object["equates"] = nil
        row["entry"] = try store.putObject(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).hex
        entries[id] = row
        index["entries"] = entries
        try JSONSerialization.data(withJSONObject: index, options: [.sortedKeys]).write(to: url)
    }

    /// SecCore's state: the module links to an entry whose version is an older
    /// review — another plate, and no C — while the module's own review is
    /// published. An administrator's take changes nothing of the module, so the
    /// store keeps its revision, and the entry's next version names that
    /// revision as its source, not the number the publish would have had.
    func testATakeOnAnUnchangedModuleNamesTheRevisionTheStoreKept() async throws {
        let (host, store, reviewed, other, _, _, id, directory) = try await aullshrInBoth()
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { Task { await host.stop(reviewed); await host.stop(other) } }
        let rev = try XCTUnwrap(try store.analysis(module: reviewed)?.reading?.rev)
        // The entry as a restore of an older version left it.
        let url = directory.appendingPathComponent("store/library/index.json")
        var index = try json(try Data(contentsOf: url))
        var entries = try XCTUnwrap(index["entries"] as? [String: Any])
        var row = try XCTUnwrap(entries[id] as? [String: Any])
        var object = try json(try store.object(try XCTUnwrap(SHA256Digest(hex: try XCTUnwrap(row["entry"] as? String)))))
        XCTAssertNotNil(object["plate"], "\(object.keys.sorted())")
        object["plate"] = "An older review's plate."
        object["function"] = nil
        object["equates"] = nil
        row["entry"] = try store.putObject(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).hex
        entries[id] = row
        index["entries"] = entries
        try JSONSerialization.data(withJSONObject: index, options: [.sortedKeys]).write(to: url)
        let before = try XCTUnwrap(try store.libraryIndex().entries[id])

        _ = try await host.agreedByAdministrator(reviewed, holder: "GhidraHostCandidateTests",
                                                 reason: "the module's review taken over the older one")
        let taken = try await host.publish(reviewed, by: "admin")
        XCTAssertEqual(taken.manifest.reading?.rev, rev, "nothing of the module changed: the store keeps its revision")
        let after = try XCTUnwrap(try store.libraryIndex().entries[id])
        XCTAssertEqual(after.version, before.version + 1, "the take is the entry's next version: \(String(describing: taken.library))")
        XCTAssertEqual(after.source.rev, rev, "the source is the revision the store kept")
        XCTAssertEqual(try store.libraryHistory(id: id)?.versions.last?.source.rev, rev)
        XCTAssertEqual(store.verify(), [])
    }

    /// A link reads its entry's text. A module that links to an entry holding
    /// no C, with its own review of the function differing from the entry's, is
    /// refused: its C would carry what nobody took. Brought to the entry's text,
    /// it records its C there in the same publish — no version moves — and
    /// stores a link: no stored analysis holds the function's text.
    func testALinkToAnEntryWithNoCRecordsTheModulesCOnlyAsTheEntrysReview() async throws {
        let (host, store, reviewed, other, _, target, id, directory) = try await aullshrInBoth()
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { Task { await host.stop(reviewed); await host.stop(other) } }
        let applied = try json(await host.library(other, .init(action: .apply)))
        let row = (applied["results"] as? [[String: Any]] ?? []).first { $0["address"] as? String == target }
        XCTAssertEqual(row?["marked"] as? Bool, true, "\(applied)")
        try withoutItsFunction(id, in: store, directory: directory)
        let before = try XCTUnwrap(try store.libraryIndex().entries[id])
        // Something of the module's own, so the publish is a review's.
        let theirs = try await functions(host, other)
        let own = try XCTUnwrap(theirs.first { $0["name"] as? String != "__aullshr" }?["entry"] as? String)
        _ = try await host.write(other, "/v1/set/comment", body: body([
            "address": own, "kind": "pre", "text": "A step of the module's own."]))
        let storedBefore = try store.analysis(module: other)?.artifact

        // Function ID's plate is this module's text of it: short of the bar, it offers nothing the entry could record.
        let preview = try json(await host.publishPreview(other))
        let said = try XCTUnwrap(preview["library_refused"] as? String, "\(preview)")
        XCTAssertTrue(said.contains("__aullshr") && said.contains("holds no C") && said.contains("take_text"), said)
        do {
            _ = try await host.publish(other, by: "agent")
            XCTFail("a link to an entry with no C, its review differing, stores nothing")
        } catch {
            XCTAssertTrue("\(error)".contains("holds no C"), "\(error)")
        }
        XCTAssertEqual(try store.analysis(module: other)?.artifact, storedBefore, "nothing was stored")
        XCTAssertNil(try json(try store.object(try XCTUnwrap(try store.libraryIndex().entries[id]).entry))["function"])

        // The entry's text taken, the module's review of it is the entry's.
        _ = try await host.library(other, .init(action: .apply, address: target, id: id, takeText: true))
        _ = try await host.publish(other, by: "agent")
        let after = try XCTUnwrap(try store.libraryIndex().entries[id])
        XCTAssertEqual(after.version, before.version, "recording the C moves no version")
        let object = try json(try store.object(after.entry))
        let function = try XCTUnwrap(object["function"] as? [String: Any], "the entry learned its C")
        XCTAssertNotNil(function["c"])
        let history = try XCTUnwrap(try store.libraryHistory(id: id))
        XCTAssertTrue(history.versions.last?.reason?.hasPrefix("the function's C recorded") == true,
                      "\(String(describing: history.versions.last?.reason))")
        let stored = try XCTUnwrap(try storedRow(of: target, in: store, module: other))
        XCTAssertEqual(stored["registry"] as? String, id, "stored as a link")
        XCTAssertNil(stored["c"], "no text of the function in the module")
    }

    func testABodyTakenOutIsTheModulesAgain() async throws {
        let (host, store, reviewed, other, source, _, id, directory) = try await aullshrInBoth()
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { Task { await host.stop(reviewed); await host.stop(other) } }
        // Written on before the entry went: what is on it now is the module's, and no offer.
        _ = try await host.write(reviewed, "/v1/set/comment", body: body([
            "address": source, "kind": "eol", "text": "written before it was taken out."]))
        _ = try await store.changeLibrary(.init(action: .takeOut, id: id, reason: "test"), by: "test", module: reviewed, dryRun: false)
        let preview = try json(await host.publishPreview(reviewed))
        XCTAssertNil(preview["library_refused"], "\(preview)")
        _ = try await host.publish(reviewed, by: "agent")
        let row = try XCTUnwrap(try storedRow(of: source, in: store, module: reviewed))
        XCTAssertNil(row["registry"])
        XCTAssertEqual(row["name"] as? String, "__aullshr")
        XCTAssertNotEqual(try level(of: source, in: store, module: reviewed), "library")
        // It comes back with the text its project held, and it is stored as the module's.
        let raw = try json(await host.read(reviewed, "/v1/function/\(source)"))
        XCTAssertEqual(row["plate"] as? String ?? raw["plate"] as? String, raw["plate"] as? String)
        XCTAssertNotNil(raw["plate"], "the project kept its text")
        XCTAssertNotNil(row["c"], "stored as the module's own function")
    }
}
