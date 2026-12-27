import Foundation
import XCTest
@testable import CodeAnalysis

/// TOOL_CONTRACTS §7.5, "The reasons of an entry's name and signature are the
/// entry's" (issue 69ce33b4): a module that only linked the entry offered the
/// link's words over the evidence.
final class LibraryEntryReasonsTests: XCTestCase {
    private let link = "library registry entry 12-864848abf1fcb887-77b3dc2bbee486da"

    private func entry(name: String = "SetMem", signature: String = "VOID *SetMem(VOID *Buffer)", plate: String = "Fills.",
                       nameReason: String?, signatureReason: String?) -> Data {
        var function: [String: Any] = ["c": "VOID *SetMem(VOID *Buffer)\n{\n}\n"]
        function["name_reason"] = nameReason
        function["signature_reason"] = signatureReason
        return try! JSONSerialization.data(withJSONObject: ["name": name, "signature": signature, "plate": plate, "function": function],
                                           options: .sortedKeys)
    }

    private func reasons(_ entry: Data) -> [String?] {
        let fields = LibraryProposal.reviewFields(entry)
        return [fields["name_reason"] as? String, fields["signature_reason"] as? String]
    }

    func testALinksWordsAndNoWordsLeaveTheEntrysReasons() {
        let held = entry(nameReason: "same code as EDK2", signatureReason: "two callers pass it")
        for words in [link, link + " (was FUN_00002e30)", "no longer a library function: " + link, nil] {
            let offered = LibraryProposal.keepingReasons(entry(plate: "Fills a buffer.", nameReason: words, signatureReason: words), in: held)
            XCTAssertEqual(reasons(offered), ["same code as EDK2", "two callers pass it"], words ?? "none")
            XCTAssertEqual(LibraryProposal.changedFields(from: held, to: offered), ["plate"])
        }
    }

    func testAModulesOwnReasonReplacesAndIsNamed() {
        let held = entry(nameReason: "same code as EDK2", signatureReason: "two callers pass it")
        let offered = LibraryProposal.keepingReasons(
            entry(plate: "Fills a buffer.", nameReason: link, signatureReason: "SetMem.c:42"), in: held)
        XCTAssertEqual(reasons(offered), ["same code as EDK2", "SetMem.c:42"])
        XCTAssertEqual(LibraryProposal.changedFields(from: held, to: offered), ["function", "plate", "signature_reason"])
    }

    func testAReasonGoesWithTheNameItWasGivenFor() {
        let held = entry(nameReason: "same code as EDK2", signatureReason: "two callers pass it")
        let offered = LibraryProposal.keepingReasons(entry(name: "ZeroMem", nameReason: link, signatureReason: link), in: held)
        XCTAssertEqual(reasons(offered), [nil, "two callers pass it"])
        XCTAssertTrue(LibraryProposal.changedFields(from: held, to: offered).contains("name_reason"))
    }

    func testALinksWordsEnterNoNewEntryAndRepairNone() {
        XCTAssertEqual(reasons(LibraryProposal.keepingReasons(entry(nameReason: link, signatureReason: "SetMem.c:42"), in: nil)),
                       [nil, "SetMem.c:42"])
        let lost = entry(nameReason: link, signatureReason: nil)
        XCTAssertEqual(reasons(LibraryProposal.keepingReasons(entry(nameReason: link, signatureReason: nil), in: lost)), [nil, nil])
    }

    func testAnAdditionLeavesAReasonTheEntryHas() {
        let held = entry(nameReason: "same code as EDK2", signatureReason: nil)
        let kept = LibraryProposal.keepingReasons(entry(nameReason: "my own", signatureReason: "SetMem.c:42"), in: held, overOwn: true)
        XCTAssertEqual(reasons(kept), ["same code as EDK2", "SetMem.c:42"])
        let renamed = LibraryProposal.keepingReasons(entry(signature: "VOID *SetMem(VOID *B, UINTN N)", nameReason: link, signatureReason: "new"),
                                                     in: held, overOwn: true)
        XCTAssertEqual(reasons(renamed), ["same code as EDK2", "new"])
    }

