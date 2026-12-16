import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The states a function has toward the registry and what moves it between them
/// (`Design/TOOL_CONTRACTS.md` §2.3), in a real project: CopyGuid of one Fp6
/// module is an entry, and the other module holds only the link to it.
final class GhidraHostFunctionStatesTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var store: ContentStore!
    private var other: SHA256Digest!
    private var reviewed: SHA256Digest!
    /// CopyGuid in `other`, and its entry.
    private var linked = ""
    private var id = ""
    private static let plate = "EDK2 BaseLib CopyGuid: the plate of the entry."

    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func body(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    private func rows(_ module: SHA256Digest) async throws -> [[String: Any]] {
        try json(await host.read(module, "/v1/functions"))["functions"] as? [[String: Any]] ?? []
    }

    private func open() async throws {
        guard let paths = ProcessInfo.processInfo.environment["GHIDRA_LIBRARY_MODULES"]?.split(separator: ":"),
              paths.count == 2 else {
            throw XCTSkip("GHIDRA_LIBRARY_MODULES is not set")
        }
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraHostFunctionStatesTests-\(UUID().uuidString)", isDirectory: true)
        store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                               idle: 300, holder: "GhidraHostFunctionStatesTests"), writer: store)
        let images = try paths.map { try Data(contentsOf: URL(fileURLWithPath: String($0))) }
        let source = SHA256Digest(data: images[0]), target = SHA256Digest(data: images[1])
        (reviewed, other) = (source, target)
        for (image, name) in zip(images, ["Reviewed", "Other"]) {
            _ = try await host.createCached(module: image, name: name)
            try await host.take(SHA256Digest(data: image))
        }
        let reviewedRows = try await rows(source)
        let copyGuid = try XCTUnwrap(reviewedRows.first { $0["size"] as? Int == 25 }?["entry"] as? String)
        _ = try await host.write(source, "/v1/set/signature", body: body([
            "address": copyGuid, "signature": "EFI_GUID * CopyGuid(EFI_GUID * DestinationGuid, EFI_GUID * SourceGuid)",
            "storage": ["ECX:4", "EDX:4"], "by": "agent", "reason": "EDK2 BaseLib CopyGuid"]))
        _ = try await host.write(source, "/v1/set/comment", body: body([
            "address": copyGuid, "kind": "plate", "text": Self.plate]))
        _ = try await host.write(source, "/v1/set/comment", body: body([
            "address": copyGuid, "kind": "eol", "text": "first dword of the GUID"]))
        _ = try await host.library(source, .init(action: .candidate,
                                                 candidates: [.init(address: copyGuid, kind: "edk2")]))
        let published = try await host.publish(source, by: "agent")
        id = try XCTUnwrap(published.library?.added.first { $0.name == "CopyGuid" }?.id)
        let targetRows = try await rows(target)
        linked = try XCTUnwrap(targetRows.first { $0["size"] as? Int == 25 }?["entry"] as? String)
        _ = try await host.library(target, .init(action: .apply))
        let state = try await self.state()
        XCTAssertEqual(state, "entry")
        let plate = try await ownPlate()
        XCTAssertNil(plate, "the project holds the link alone")
    }

    override func tearDown() async throws {
        if let host {
            for module in [reviewed, other].compactMap({ $0 }) { await host.stop(module) }
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    /// The function as the owner holds it, with nothing read through the registry.
    private func held(_ address: String? = nil) async throws -> [String: Any] {
        try json(await host.read(other, "/v1/function/\(address ?? linked)"))
    }

    private func state() async throws -> String? {
        (try await held()["library_entry"] as? [String: Any])?["state"] as? String
    }

    private func ownPlate() async throws -> String? {
        let text = try await held()["plate"] as? String
        return text?.isEmpty == true ? nil : text
    }

    /// F4, and a write made while a publish runs: the publish marks what it read,
    /// and a function written on after that is edited on the new version.
    func testAWriteAfterThePublishReadTheProgramStaysAnEdit() async throws {
        try await open()
        _ = try await host.write(other, "/v1/set/comment", body: body([
            "address": linked, "kind": "eol", "text": "A step of this review."]))
        var now = try await state()
        XCTAssertEqual(now, "edited")
        let plate = try await ownPlate()
        XCTAssertEqual(plate, Self.plate, "the entry's text came first")

        let hello = try json(await host.read(other, "/v1/hello"))
        let writes = try XCTUnwrap(hello["writes"] as? Int)
        func mark(_ read: Int) async throws {
            _ = try await host.write(other, "/v1/library/mark", body: body([
                "writes": read, "items": [["address": linked, "id": id, "version": 2, "kind": "edk2"]]]))
        }
        try await mark(writes - 1)
        now = try await state()
        XCTAssertEqual(now, "edited", "written on after the publish read it")
        let entry = try await held()["library_entry"] as? [String: Any]
        XCTAssertEqual(entry?["version"] as? Int, 2, "on the version the publish made")
        try await mark(writes)
        now = try await state()
        XCTAssertEqual(now, "entry", "the publish took the write")
    }

    /// Its group is the module's own: writing it is no edit, and takes no text.
    func testAGroupIsNoEdit() async throws {
        try await open()
        _ = try await host.write(other, "/v1/set/group", body: body([
            "name": "Guids", "description": "GUID helpers", "functions": [linked]]))
        let now = try await state()
        XCTAssertEqual(now, "entry")
    }

    /// F10: a merge names the function by `into`, and changes its body. The link
    /// alone has no text, so the entry's is taken, and the function is edited.
    func testABodyThatChangedIsAnEditWithTheEntrysText() async throws {
        try await open()
        let candidates = try await rows(other)
        let from = try XCTUnwrap(candidates.first {
            $0["entry"] as? String != linked && $0["library_entry"] == nil && ($0["size"] as? Int ?? 0) > 8
                && $0["thunk"] as? Bool != true
        }?["entry"] as? String)
        let before = candidates.first { $0["entry"] as? String == linked }?["size"] as? Int ?? 0
        _ = try await host.write(other, "/v1/merge/functions", body: body(["into": linked, "from": from]))
        let after = try await rows(other).first { $0["entry"] as? String == linked }?["size"] as? Int ?? 0
        XCTAssertGreaterThan(after, before)
        let now = try await state()
        XCTAssertEqual(now, "edited")
        let plate = try await ownPlate()
        XCTAssertEqual(plate, Self.plate)

        // That body is not the entry's: the publish offers the entry nothing, and
        // stores the function as the module's own.
        let dry = try json(await host.preview(other))
        XCTAssertEqual((dry["library_unlinked"] as? [[String: Any]])?.map { $0["address"] as? String }, [linked], "\(dry)")
        XCTAssertNil(dry["library_refused"])
        let still = try await state()
        XCTAssertEqual(still, "edited", "a dry run settles nothing")
        let published = try await host.publish(other, by: "agent")
        XCTAssertEqual(published.warnings, [])
        XCTAssertEqual(published.libraryUnlinked.map(\.address), [linked])
        XCTAssertEqual(published.libraryUnlinked.first?.name, "CopyGuid")
        XCTAssertEqual(published.libraryUnlinked.first?.version, 1)
        let own = try await state()
        XCTAssertNil(own, "the module's own in the project too")
        let kept = try await ownPlate()
        XCTAssertEqual(kept, Self.plate)
        XCTAssertEqual(published.library?.updated.map(\.id) ?? [], [], "\(String(describing: published.library))")
        XCTAssertEqual(try store.libraryIndex().entries[id]?.version, 1)
        let manifest = try XCTUnwrap(try store.analysis(module: other))
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: try store.object(manifest.artifact.sha256))
        let stored = try XCTUnwrap(artifact.functions.first { $0.entry == CodeAddress(hex: linked) })
        XCTAssertNil(stored.registryNumber)
        XCTAssertEqual(stored.name, "CopyGuid")
        let again = try await host.publish(other, by: "agent")
        XCTAssertEqual(again.libraryUnlinked, [])
        XCTAssertEqual(again.manifest.reading?.rev, published.manifest.reading?.rev, "nothing is left to settle")
    }

    /// F8 and M4: the entry taken out of the registry leaves its text with the
    /// module's function at the next publish.
    func testAPublishReleasesALinkWhoseEntryWasTakenOut() async throws {
        try await open()
        _ = try await host.publish(other, by: "agent")
        _ = try await store.changeLibrary(.init(action: .takeOut, id: id, reason: "test"), by: "test",
                                          module: reviewed, dryRun: false)
        // A module that only holds links has no review of its own to settle for.
        _ = try await host.write(other, "/v1/set/description", body: body(["text": "# Other\n\nA module."]))
        let published = try await host.publish(other, by: "agent")
        XCTAssertEqual(published.warnings, [])
        XCTAssertEqual(published.libraryUnlinked.map(\.address), [linked])
        let now = try await state()
        XCTAssertNil(now)
        let plate = try await ownPlate()
        XCTAssertEqual(plate, Self.plate)
    }

    /// D2: a decline takes its callers' links off in the same write, or nothing.
    func testADeclineUnlinksItsCallersInOneWrite() async throws {
        try await open()
        let entry = try JSONSerialization.jsonObject(with: try store.object(XCTUnwrap(store.libraryIndex().entries[id]).entry))
        let callee = try await anotherFunction()
        func decline(_ unlink: [String: Any]) async throws {
            _ = try await host.write(other, "/v1/library/decline", body: body([
                "address": callee, "id": "ab-12", "unlink": [unlink]]))
        }
        do {
            try await decline(["address": linked, "id": id, "version": 1])
            XCTFail("the program holds no text for it, and the call brought none")
        } catch {}
        var facts = try await host.identity(other, index: try store.libraryIndex()).facts
        XCTAssertEqual(facts.functions.first { $0.address == callee }?.declined, [])
        XCTAssertNotNil(facts.functions.first { $0.address == linked }?.mark)
        try await decline(["address": linked, "id": id, "version": 1, "entry": entry])
        facts = try await host.identity(other, index: try store.libraryIndex()).facts
        XCTAssertEqual(facts.functions.first { $0.address == callee }?.declined, ["ab-12"])
        XCTAssertNil(facts.functions.first { $0.address == linked }?.mark)
        let plate = try await ownPlate()
        XCTAssertEqual(plate, Self.plate)
    }

    /// §7.4, D1 and F14: a body the review wrote on links all the same. Its text
    /// stays and is announced, a write waits for the review's word on it, and
    /// `library_candidate` offers it.
    func testALinkOverAReviewsTextWaitsForTheReviewsWord() async throws {
        try await open()
        _ = try await host.library(other, .init(action: .decline, address: linked, id: id))
        let comment = try body(["address": linked, "kind": "pre", "text": "A step of this review."])
        _ = try await host.write(other, "/v1/set/comment", body: comment)
        func refused(_ what: String, saying: String, _ call: () async throws -> Void) async {
            do {
                try await call()
                XCTFail("\(what) is not refused")
            } catch {
                XCTAssertTrue("\(error)".contains(saying) && (error as? GhidraHostError)?.status == 409, "\(error)")
            }
        }
        // Declined, a link by name is the review's change of mind, and its text the question.
        await refused("a link over text", saying: "take_text") {
            _ = try await host.library(other, .init(action: .apply, address: linked, id: id))
        }
        // As a publish or an open links it: the owner's own call.
        let entry = try JSONSerialization.jsonObject(with: store.object(XCTUnwrap(store.libraryIndex().entries[id]).entry))
        _ = try await host.write(other, "/v1/library/apply", body: body([
            "items": [["address": linked, "id": id, "version": 1, "entry": entry, "mode": "link"]]]), byHost: true)
        let status = try json(await host.library(other, .init(action: .status)))
        let row = (status["applied"] as? [[String: Any]])?.first { $0["address"] as? String == linked }
        XCTAssertEqual(row?["own_text"] as? Bool, true, "\(status)")
        await refused("a write on it", saying: "older text") {
            _ = try await host.write(other, "/v1/set/comment", body: comment)
        }
        _ = try await host.library(other, .init(action: .candidate, candidates: [.init(address: linked, kind: "edk2")]))
        var now = try await state()
        XCTAssertEqual(now, "edited")
        await refused("an edit linked over", saying: "take_text") {
            _ = try await host.library(other, .init(action: .apply, address: linked))
        }
        await refused("an offered text offered again", saying: "no candidate") {
            _ = try await host.library(other, .init(action: .candidate, candidates: [.init(address: linked, kind: "edk2")]))
        }
        let plain = try json(await host.library(other, .init(action: .apply)))
        XCTAssertEqual((plain["results"] as? [Any])?.count, 0)
        now = try await state()
        XCTAssertEqual(now, "edited", "an apply of every match leaves the edit")
        let published = try await host.publish(other, by: "agent")
        XCTAssertEqual(published.library?.updated.map(\.id), [id], "\(String(describing: published.library))")
        now = try await state()
        XCTAssertEqual(now, "entry")
    }

    /// With no text of a review there is nothing to offer: no candidate.
    func testALinkAloneIsNoCandidate() async throws {
        try await open()
        do {
            _ = try await host.library(other, .init(action: .candidate, candidates: [.init(address: linked, kind: "edk2")]))
            XCTFail("a bare link was proposed")
        } catch {
            XCTAssertTrue("\(error)".contains("no candidate") && "\(error)".contains(id), "\(error)")
        }
        let now = try await state()
        XCTAssertEqual(now, "entry")
    }

    /// F12: the link and its edit go to the entry the split made.
    func testAnEditMovesToTheEntryThatHoldsTheBodyNow() async throws {
        try await open()
        _ = try await host.write(other, "/v1/set/comment", body: body([
            "address": linked, "kind": "eol", "text": "A step of this review."]))
        _ = try await host.write(other, "/v1/library/release", body: body([
            "items": [["address": linked, "to": "cd-34", "version": 1, "kind": "edk2"]]]))
        let entry = try await held()["library_entry"] as? [String: Any]
        XCTAssertEqual(entry?["state"] as? String, "edited")
        XCTAssertEqual(entry?["id"] as? String, "cd-34")
    }

    /// M4 where the entry was renamed and its name is another function's here:
    /// the text comes over, and the function keeps the name it has.
    func testTheEntrysTextComesWithoutANameThatIsTaken() async throws {
        try await open()
        let holder = try await anotherFunction()
        _ = try await host.write(other, "/v1/rename/function", body: body(["address": holder, "name": "CopyGuidEx", "by": "agent"]))
        var entry = try json(store.object(XCTUnwrap(store.libraryIndex().entries[id]).entry))
        entry["name"] = "CopyGuidEx"
        entry["signature"] = (entry["signature"] as? String)?.replacingOccurrences(of: "CopyGuid(", with: "CopyGuidEx(")
        let answer = try json(await host.write(other, "/v1/library/release", body: body([
            "items": [["address": linked, "id": id, "version": 2, "entry": entry]]])))
        XCTAssertNil((answer["items"] as? [[String: Any]])?.first?["error"], "\(answer)")
        let now = try await held()
        XCTAssertNil(now["library_entry"])
        XCTAssertEqual(now["name"] as? String, "CopyGuid")
        XCTAssertEqual(now["plate"] as? String, Self.plate)
    }

    private func anotherFunction() async throws -> String {
        let all = try await rows(other)
        return try XCTUnwrap(all.first {
            $0["entry"] as? String != linked && $0["library_entry"] == nil && ($0["size"] as? Int ?? 0) > 8
                && $0["thunk"] as? Bool != true
        }?["entry"] as? String)
    }

    /// F10: a datum over a function's bytes cuts its body, and the address the
    /// call named is then in no function: at its end, and inside it, where the
    /// body keeps its first and last address.
    func testADatumAtTheEndOfTheBodyIsAnEdit() async throws { try await cut(at: 24) }

    func testADatumInsideTheBodyIsAnEdit() async throws { try await cut(at: 10) }

    private func cut(at offset: UInt64) async throws {
        try await open()
        let start = try XCTUnwrap(CodeAddress(hex: linked)).value
        _ = try await host.write(other, "/v1/set/data", body: body([
            "address": "0x" + String(start + offset, radix: 16), "type": "byte", "clear_code": true]))
        let now = try await state()
        XCTAssertEqual(now, "edited")
        let plate = try await ownPlate()
        XCTAssertEqual(plate, Self.plate)
    }

    /// F6 and M4: a declined link leaves the entry's text as the module's own.
    func testADeclinedLinkKeepsTheText() async throws {
        try await open()
        let answer = try json(await host.library(other, .init(action: .decline, address: linked, id: id)))
        XCTAssertEqual(answer["text"] as? String, "taken from the entry", "\(answer)")
        let function = try await held()
        XCTAssertNil(function["library_entry"])
        XCTAssertEqual(function["plate"] as? String, Self.plate)
        XCTAssertEqual(function["name"] as? String, "CopyGuid")
        let facts = try await host.identity(other, index: try store.libraryIndex()).facts
        let fact = facts.functions.first { $0.address == linked }
        XCTAssertNil(fact?.mark)
        XCTAssertEqual(fact?.declined, [id])
    }

    /// F11: a function made again where one was deleted has no state of the old one.
    func testADeletedFunctionLeavesNoState() async throws {
        try await open()
        _ = try await host.library(other, .init(action: .decline, address: linked, id: id))
        _ = try await host.write(other, "/v1/delete/function", body: body(["address": linked]))
        _ = try await host.write(other, "/v1/create/function", body: body(["address": linked]))
        let facts = try await host.identity(other, index: try store.libraryIndex()).facts
        let fact = try XCTUnwrap(facts.functions.first { $0.address == linked })
        XCTAssertEqual(fact.declined, [])
        XCTAssertNil(fact.mark)
    }
}