    /// Through the store's one door: an addition, then the same review with a reason alone.
    func testTheStoreKeepsTheReasonsAndSaysWhatItDropped() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ContentStore(root: root)
        let body = LibraryBody(size: 40, full: "0123456789abcdef", specific: "fedcba9876543210")
        func put(_ entry: Data, _ module: String, base: Int?) throws -> LibraryWriteResult {
            try store.putCodedEntries(module: SHA256Digest(data: Data(module.utf8)), rev: 1, by: "agent", proposals: [
                LibraryProposal(body: body, name: "SetMem", kind: "edk2", address: "0x1000", entry: entry,
                                basedOn: base == nil ? nil : body.key, base: base)])
        }
        func stored() throws -> [String?] {
            try reasons(store.object(XCTUnwrap(store.libraryIndex().entry(for: body)).1.entry))
        }
        _ = try put(entry(plate: "", nameReason: "same code as EDK2", signatureReason: nil), "first", base: nil)
        let added = try put(entry(plate: "Fills.", nameReason: "my own", signatureReason: nil), "second", base: 1)
        XCTAssertEqual(added.updated.first?.dropped, ["name_reason"], "\(added)")
        XCTAssertEqual(try stored(), ["same code as EDK2", nil])
        let alone = try put(entry(plate: "Fills.", nameReason: "same code as EDK2", signatureReason: "SetMem.c:42"), "third", base: 2)
        XCTAssertEqual(alone.unchanged.first?.dropped, ["signature_reason"], "\(alone)")
        XCTAssertEqual(try stored(), ["same code as EDK2", nil])
    }

    func testNamingAPlaceholderParameterKeepsTheSignaturesReason() throws {
        func with(_ data: Data, _ name: String) throws -> Data {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            object["params"] = [["name": name, "type": "VOID *", "storage": "RCX:8"]]
            return try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        }
        let held = try with(entry(signature: "VOID *SetMem(VOID *param_1)", nameReason: "a", signatureReason: "two callers pass it"), "param_1")
        let named = try with(entry(signature: "VOID *SetMem(VOID *Buffer)", nameReason: link, signatureReason: link), "Buffer")
        XCTAssertEqual(reasons(LibraryProposal.keepingReasons(named, in: held)), ["a", "two callers pass it"])
        XCTAssertTrue(LibraryProposal.onlyAdds(to: held, offered: named))
    }

    /// Two entries of one body: the one the review was made on is compared.
    func testAnOfferIsHeldAgainstTheEntryItWasMadeOn() {
        let body = LibraryBody(size: 40, full: "0123456789abcdef", specific: "fedcba9876543210")
        let source = LibrarySource(module: SHA256Digest(data: Data("m".utf8)), address: "0x1000", rev: 1, by: "agent")
        var index = LibraryIndex()
        for name in ["First", "Second"] {
            index.entries[name] = LibraryIndexEntry(version: 1, entry: SHA256Digest(data: Data(name.utf8)), name: name, kind: "edk2",
                                                    source: source, variants: [])
            index.hold(body.key, by: name)
        }
        func offer(_ name: String, basedOn: String?) -> LibraryProposal {
            LibraryProposal(body: body, name: name, kind: "edk2", address: "0x1000", entry: Data(), basedOn: basedOn)
        }
        XCTAssertEqual(index.held(for: offer("Renamed", basedOn: "Second"))?.name, "Second")
        XCTAssertEqual(index.held(for: offer("Second", basedOn: nil))?.name, "Second")
        XCTAssertEqual(index.held(for: offer("Other", basedOn: nil))?.name, "First")
    }

    func testANewReasonAloneIsNoOtherReviewAndIsTold() {
        let held = entry(nameReason: "a", signatureReason: nil)
        XCTAssertEqual(LibraryProposal.reasonsAlone(entry(nameReason: "a", signatureReason: "c"), in: held), ["signature_reason"])
        XCTAssertNil(LibraryProposal.reasonsAlone(entry(nameReason: link, signatureReason: nil), in: held))
        XCTAssertTrue(LibraryProposal.sameReview(entry(nameReason: "a", signatureReason: nil), entry(nameReason: "b", signatureReason: "c")))
    }
}
