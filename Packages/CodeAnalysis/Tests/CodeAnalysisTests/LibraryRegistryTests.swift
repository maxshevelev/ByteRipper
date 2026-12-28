import Foundation
import XCTest
@testable import CodeAnalysis

/// The library registry in the store (`Design/LIBRARY_REGISTRY_PLAN.md`): one
/// entry per body, improved in place by a review made on its current version
/// from any module, a conflict for any other review, taken only with a
/// reason, and every version's object kept by collection.
final class LibraryRegistryTests: XCTestCase {
    private var directory: URL!
    private var store: ContentStore!
    private let first = SHA256Digest(data: Data("AmdSocFp6CznPei".utf8))
    private let second = SHA256Digest(data: Data("AmdSocFp6RnPei".utf8))

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibraryRegistryTests-\(UUID().uuidString)", isDirectory: true)
        store = try ContentStore(root: directory)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private let body = LibraryBody(size: 0x15, full: "00112233445566aa", specific: "0123456789abcdef")

    private func proposal(_ name: String, plate: String = "EDK2 BaseMemoryLib SetMem", kind: String = "edk2",
                          body: LibraryBody? = nil, address: String = "0x9A91116", base: Int? = nil) -> LibraryProposal {
        let entry: [String: Any] = ["schema": 1, "name": name, "kind": kind, "plate": plate]
        let data = try! JSONSerialization.data(withJSONObject: entry, options: .sortedKeys)
        return LibraryProposal(body: body ?? self.body, name: name, kind: kind, address: address, entry: data,
                               basedOn: base == nil ? nil : (body ?? self.body).key, base: base)
    }

    func testANewBodyIsAnEntryAndTheSameReviewIsNoChange() throws {
        let added = try store.putCodedEntries(module: first, rev: 33, by: "agent", proposals: [proposal("SetMem")])
        XCTAssertEqual(added.added.map(\.name), ["SetMem"])
        let index = try store.libraryIndex()
        let (id, entry) = try XCTUnwrap(index.entry(for: body))
        XCTAssertEqual(id, body.key)
        XCTAssertEqual(entry.version, 1)
        XCTAssertEqual(entry.source, LibrarySource(module: first, address: "0x9A91116", rev: 33, by: "agent"))
        XCTAssertEqual(entry.variants.map(\.body), [body])
        XCTAssertEqual(entry.variants.map(\.module), [first])
        XCTAssertTrue(store.hasObject(entry.entry))

        let again = try store.putCodedEntries(module: second, rev: 4, by: "agent", proposals: [proposal("SetMem")])
        XCTAssertEqual(again.unchanged.map(\.name), ["SetMem"], "the same review from another module is the same entry")
        XCTAssertTrue(again.conflicts.isEmpty)
        XCTAssertEqual(try store.libraryIndex(), index)
    }

    /// An update says what it changes, in a dry run too: a recorded function
    /// reads apart from a change of the text.
    func testAnUpdateNamesTheFieldsItChanges() throws {
        try store.putCodedEntries(module: first, rev: 33, by: "agent", proposals: [proposal("SetMem")])
        let text = try store.putCodedEntries(module: second, rev: 4, by: "agent",
                                               proposals: [proposal("SetMem", plate: "better", base: 1)], dryRun: true)
        XCTAssertEqual(text.conflicts.first?.changed, ["plate"])
        let told = try store.putCodedEntries(module: second, rev: 4, by: "agent",
                                               proposals: [proposal("SetMem", plate: "better", base: 1)],
                                               take: .all("the plate was wrong"), dryRun: true)
        XCTAssertEqual(told.updated.first?.changed, ["plate"])

        var offered = proposal("SetMem")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: offered.entry) as? [String: Any])
        object["function"] = ["name": "SetMem", "c": "void SetMem(void) {}"]
        offered.entry = try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        let recorded = try store.putCodedEntries(module: second, rev: 4, by: "agent", proposals: [offered], dryRun: true)
        XCTAssertEqual(recorded.updated.first?.changed, ["function"])
        XCTAssertEqual(recorded.updated.first?.version, 1)
    }

    /// Replacing what an entry says is refused on any version, naming who wrote
    /// it; only an administrator's decision takes it, and the history keeps why.
    func testAReplacementIsRefusedWithItsSourceWhateverVersionItWasMadeOn() throws {
        let first = try store.putCodedEntries(module: self.first, rev: 1, by: "agent", proposals: [
            proposal("SetMem", plate: "p", base: nil)])
        let id = try XCTUnwrap(first.added.first?.id)
        XCTAssertEqual(first.added.first?.module, self.first)
        XCTAssertNil(first.added.first?.reason)
        for (module, base) in [(self.first, 1), (second, 1), (second, nil as Int?)] {
            let moved = proposal("SetMem", plate: "another text", base: base)
            let index = try store.libraryIndex()
            let refused = try store.putCodedEntries(module: module, rev: 2, by: "agent", proposals: [moved])
            XCTAssertEqual(refused.conflicts.map(\.id), [id])
            XCTAssertEqual(refused.conflicts.first?.heldBy.module, self.first)
            XCTAssertEqual(refused.conflicts.first?.changed, ["plate"])
            XCTAssertTrue(refused.updated.isEmpty)
            XCTAssertEqual(try store.libraryIndex(), index, "nothing moved")
            let said = try XCTUnwrap(LibraryRefusal.refusal(LibraryRefusal.rows(of: refused)))
            XCTAssertTrue(said.contains(self.first.hex) && said.contains("take_text"), said)
        }
        // A reason a review gives does not take it: it is no decision.
        let told = try store.putCodedEntries(module: second, rev: 2, by: "agent",
                                               proposals: [proposal("SetMem", plate: "another text", base: 1)],
                                               take: .none, dryRun: true)
        XCTAssertEqual(told.conflicts.map(\.id), [id])
        // The administrator's decision does, and says why.
        let taken = try store.putCodedEntries(module: second, rev: 2, by: "agent",
                                                proposals: [proposal("SetMem", plate: "another text", base: 1)],
                                                take: .all("the plate described another function"))
        XCTAssertEqual(taken.updated.map(\.reason), ["the plate described another function"])
        XCTAssertEqual(try store.libraryHistory(id: id)?.versions.last?.source.module, second)
    }

    private func review(_ fields: [String: Any]) throws -> Data {
        var object: [String: Any] = [
            "schema": 1, "kind": "edk2", "name": "SetMem", "calling_convention": "__cdecl", "return_type": "void",
            "signature": "void SetMem(UINT8 *param_1, UINTN Length)", "plate": "",
            "params": [["ordinal": 0, "storage": "Stack[0x4]:4", "name": "param_1", "type": "UINT8 *"],
                       ["ordinal": 1, "storage": "Stack[0x8]:4", "name": "Length", "type": "UINTN"]],
            "locals": [["storage": "EAX:4", "first_use": "0x4", "name": "uVar1", "type": "undefined4"],
                       ["storage": "ECX:4", "first_use": "0x8", "name": "Index", "type": "UINTN"]],
            "comments": [["offset": "0x0", "kind": "pre", "text": "the first step"]]
        ]
        for (key, value) in fields { object[key] = value }
        return try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
    }

    /// What adds to an entry and what replaces it, field by field.
    func testAnAdditionIsWhatStandsWhereTheEntrySaidNothing() throws {
        let held = try review([:])
        let added: [(String, [String: Any])] = [
            ("the same", [:]),
            ("a plate where none was", ["plate": "what it does"]),
            ("another comment", ["comments": [["offset": "0x0", "kind": "pre", "text": "the first step"],
                                              ["offset": "0x4", "kind": "eol", "text": "a remark"]]]),
            ("a parameter's name for a placeholder", [
                "signature": "void SetMem(UINT8 *Buffer, UINTN Length)",
                "params": [["ordinal": 0, "storage": "Stack[0x4]:4", "name": "Buffer", "type": "UINT8 *"],
                           ["ordinal": 1, "storage": "Stack[0x8]:4", "name": "Length", "type": "UINTN"]]]),
            ("a local's name and type for placeholders", [
                "locals": [["storage": "EAX:4", "first_use": "0x4", "name": "Count", "type": "UINT32"],
                           ["storage": "ECX:4", "first_use": "0x8", "name": "Index", "type": "UINTN"]]])
        ]
        for (what, fields) in added {
            XCTAssertTrue(LibraryProposal.onlyAdds(to: held, offered: try review(fields)), what)
        }
        let replaced: [(String, [String: Any])] = [
            ("the function's name", ["name": "FillBytes"]),
            ("the return type", ["return_type": "UINTN", "signature": "UINTN SetMem(UINT8 *param_1, UINTN Length)"]),
            ("the convention", ["calling_convention": "__stdcall"]),
            ("a written parameter's name", [
                "signature": "void SetMem(UINT8 *param_1, UINTN Count)",
                "params": [["ordinal": 0, "storage": "Stack[0x4]:4", "name": "param_1", "type": "UINT8 *"],
                           ["ordinal": 1, "storage": "Stack[0x8]:4", "name": "Count", "type": "UINTN"]]]),
            ("a parameter's type", [
                "signature": "void SetMem(VOID *param_1, UINTN Length)",
                "params": [["ordinal": 0, "storage": "Stack[0x4]:4", "name": "param_1", "type": "VOID *"],
                           ["ordinal": 1, "storage": "Stack[0x8]:4", "name": "Length", "type": "UINTN"]]]),
            ("a parameter added", [
                "signature": "void SetMem(UINT8 *param_1, UINTN Length, UINT8 Value)",
                "params": [["ordinal": 0, "storage": "Stack[0x4]:4", "name": "param_1", "type": "UINT8 *"],
                           ["ordinal": 1, "storage": "Stack[0x8]:4", "name": "Length", "type": "UINTN"],
                           ["ordinal": 2, "storage": "Stack[0xc]:1", "name": "Value", "type": "UINT8"]]]),
            ("a written comment changed", ["comments": [["offset": "0x0", "kind": "pre", "text": "another step"]]]),
            ("a written comment gone", ["comments": [[String: Any]]()]),
            ("a written local's name", [
                "locals": [["storage": "ECX:4", "first_use": "0x8", "name": "Counter", "type": "UINTN"]]]),
            ("a written local's type", [
                "locals": [["storage": "ECX:4", "first_use": "0x8", "name": "Index", "type": "UINT32"]]]),
            ("a written local gone", ["locals": [[String: Any]]()])
        ]
        for (what, fields) in replaced {
            XCTAssertFalse(LibraryProposal.onlyAdds(to: held, offered: try review(fields)), what)
        }
        XCTAssertFalse(LibraryProposal.onlyAdds(to: try review(["plate": "written"]), offered: try review(["plate": "other"])),
                       "a written plate")
        XCTAssertFalse(LibraryProposal.onlyAdds(to: try review(["plate": "written"]), offered: try review([:])),
                       "a written plate gone")
    }

    /// An addition is the entry's next version from any module, made on any
    /// version; the history names the module and what it added.
    func testAnAdditionIsTheNextVersionFromAnyModuleOnAnyVersion() throws {
        var offered = proposal("SetMem")
        offered.entry = try review([:])
        let id = try XCTUnwrap(try store.putCodedEntries(module: first, rev: 1, by: "agent", proposals: [offered]).added.first?.id)
        var adding = proposal("SetMem", base: 1)
        adding.entry = try review(["plate": "what it does"])
        let done = try store.putCodedEntries(module: second, rev: 1, by: "agent", proposals: [adding])
        XCTAssertEqual(done.updated.map(\.version), [2])
        XCTAssertEqual(done.updated.first?.module, second)
        XCTAssertEqual(done.updated.first?.reason, "added by this module: plate")
        // Made on version 1, with the entry at 2: what it adds still only adds.
        var late = proposal("SetMem", base: 1)
        late.entry = try review(["plate": "what it does", "comments": [
            ["offset": "0x0", "kind": "pre", "text": "the first step"], ["offset": "0x4", "kind": "eol", "text": "later"]]])
        let later = try store.putCodedEntries(module: first, rev: 2, by: "agent", proposals: [late],
                                                take: LibraryTake.none.with(entryReasons: [id: "the width is 4"]))
        XCTAssertEqual(later.updated.map(\.version), [3])
        XCTAssertEqual(later.updated.first?.reason, "the width is 4")
        XCTAssertEqual(try store.libraryHistory(id: id)?.versions.last?.reason, "the width is 4")
    }

    func testAPublishOfOtherBytesLeavesTheEntryAndARealHolderTeachesIt() throws {
        func bytes(_ made: LibraryProposal, _ value: String?) -> LibraryProposal {
            var made = made
            made.referenceBytes = value
            return made
        }
        // From before the exporter reported them.
        try store.putCodedEntries(module: first, rev: 1, by: "agent", proposals: [proposal("SetMem")])
        XCTAssertNil(try store.libraryIndex().entries[body.key]?.variants.first?.referenceBytes)
        // Another module does not teach it: it may be the one that differs.
        try store.putCodedEntries(module: second, rev: 1, by: "agent", proposals: [bytes(proposal("SetMem"), "bbbb")])
        XCTAssertNil(try store.libraryIndex().entries[body.key]?.variants.first?.referenceBytes)
        // The entry's own module does, with no version moving.
        let taught = try store.putCodedEntries(module: first, rev: 2, by: "agent", proposals: [bytes(proposal("SetMem"), "aaaa")])
        XCTAssertEqual(taught.unchanged.map(\.version), [1])
        XCTAssertEqual(try store.libraryIndex().entries[body.key]?.variants.first?.referenceBytes, "aaaa")
        // A linked function teaches with nothing else: no version, no review.
        try store.putCodedEntries(module: first, rev: 3, by: "agent", proposals: [{
            var only = proposal("SetMem", plate: "not a review")
            only.referenceBytes = "aaaa"
            only.teachesBytesOnly = true
            return only
        }()])
        XCTAssertEqual(try store.libraryIndex().entries[body.key]?.version, 1)
        // Now a change from other bytes goes nowhere.
        let other = try store.putCodedEntries(module: second, rev: 2, by: "agent",
                                                proposals: [bytes(proposal("SetMem", plate: "another GUID", base: 1), "bbbb")])
        XCTAssertEqual(other.notLibrary?.map(\.why), ["reference_bytes"])
        XCTAssertTrue(other.updated.isEmpty)
        XCTAssertEqual(try store.libraryIndex().entries[body.key]?.version, 1)
    }

    /// A module global of a shared type is no obstacle (issue 5b6ade08): the
    /// entry keeps the type, and another module's function is the entry's
    /// only where its global has the same. Untyped, it is refused by name.
    func testAGlobalOfASharedTypeEntersAndBindsOnlyWhereTheTypeIsTheSame() throws {
        func reading(_ type: String?, shared: Bool, data: [String]) -> LibraryProposal {
            var made = proposal("ReadServices")
            made.dataReferences = data
            made.callees = []
            made.globals = [LibraryGlobal(offset: "0x4", name: type == nil ? "DAT_00012340" : "gBS", type: type, shared: shared)]
            return made
        }
        // A data reference of the module's own still refuses a new body.
        let own = try store.putCodedEntries(module: first, rev: 1, by: "agent",
                                              proposals: [reading("MODULE_ONLY *", shared: false, data: ["0x4"])])
        XCTAssertEqual(own.notLibrary?.map(\.why), ["data"])

        let added = try store.putCodedEntries(module: first, rev: 2, by: "agent",
                                                proposals: [reading("EFI_BOOT_SERVICES *", shared: true, data: [])])
        XCTAssertEqual(added.added.map(\.name), ["ReadServices"])
        let index = try store.libraryIndex()
        XCTAssertEqual(index.entries[body.key]?.variants.first?.globals,
                       [LibraryGlobal(offset: "0x4", name: "gBS", type: "EFI_BOOT_SERVICES *")])

        let untyped = try store.putCodedEntries(module: second, rev: 1, by: "agent",
                                                  proposals: [reading(nil, shared: false, data: ["0x4"])])
        XCTAssertEqual(untyped.notLibrary?.map(\.why), ["global"])
        let why = try XCTUnwrap(LibraryRefusal.rows(of: untyped).first?.why)
        XCTAssertTrue(why.contains("DAT_00012340 here is untyped") && why.contains("EFI_BOOT_SERVICES *"), why)
        XCTAssertTrue(untyped.unchanged.isEmpty)

        let same = try store.putCodedEntries(module: second, rev: 2, by: "agent",
                                               proposals: [reading("EFI_BOOT_SERVICES *", shared: true, data: [])])
        XCTAssertEqual(same.unchanged.map(\.name), ["ReadServices"])

        // A reader binds a module's function the same way.
        func bound(_ globals: [LibraryGlobal]?) -> String? {
            LibraryView.entryID(body: body.key, mark: nil, external: false, thunk: false, referenceBytes: nil,
                                globals: globals, in: index)
        }
        XCTAssertEqual(bound([LibraryGlobal(offset: "0x4", name: "mBS", type: "EFI_BOOT_SERVICES *")]), body.key)
        XCTAssertNil(bound([LibraryGlobal(offset: "0x4", name: "DAT_1")]))
        XCTAssertNil(bound([LibraryGlobal(offset: "0x4", name: "gST", type: "EFI_SYSTEM_TABLE *")]))
        XCTAssertNil(bound(nil), "a function that says nothing of its globals is in doubt")
    }

    func testAGUIDGlobalUnderTheRegistrysNameEntersAndBindsOnlyUnderThatName() throws {
        let pcd = "11B34006-D85B-4D0A-A290-D5A571310EF7"
        let registry = GuidRegistry(entries: [
            pcd: GuidEntry(name: "gEfiPcdProtocolGuid", kind: .protocol,
                           source: .edk2(tag: "edk2-stable202405", file: "MdePkg/MdePkg.dec"), at: "2026-11-25"),
            "D2B2B828-0826-48A7-B3DF-983C006024F0": GuidEntry(
                name: "gEfiStatusCodeRuntimeProtocolGuid", kind: .protocol,
                source: .edk2(tag: "edk2-stable202405", file: "MdePkg/MdePkg.dec"), at: "2026-11-25"),
        ])
        func reading(_ name: String, guid: String = pcd, address: String = "0x7850") -> LibraryProposal {
            var made = proposal("GetPiPcdProtocol")
            made.dataReferences = ["0x20"]
            made.callees = []
            made.globals = [LibraryGlobal(offset: "0x20", name: name, type: "EFI_GUID", shared: false,
                                          address: address, guid: guid)]
            return made.admittingGuids(registry)
        }
        // Another name than the registry's: still a data reference, and the
        // refusal names the datum and what the registry calls it.
        let misnamed = try store.putCodedEntries(module: first, rev: 1, by: "agent",
                                                   proposals: [reading("PcdProtocolGuid")])
        XCTAssertEqual(misnamed.notLibrary?.map(\.why), ["data"])
        let said = try XCTUnwrap(LibraryRefusal.rows(of: misnamed).first?.why)
        XCTAssertTrue(said.contains("0x7850 PcdProtocolGuid (EFI_GUID) at +0x20"), said)
        XCTAssertTrue(said.contains("names \(pcd) gEfiPcdProtocolGuid"), said)
        XCTAssertFalse(said.contains(": 0x20"), said)

        let added = try store.putCodedEntries(module: first, rev: 2, by: "agent",
                                                proposals: [reading("gEfiPcdProtocolGuid")])
        XCTAssertEqual(added.added.map(\.name), ["GetPiPcdProtocol"])
        let index = try store.libraryIndex()
        XCTAssertEqual(index.entries[body.key]?.variants.first?.globals,
                       [LibraryGlobal(offset: "0x20", name: "gEfiPcdProtocolGuid", type: "EFI_GUID", guid: pcd)])

        // The same GUID elsewhere in another module links.
        let same = try store.putCodedEntries(module: second, rev: 1, by: "agent",
                                               proposals: [reading("gEfiPcdProtocolGuid", address: "0x9990")])
        XCTAssertEqual(same.unchanged.map(\.name), ["GetPiPcdProtocol"])

        // Another GUID under its own registry name is another function.
        let other = try store.putCodedEntries(module: second, rev: 2, by: "agent", proposals: [
            reading("gEfiStatusCodeRuntimeProtocolGuid", guid: "D2B2B828-0826-48A7-B3DF-983C006024F0")])
        XCTAssertEqual(other.notLibrary?.map(\.why), ["global"])
        let why = try XCTUnwrap(LibraryRefusal.rows(of: other).first?.why)
        XCTAssertTrue(why.contains("reads GUID gEfiPcdProtocolGuid (\(pcd)) at +0x20")
                      && why.contains("gEfiStatusCodeRuntimeProtocolGuid"), why)

        func bound(_ globals: [LibraryGlobal]?) -> String? {
            LibraryView.entryID(body: body.key, mark: nil, external: false, thunk: false, referenceBytes: nil,
                                globals: globals, in: index)
        }
        XCTAssertEqual(bound([LibraryGlobal(offset: "0x20", name: "gEfiPcdProtocolGuid", type: "EFI_GUID", guid: pcd)]),
                       body.key)
        XCTAssertNil(bound([LibraryGlobal(offset: "0x20", name: "gOtherGuid", type: "EFI_GUID", guid: pcd)]))
        XCTAssertNil(bound([LibraryGlobal(offset: "0x20", name: "gEfiPcdProtocolGuid", type: "EFI_GUID",
                                          guid: "D2B2B828-0826-48A7-B3DF-983C006024F0")]))
    }

    func testAStringAnAmdBodyReadsEntersUncitedAndLinksOnlyWithTheSameBytes() throws {
        // "AmdS3Lib table Signature check fail" and a one-letter change of it.
        let message = Data("AmdS3Lib table Signature check fail\0".utf8).map { String(format: "%02x", $0) }.joined()
        let changed = Data("AmdS3Lib table Signature check FAIL\0".utf8).map { String(format: "%02x", $0) }.joined()
        func reading(_ text: String, kind: String = "amd", address: String = "0xD790") -> LibraryProposal {
            var made = proposal("AmdS3SaveTableCheck", kind: kind)
            made.dataReferences = ["0x1A"]
            made.callees = []
            made.globals = [LibraryGlobal(offset: "0x1A", name: "s_AmdS3Lib_table_Signature", type: "char[36]",
                                          shared: false, address: address, text: text)]
            return made.admittingStrings()
        }
        // An edk2 body's string still needs its citation.
        let edk2 = try store.putCodedEntries(module: first, rev: 1, by: "agent",
                                               proposals: [reading(message, kind: "edk2")])
        XCTAssertEqual(edk2.notLibrary?.map(\.why), ["data"])
        let said = try XCTUnwrap(LibraryRefusal.rows(of: edk2).first?.why)
        XCTAssertTrue(said.contains("no citation covers") && said.contains("ghidra_library_cite"), said)

        let added = try store.putCodedEntries(module: first, rev: 2, by: "agent", proposals: [reading(message)])
        XCTAssertEqual(added.added.map(\.name), ["AmdS3SaveTableCheck"])
        XCTAssertNil(added.notLibrary)
        let index = try store.libraryIndex()
        XCTAssertNil(index.sources?[body.key], "no citation was needed")
        XCTAssertEqual(index.entries[body.key]?.variants.first?.globals,
                       [LibraryGlobal(offset: "0x1A", name: "s_AmdS3Lib_table_Signature", type: "char[36]", text: message)])

        // The same string elsewhere in another module links.
        let same = try store.putCodedEntries(module: second, rev: 1, by: "agent",
                                               proposals: [reading(message, address: "0xE010")])
        XCTAssertEqual(same.unchanged.map(\.name), ["AmdS3SaveTableCheck"])

        // Other bytes are another function.
        let other = try store.putCodedEntries(module: second, rev: 2, by: "agent", proposals: [reading(changed)])
        XCTAssertEqual(other.notLibrary?.map(\.why), ["global"])
        let why = try XCTUnwrap(LibraryRefusal.rows(of: other).first?.why)
        XCTAssertTrue(why.contains("\"AmdS3Lib table Signature check fail\"") && why.contains("byte for byte"), why)

        func bound(_ globals: [LibraryGlobal]?) -> String? {
            LibraryView.entryID(body: body.key, mark: nil, external: false, thunk: false, referenceBytes: nil,
                                globals: globals, in: index)
        }
        XCTAssertEqual(bound([LibraryGlobal(offset: "0x1A", text: message)]), body.key)
        XCTAssertNil(bound([LibraryGlobal(offset: "0x1A", text: changed)]))
        XCTAssertNil(bound([LibraryGlobal(offset: "0x1A", name: "DAT_1")]))
        XCTAssertNil(bound(nil))
    }

    func testADataRefusalNamesTheDatumNotTheInstructionOffset() {
        var result = LibraryWriteResult()
        result.notLibrary = [.init(
            address: "0x1D98", name: "GetHobList", body: "k", why: "data", data: ["0x4", "0x30"],
            globals: [LibraryGlobal(offset: "0x4", name: "mHobList", type: "void *", shared: false, address: "0x8F50")])]
        let why = LibraryRefusal.rows(of: result).first?.why ?? ""
        XCTAssertTrue(why.contains("0x8F50 mHobList (void *) at +0x4, a datum at +0x30"), why)
    }

    func testAReasonIsForAnEntryThePublishMoves() throws {
        let module = SHA256Digest(data: Data("a".utf8))
        let first = try store.putCodedEntries(module: module, rev: 1, by: "agent", proposals: [
            proposal("SetMem", plate: "p", base: nil)])
        let id = try XCTUnwrap(first.added.first?.id)
        func put(_ plate: String, base: Int?, _ reasons: [String: String]) throws {
            try store.putCodedEntries(module: module, rev: 2, by: "agent",
                                        proposals: [proposal("SetMem", plate: plate, base: base)],
                                        take: LibraryTake.none.with(entryReasons: reasons))
        }
        XCTAssertThrowsError(try put("p", base: 1, [id: "nothing moves"])) {
            XCTAssertTrue("\($0)".contains("has nothing to apply to"), "\($0)")
        }
        XCTAssertThrowsError(try put("q", base: 1, [id: "  "])) { XCTAssertTrue("\($0)".contains("is empty"), "\($0)") }
        XCTAssertThrowsError(try put("q", base: 1, ["11-none": "typo"])) {
            XCTAssertTrue("\($0)".contains("no proposal in this publish"), "\($0)")
        }
        // A conflict is not moved by a reason: it stays a conflict, and says so.
        XCTAssertThrowsError(try put("q", base: nil, [id: "not a take"])) {
            XCTAssertTrue("\($0)".contains("ghidra_type_propose"), "\($0)")
        }
        XCTAssertEqual(try store.libraryIndex().entries[id]?.version, 1)
    }

    func testAWriteSaysWhichEntryEachFunctionBecame() throws {
        let made = try store.putCodedEntries(module: first, rev: 1, by: "agent",
                                               proposals: [proposal("SetMem", plate: "p", base: nil)])
        let id = try XCTUnwrap(made.added.first?.id)
        XCTAssertEqual(made.became?.values.map(\.id), [id])
        XCTAssertEqual(made.became?.values.map(\.version), [1])
        // The same review again is the entry's, and says so.
        let again = try store.putCodedEntries(module: first, rev: 2, by: "agent",
                                                proposals: [proposal("SetMem", plate: "p", base: 1)])
        XCTAssertEqual(again.unchanged.map(\.id), [id])
        XCTAssertEqual(again.became, made.became)
        // One the registry does not take became nothing.
        let refused = try store.putCodedEntries(module: SHA256Digest(data: Data("b".utf8)), rev: 1, by: "agent",
                                                  proposals: [proposal("SetMem", plate: "q", base: nil)])
        XCTAssertEqual(refused.conflicts.map(\.id), [id])
        XCTAssertEqual(refused.became, [:])
    }

    func testAVariantJoiningWritesAHistoryRowNamingItsModule() throws {
        try store.putCodedEntries(module: first, rev: 1, by: "agent",
                                    proposals: [review("ReadSmn", body: body, constants: ["0x10196"])])
        let shaped = LibraryBody(size: body.size, full: body.full, specific: "fedcba9876543210")
        let joined = try store.putCodedEntries(module: second, rev: 1, by: "agent", proposals: [
            review("ReadSmn", body: shaped, constants: ["0x10199"], variantOf: body.key)])
        XCTAssertEqual(joined.variants?.map(\.module), [second])
        let row = try XCTUnwrap(try store.libraryHistory(id: body.key)?.versions.last)
        XCTAssertEqual(row.version, 1)
        XCTAssertEqual(row.source.module, second)
        XCTAssertEqual(row.reason, "the body \(shaped.key) joins the entry as a variant")
    }

    func testARegistryChangeNamesTheActingModuleInTheHistory() throws {
        let other = LibraryBody(size: body.size, full: body.full, specific: "fedcba9876543210")
        try store.putCodedEntries(module: first, rev: 1, by: "agent",
                                    proposals: [review("ReadSmn", body: body, constants: ["0x10196"])])
        try store.putCodedEntries(module: first, rev: 2, by: "agent", proposals: [
            review("ReadSmn", body: other, constants: ["0x10199"], variantOf: body.key)])
        func last() throws -> LibraryVersion { try XCTUnwrap(try store.libraryHistory(id: body.key)?.versions.last) }
        try store.changeLibrary(.init(action: .takeOut, id: body.key, body: other.key, reason: "not this code"),
                                by: "agent", changedFrom: second)
        XCTAssertEqual(try last().changedFrom, second)
        XCTAssertEqual(try last().source.module, first, "the review's author stays")
        try store.changeLibrary(.init(action: .restore, body: other.key, reason: "it was"), by: "agent", changedFrom: second)
        XCTAssertEqual(try last().changedFrom, second)
        let split = try store.changeLibrary(.init(action: .split, id: body.key, body: other.key, name: "ReadSmnOther",
                                                  reason: "two functions"), by: "agent", changedFrom: second)
        XCTAssertEqual(try last().changedFrom, second)
        let new = try XCTUnwrap(split.added.first?.id)
        XCTAssertEqual(try store.libraryHistory(id: new)?.versions.first?.changedFrom, second)
    }

    private func printed(_ c: String, base: Int?, address: String = "0x9A91116") -> LibraryProposal {
        var made = proposal("SetMem", plate: "p", address: address, base: base)
        var object = try! JSONSerialization.jsonObject(with: made.entry) as! [String: Any]
        object["function"] = ["name": "SetMem", "c": c, "name_reason": "offered"]
        made.entry = try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        return made
    }

    /// The module an entry's C came from prints it anew, and nothing moves but
    /// the text: not the version, not the function's other fields, and the
    /// version before it stays in the history.
    func testTheEntrysModulePrintsItsCAgainWithNoNewVersion() throws {
        let module = SHA256Digest(data: Data("a".utf8))
        let added = try store.putCodedEntries(module: module, rev: 1, by: "agent", proposals: [
            printed("/* WARNING: Unknown calling convention -- yet parameter storage is locked */\nif (Buffer == (void *)0x0 && H == (EFI_HANDLE)0x0) {\n}", base: nil)])
        let id = try XCTUnwrap(added.added.first?.id)
        let before = try XCTUnwrap(try store.libraryIndex().entries[id]?.entry)
        let new = printed("if (Buffer == NULL && H == NULL) {\n}", base: 1)

        let dry = try store.putCodedEntries(module: module, rev: 2, by: "agent", proposals: [new], dryRun: true)
        XCTAssertEqual(dry.updated.first?.changed, ["function"])
        XCTAssertEqual(try store.libraryIndex().entries[id]?.entry, before, "a dry run writes nothing")

        let again = try store.putCodedEntries(module: module, rev: 2, by: "agent", proposals: [new])
        XCTAssertEqual(again.updated.map(\.version), [1])
        XCTAssertEqual(again.updated.first?.changed, ["function"])
        let entry = try XCTUnwrap(try store.libraryIndex().entries[id])
        XCTAssertEqual(entry.version, 1)
        XCTAssertNotEqual(entry.entry, before)
        XCTAssertEqual(try store.libraryHistory(id: id)?.versions.map(\.entry).first, before)
        XCTAssertEqual(try store.libraryHistory(id: id)?.versions.map(\.version), [1, 1])

        let settled = try store.putCodedEntries(module: module, rev: 3, by: "agent", proposals: [new])
        XCTAssertEqual(settled.unchanged.map(\.version), [1], "printed once, it is the same")
        XCTAssertTrue(settled.updated.isEmpty)
    }

    /// Another module, another place, or text that differs by more than the
    /// printing leaves the entry's C as it is.
    func testOnlyItsModuleAndOnlyThePrintingChangeAnEntrysC() throws {
        let module = SHA256Digest(data: Data("a".utf8))
        let c = "if (Buffer == (void *)0x0) {\n}"
        let added = try store.putCodedEntries(module: module, rev: 1, by: "agent", proposals: [printed(c, base: nil)])
        let id = try XCTUnwrap(added.added.first?.id)
        let held = try XCTUnwrap(try store.libraryIndex().entries[id]?.entry)
        let cases: [(SHA256Digest, LibraryProposal)] = [
            (SHA256Digest(data: Data("b".utf8)), printed("if (Buffer == NULL) {\n}", base: 1)),
            (module, printed("if (Buffer == NULL) {\n}", base: 1, address: "0x9A91200")),
            (module, printed("if (Buffer != NULL) {\n}", base: 1)),
            (module, printed("if (Buffer == (void *)0x1) {\n}", base: 1))
        ]
        for (from, offered) in cases {
            let answer = try store.putCodedEntries(module: from, rev: 2, by: "agent", proposals: [offered])
            XCTAssertTrue(answer.updated.isEmpty, "\(offered.address)")
            XCTAssertEqual(try store.libraryIndex().entries[id]?.entry, held)
        }
    }

    /// A decompiler temporary named or typed is in no field of the review, only
    /// in the C. The entry's own module, written on since it bound the body,
    /// printing the body otherwise has changed what the entry says: a
    /// replacement, taken with a reason, as the next version. Kept back by the
    /// host because others hold the entry, another module's C, or the same
    /// function bound and clean, it is no change.
    func testTheEntrysModuleEditingItsBodyBelowTheFieldsIsAChange() throws {
        let module = SHA256Digest(data: Data("a".utf8))
        let added = try store.putCodedEntries(module: module, rev: 1, by: "agent", proposals: [
            printed("uVar1 = *(int *)(Base + -4);\nreturn uVar1;", base: nil)])
        let id = try XCTUnwrap(added.added.first?.id)
        let held = try XCTUnwrap(try store.libraryIndex().entries[id]?.entry)
        let edited = printed("IdtBase = *(EFI_PEI_SERVICES ***)(Base + -4);\nreturn IdtBase;", base: 1)

        let dry = try store.putCodedEntries(module: module, rev: 2, by: "agent", proposals: [edited], dryRun: true)
        XCTAssertTrue(dry.unchanged.isEmpty, "the edit is offered, not taken for the entry's own review")
        XCTAssertEqual(dry.conflicts.map(\.id), [id])
        XCTAssertEqual(dry.conflicts.first?.heldBy.module, module)
        XCTAssertTrue(dry.conflicts.first?.changed?.contains("function") == true)

        var clean = edited
        clean.linked = true
        let bound = try store.putCodedEntries(module: module, rev: 2, by: "agent", proposals: [clean], dryRun: true)
        XCTAssertEqual(bound.unchanged.map(\.id), [id], "bound and clean: nothing to say")
        XCTAssertEqual(bound.unchanged.first?.why?.hasPrefix("not edited since it was bound"), true)
        var shared = edited
        shared.keepsEntryBody = true
        let kept = try store.putCodedEntries(module: module, rev: 2, by: "agent", proposals: [shared])
        XCTAssertEqual(kept.unchanged.map(\.id), [id], "others hold it: the edit stays the module's, and nothing refuses")
        XCTAssertEqual(kept.unchanged.first?.why?.hasPrefix("kept in this module"), true)
        let other = try store.putCodedEntries(module: SHA256Digest(data: Data("b".utf8)), rev: 2, by: "agent",
                                                proposals: [edited], dryRun: true)
        XCTAssertEqual(other.unchanged.map(\.id), [id], "another module's C is its own printing")
        XCTAssertEqual(other.unchanged.first?.why?.hasPrefix("not this entry's source module"), true)
        XCTAssertEqual(try store.libraryIndex().entries[id]?.entry, held)

        let taken = try store.putCodedEntries(module: module, rev: 2, by: "agent", proposals: [edited],
                                                take: .all("the temporary is the IDT base"))
        XCTAssertEqual(taken.updated.map(\.version), [2])
        let entry = try XCTUnwrap(try store.libraryIndex().entries[id])
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: try store.object(entry.entry)) as? [String: Any])
        XCTAssertEqual((object["function"] as? [String: Any])?["c"] as? String,
                       "IdtBase = *(EFI_PEI_SERVICES ***)(Base + -4);\nreturn IdtBase;")
        let own = try store.putCodedEntries(module: module, rev: 3, by: "agent", proposals: [edited])
        XCTAssertEqual(own.unchanged.map(\.version), [2], "taken, it is the entry's own review")
        XCTAssertNil(own.unchanged.first?.why, "the entry's own review needs no reason")
    }

    func testAnotherModulesReviewIsAConflictTakenOnlyWithAReason() throws {
        try store.putCodedEntries(module: first, rev: 33, by: "agent", proposals: [proposal("SetMem")])
        let refused = try store.putCodedEntries(module: second, rev: 4, by: "agent",
                                                  proposals: [proposal("FillBytes")])
        XCTAssertEqual(refused.conflicts.count, 1)
        XCTAssertEqual(refused.conflicts.first?.name, "SetMem")
        XCTAssertEqual(refused.conflicts.first?.proposedName, "FillBytes")
        XCTAssertEqual(refused.conflicts.first?.heldBy.module, first)
        XCTAssertEqual(try store.libraryIndex().entries.count, 1, "one body, one entry")

        XCTAssertThrowsError(try store.putCodedEntries(module: second, rev: 4, by: "agent",
                                                         proposals: [proposal("FillBytes")], take: .all("")))
        let taken = try store.putCodedEntries(module: second, rev: 4, by: "agent",
                                                proposals: [proposal("FillBytes")],
                                                take: .all("the review of the Renoir module is the better one"))
        XCTAssertEqual(taken.updated.map(\.name), ["FillBytes"])
        let entry = try XCTUnwrap(try store.libraryIndex().entry(for: body)?.entry)
        XCTAssertEqual(entry.name, "FillBytes")
        XCTAssertEqual(entry.source.module, second)
        XCTAssertEqual(try store.libraryHistory(id: body.key)?.versions.last?.reason,
                       "the review of the Renoir module is the better one")
    }

    /// A publish decides entry by entry: those it names are taken, each with
    /// its own reason in the history, and the rest stay conflicts — one write,
    /// no second apply.
    func testAConflictIsTakenByNameAndTheRestStayConflicts() throws {
        let other = LibraryBody(size: 0x15, full: "aaaabbbbccccdddd", specific: "0123456789abcdef")
        try store.putCodedEntries(module: first, rev: 1, by: "agent", proposals: [
            proposal("SetMem"), proposal("CopyMem", body: other)
        ])
        let taken = try store.putCodedEntries(module: second, rev: 5, by: "agent", proposals: [
            proposal("SetMemRenoir", plate: "ours"), proposal("CopyMemRenoir", plate: "ours", body: other)
        ], take: .these([
            body.key: "the Renoir review types the descriptor",
            other.key: "the Renoir review names both locals"
        ]))
        XCTAssertEqual(Set(taken.updated.map(\.id)), [body.key, other.key])
        XCTAssertTrue(taken.conflicts.isEmpty)
        XCTAssertEqual(try store.libraryHistory(id: body.key)?.versions.last?.reason,
                       "the Renoir review types the descriptor")
        XCTAssertEqual(try store.libraryHistory(id: other.key)?.versions.last?.reason,
                       "the Renoir review names both locals")

        // A third module's review: one entry named, the other left as it was.
        let third = SHA256Digest(data: Data("PcdPeim".utf8))
        let partial = try store.putCodedEntries(module: third, rev: 2, by: "agent", proposals: [
            proposal("SetMemThird", plate: "third"), proposal("CopyMemThird", plate: "third", body: other)
        ], take: .these([body.key: "the third module's review is the typed one"]))
        XCTAssertEqual(partial.updated.map(\.id), [body.key])
        XCTAssertEqual(partial.conflicts.map(\.id), [other.key], "the entry not named keeps its own version")
        XCTAssertEqual(partial.conflicts.first?.heldBy.module, second)
        XCTAssertEqual(partial.conflicts.first?.version, 2)
    }

    /// A decision that names an entry this publish leaves alone — the same
    /// review, one already settled — is refused, not passed in silence; and a
    /// variant's conflict cannot be made the entry's review.
    func testATakeOfAnEntryThatIsNotInConflictIsRefused() throws {
        let other = LibraryBody(size: 0x15, full: "aaaabbbbccccdddd", specific: "0123456789abcdef")
        try store.putCodedEntries(module: first, rev: 1, by: "agent", proposals: [proposal("SetMem")])
        // The same review: unchanged, and naming it takes nothing.
        XCTAssertThrowsError(try store.putCodedEntries(module: second, rev: 1, by: "agent",
                                                         proposals: [proposal("SetMem")],
                                                         take: .these([body.key: "taken anyway"]))) {
            XCTAssertEqual("\($0)", "the entry \(self.body.key) is not in conflict in this publish: "
                + "SetMem is at version 1, and its review is the entry's own, at version 1")
        }

        // A variant's review is the entry's only when it is the same review:
        // a differing one cannot be made the entry's next version.
        try store.putCodedEntries(module: first, rev: 1, by: "agent",
                                    proposals: [review("ReadSmn", body: body, constants: ["0x10196"])],
                                    take: .these([body.key: "reviewed as ReadSmn"]))
        let variantConflict = try store.putCodedEntries(module: second, rev: 1, by: "agent", proposals: [
            review("ReadSmnOther", body: other, constants: ["0x10199"], variantOf: body.key)])
        XCTAssertEqual(variantConflict.conflicts.map(\.id), [body.key])
        XCTAssertThrowsError(try store.putCodedEntries(module: second, rev: 2, by: "agent", proposals: [
            review("ReadSmnOther", body: other, constants: ["0x10199"], variantOf: body.key)],
            take: .these([body.key: "the newer review wins"]))) {
            XCTAssertTrue("\($0)".contains("is the entry of another body"), "\($0)")
            XCTAssertTrue("\($0)".contains("ReadSmnOther at 0x9A90000"), "names the function: \($0)")
        }
    }

    /// A dry run answers what the write would do and writes nothing — no
    /// object, no index, no history — so a preview can be read before the
    /// publish decides.
    func testADryRunAnswersWhatTheWriteWouldAndWritesNothing() throws {
        try store.putCodedEntries(module: first, rev: 1, by: "agent", proposals: [proposal("SetMem")])
        let indexBefore = try store.libraryIndex()
        let historyBefore = try store.libraryHistory(id: body.key)
        let copy = LibraryBody(size: 0x10, full: "aaaabbbbccccdddd", specific: "0123456789abcdef")
        func offer() -> [LibraryProposal] {
            [proposal("SetMemRenoir", plate: "ours"),
             proposal("CopyMem", plate: "ours", body: copy),
             proposal("SetMemTyped", plate: "ours", body: LibraryBody(size: 0x30, full: "9999999999999999",
                                                                     specific: "aaaaaaaaaaaaaaaa"))]
        }
        let decision = LibraryTake.these([body.key: "the Renoir review types the length"])
        let dry = try store.putCodedEntries(module: second, rev: 2, by: "agent", proposals: offer(),
                                              take: decision, dryRun: true)
        XCTAssertEqual(dry.updated.map(\.id), [body.key])
        XCTAssertEqual(dry.added.count, 2)
        XCTAssertEqual(try store.libraryIndex(), indexBefore, "nothing was written")
        XCTAssertEqual(try store.libraryHistory(id: body.key), historyBefore)
        let untaken = try JSONSerialization.data(withJSONObject: ["name": "SetMemTyped", "kind": "edk2",
                                                                  "plate": "ours"], options: .sortedKeys)
        XCTAssertFalse(store.hasObject(SHA256Digest(data: untaken)), "a dry run stores no entry object")

        let wet = try store.putCodedEntries(module: second, rev: 2, by: "agent", proposals: offer(),
                                              take: decision)
        XCTAssertEqual(dry, wet, "the same answer, written or not")
        XCTAssertNotEqual(try store.libraryIndex(), indexBefore)
        XCTAssertEqual(try store.libraryHistory(id: body.key)?.versions.last?.reason,
                       "the Renoir review types the length")
    }

    /// A take names entries this publish offers: a typo, or an entry no body
    /// of this publish reaches, is refused rather than silently not taken —
    /// and so is an id with no reason.
    func testATakeOfAnEntryThePublishDoesNotOfferIsRefused() throws {
        try store.putCodedEntries(module: first, rev: 1, by: "agent", proposals: [proposal("SetMem")])
        XCTAssertThrowsError(try store.putCodedEntries(module: second, rev: 1, by: "agent",
                                                         proposals: [proposal("CopyMem")],
                                                         take: .these(["not-an-entry": "because"])))
        XCTAssertThrowsError(try store.putCodedEntries(module: second, rev: 1, by: "agent",
                                                         proposals: [proposal("CopyMem")],
                                                         take: .these([body.key: "  "])))
    }

    private func review(_ name: String, body: LibraryBody, constants: [String]?, variantOf: String? = nil,
                        codes: [String]? = nil) -> LibraryProposal {
        var entry: [String: Any] = ["schema": 1, "name": name, "kind": "amd", "plate": "AGESA IdsLib",
                                    "body": ["size": body.size, "full": body.full, "specific": body.specific]]
        entry["constants"] = constants
        let data = try! JSONSerialization.data(withJSONObject: entry, options: .sortedKeys)
        return LibraryProposal(body: body, name: name, kind: "amd", address: "0x9A90000", entry: data,
                               variantOf: variantOf, codes: codes)
    }

    /// A body applied as a variant joins its entry at the publish: one
    /// review, two bodies, the second with its assert codes — and the same
    /// review offered again from the variant's body is no change.
    func testAVariantJoinsItsEntry() throws {
        let other = LibraryBody(size: 0x15, full: body.full, specific: "fedcba9876543210")
        try store.putCodedEntries(module: first, rev: 1, by: "agent",
                                    proposals: [review("ReadSmn", body: body, constants: ["0x10196"])])
        let joined = try store.putCodedEntries(module: second, rev: 1, by: "agent", proposals: [
            review("ReadSmn", body: other, constants: ["0x10199"], variantOf: body.key, codes: ["0x10199"])])
        XCTAssertEqual(joined.variants?.map(\.id), [body.key])
        let index = try store.libraryIndex()
        XCTAssertEqual(index.entries.count, 1)
        XCTAssertEqual(index.entry(for: other)?.id, body.key)
        XCTAssertEqual(index.entries[body.key]?.variants.last?.codes, ["0x10199"])
        XCTAssertEqual(index.entries[body.key]?.version, 1, "a variant is not a new version")

        let again = try store.putCodedEntries(module: second, rev: 2, by: "agent", proposals: [
            review("ReadSmn", body: other, constants: ["0x10199"], variantOf: body.key, codes: ["0x10199"])])
        XCTAssertEqual(again.unchanged.map(\.id), [body.key])
        XCTAssertTrue(again.conflicts.isEmpty)
    }

    /// A variant whose review is not the entry's is a conflict, not a variant.
    func testAVariantWithAnotherReviewIsAConflict() throws {
        let other = LibraryBody(size: 0x15, full: body.full, specific: "fedcba9876543210")
        try store.putCodedEntries(module: first, rev: 1, by: "agent",
                                    proposals: [review("ReadSmn", body: body, constants: ["0x10196"])])
        let refused = try store.putCodedEntries(module: second, rev: 1, by: "agent", proposals: [
            review("ReadSmnOther", body: other, constants: ["0x10199"], variantOf: body.key)])
        XCTAssertEqual(refused.conflicts.map(\.proposedName), ["ReadSmnOther"])
        XCTAssertNil(try store.libraryIndex().entry(for: other))
    }

    /// The same review from a body of another shape — a function cut again
    /// after it took the entry — is other code: a conflict, not a variant.
    func testABodyOfAnotherShapeIsNotAVariant() throws {
        let cut = LibraryBody(size: 8, full: "5b1411038663e4ad", specific: "5b1411038663e4ad")
        try store.putCodedEntries(module: first, rev: 1, by: "agent",
                                    proposals: [review("ReadSmn", body: body, constants: ["0x10196"])])
        let refused = try store.putCodedEntries(module: first, rev: 2, by: "agent", proposals: [
            review("ReadSmn", body: cut, constants: ["0x10196"], variantOf: body.key)])
        XCTAssertEqual(refused.conflicts.map(\.id), [body.key])
        XCTAssertNil(refused.variants)
        XCTAssertNil(try store.libraryIndex().entry(for: cut))
    }

    /// The module that wrote an entry, the only one holding its body, cuts the
    /// function again — a block that was bytes decoded — and its author's
    /// correction takes the new body: the entry keeps its id, the old body
    /// goes, the next version names why (issue 3b9b96b0, ReadPTLen in DxeCore).
    /// Taken by another module, it is still refused.
    func testTheEntrysOnlyModuleGivesItItsBodyCutAgain() throws {
        let cut = LibraryBody(size: 0x6D, full: "d9f57332aa0e9128", specific: "47c4a7dafc0cbccb")
        try store.putCodedEntries(module: first, rev: 1, by: "agent",
                                    proposals: [review("ReadSmn", body: body, constants: ["0x10196"])])
        XCTAssertThrowsError(try store.putCodedEntries(module: second, rev: 1, by: "agent", proposals: [
            review("ReadSmn", body: cut, constants: ["0x10196"], variantOf: body.key)],
            take: .these([body.key: "not this module's entry"]))) {
            XCTAssertTrue("\($0)".contains("ghidra_library_apply") && !"\($0)".contains("replace"), "\($0)")
        }
        let taken = try store.putCodedEntries(module: first, rev: 2, by: "agent", proposals: [
            review("ReadSmn", body: cut, constants: ["0x10196"], variantOf: body.key)],
            take: .these([body.key: "taken from the module that wrote it"]))
        XCTAssertEqual(taken.updated.map(\.version), [2])
        XCTAssertTrue(taken.conflicts.isEmpty)
        let index = try store.libraryIndex()
        XCTAssertEqual(index.entry(for: cut)?.id, body.key, "the entry keeps its id")
        XCTAssertNil(index.bodies[body.key], "the old body is gone")
        XCTAssertEqual(index.entries[body.key]?.variants.map(\.body), [cut])
        XCTAssertEqual(index.entries[body.key]?.source.module, first)
        XCTAssertTrue(try store.libraryHistory(id: body.key)?.versions.last?.reason?
            .contains("its body cut again") == true)
    }

    /// An entry written before entries held their constants takes them from
    /// whichever module offers the same review of its body — the holder's
    /// change in all but name, with a reason the history keeps.
    func testTheConstantsCompleteAnEntryFromAnyModule() throws {
        try store.putCodedEntries(module: first, rev: 1, by: "agent",
                                    proposals: [review("ReadSmn", body: body, constants: nil)])
        let completed = try store.putCodedEntries(module: second, rev: 1, by: "agent",
                                                    proposals: [review("ReadSmn", body: body, constants: ["0x1"])])
        XCTAssertEqual(completed.updated.map(\.version), [2])
        XCTAssertEqual(try store.libraryHistory(id: body.key)?.versions.last?.reason, "the body's constants recorded")
        XCTAssertEqual(completed.updated.first?.module, second)
        XCTAssertEqual(try store.libraryHistory(id: body.key)?.versions.last?.changedFrom, second,
                       "`source` stays the review's author, so the row says who recorded it")
        let same = try store.putCodedEntries(module: first, rev: 2, by: "agent",
                                               proposals: [review("ReadSmn", body: body, constants: ["0x1"])])
        XCTAssertEqual(same.unchanged.count, 1)
    }


    /// An entry's review is read for what it lacks by the same words a
    /// function's gaps use — so the two can be compared before either is
    /// changed, without Ghidra.
    func testAnEntryReviewsGapsAreReadFromItsObject() throws {
        func entry(_ object: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        }
        let complete = try entry([
            "name": "SetMem", "plate": "EDK2 BaseMemoryLib",
            "return_type": "void", "comments": [["offset": "0x0", "kind": "eol", "text": "why"]],
            "params": [["ordinal": 0, "name": "Buffer", "type": "void *"]],
            "locals": [["storage": "Stack[0x4]:4", "first_use": "-0x1", "name": "Index", "type": "UINTN"]]
        ])
        XCTAssertEqual(LibraryEntryReview.gaps(of: complete), [])

        let thin = try entry([
            "name": "FUN_00001000", "plate": "",
            "return_type": "undefined8", "comments": [],
            "params": [["ordinal": 0, "name": "param_1", "type": "undefined4"],
                       ["ordinal": 1, "name": "Count", "type": "UINTN"]],
            "locals": [["storage": "Stack[0x8]:4", "first_use": "-0x1", "name": "local_8",
                        "type": "undefined4"]]
        ])
        XCTAssertEqual(LibraryEntryReview.gaps(of: thin), ["name", "plate", "comments", "params", "locals", "return"])

        // A register or a value split over registers is the decompiler's
        // piece, as `assess` reads it: not a gap a review left.
        let fragments = try entry([
            "name": "ReadSmn", "plate": "AGESA", "return_type": "UINT32", "comments": [["offset": "0x0"]],
            "params": [["name": "Address", "type": "UINT32"]],
            "locals": [["storage": "ECX:4", "first_use": "0x4", "name": "extraout_EDX", "type": "UINT32"],
                       ["storage": "EDX:4,EAX:4", "first_use": "0x8", "name": "uVar1", "type": "undefined8"],
                       ["storage": "HASH:5f75a4dce4:1", "first_use": "0x6", "name": "in_EAX", "type": "UINT32"]]
        ])
        XCTAssertEqual(LibraryEntryReview.gaps(of: fragments), [])

        let stack = try entry([
            "name": "ReadSmn", "plate": "AGESA", "return_type": "UINT32", "comments": [["offset": "0x0"]],
            "params": [["name": "Address", "type": "UINT32"]],
            "locals": [["storage": "Stack[-0x4]:4", "first_use": "-0x1", "name": "uVar1", "type": "UINT32"]]
        ])
        XCTAssertEqual(LibraryEntryReview.gaps(of: stack), ["locals"],
                       "a stack local the review never named is a gap")

        let placeholder = try entry([
            "name": "LibAmdIoWrite", "plate": "AGESA", "return_type": "void", "comments": [["offset": "0x0"]],
            "params": [["name": "Port", "type": "undefined4"], ["name": "Value", "type": "UINT8"]], "locals": []
        ])
        XCTAssertEqual(LibraryEntryReview.gaps(of: placeholder), ["params"],
                       "a parameter the review never typed")
        XCTAssertEqual(LibraryEntryReview.gaps(of: Data("not json".utf8)), [])
    }
    /// A published analysis' gaps by entry: what the review recorded, plus a
    /// placeholder return type, so a registry decision reads the same words
    /// the panel shows — and never the listing's unused stack slots.
    func testAnAnalysissGapsAreReadByEntry() throws {
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: Data("""
            {"script_version": 9, "ghidra": "12.1.2", "functions": [
              {"entry": "0x1000", "name": "SetMem", "signature": "void SetMem(void)",
               "review_gaps": ["plate"], "instructions": [{"address": "0x1000", "text": "RET"}]},
              {"entry": "0x2000", "name": "RShiftU64", "signature": "undefined8 RShiftU64(UINT64 A)",
               "instructions": [{"address": "0x2000", "text": "RET"}]}
            ]}
            """.utf8))
        let gaps = artifact.reviewGapsByEntry()
        XCTAssertEqual(gaps["0x1000"], ["plate"])
        XCTAssertEqual(gaps["0x2000"], ["return"], "an undefined return type is the decompiler's")
        XCTAssertNil(gaps["0x3000"])
    }

    func testABadBodyOrKindIsRefused() {
        let bad = LibraryBody(size: 0x15, full: "not-a-hash", specific: "0123456789abcdef")
        XCTAssertThrowsError(try store.putCodedEntries(module: first, rev: 1, by: nil,
                                                         proposals: [proposal("X", body: bad)]))
        XCTAssertThrowsError(try store.putCodedEntries(module: first, rev: 1, by: nil,
                                                         proposals: [proposal("X", kind: "arm")]))
    }

    func testCollectionKeepsEveryVersion() throws {
        try store.putCodedEntries(module: first, rev: 33, by: "agent", proposals: [proposal("SetMem")])
        try store.putCodedEntries(module: first, rev: 34, by: "agent",
                                    proposals: [proposal("SetMem", plate: "v2", base: 1)],
                                    take: .all("v2"))
        let versions = try XCTUnwrap(try store.libraryHistory(id: body.key)).versions.map(\.entry)
        _ = try store.collectGarbage(dryRun: false)
        for object in versions { XCTAssertTrue(store.hasObject(object)) }
    }

    func testAMirrorTakesTheServedIndex() throws {
        try store.putCodedEntries(module: first, rev: 33, by: "agent", proposals: [proposal("SetMem")])
        let served = try store.libraryIndex()
        let mirrorRoot = directory.appendingPathComponent("mirror", isDirectory: true)
        var mirror = try ContentStore(root: mirrorRoot)
        XCTAssertThrowsError(try mirror.mirrorLibrary(served), "a store of its own takes no index past the door")
        mirror.objectSource = { throw CodeAnalysisError.objectMissing($0.hex) }
        try mirror.mirrorLibrary(served)
        XCTAssertEqual(try mirror.libraryIndex(), served)
    }

    /// TOOL_CONTRACTS §18 W10: the same names `ExportCode.placeholder` takes for Ghidra's own.
    func testEveryFormOfGhidrasNameForAStackVariableIsAPlaceholder() {
        for name in ["local_88", "local_res10", "uStack_c4", "pUStack_b8", "auStack_28", "SStack_60", "apuStack_28", "aiStack_8", "Stack_10", "in_stack_00000008", "uStackX_14", "uStackY_30", "uStack0000000c", "uStack_18_00", "local_18_00",
                     "uStack0000000000000030"] {
            XCTAssertTrue(LibraryEntryReview.isPlaceholder(name), name)
        }
        for name in ["TaskStack_1", "IrqStack_0", "TopOfStack", "StackBase", "Stack_Pointer", "local_buffer", "Buffer_00"] {
            XCTAssertFalse(LibraryEntryReview.isPlaceholder(name), name)
        }
    }

    /// What the C still prints under a placeholder: locals and parameters, each
    /// once, with no word of a comment or a type taken for one; and no gap.
    func testTemporariesAreReadFromTheCAndAreNotAGap() throws {
        let c = "/* uVar9 */ undefined4 f(int param_1) { int uVar1; in_ECX = uVar1 + Named + param_1 + uVar1; }"
        func span(_ text: String, _ kind: String, from: Int = 0) -> [Any] {
            let units = Array(c.utf16), wanted = Array(text.utf16)
            let at = (from...(units.count - wanted.count)).first { Array(units[$0..<($0 + wanted.count)]) == wanted }!
            return [at, wanted.count, kind]
        }
        let spans: [[Any]] = [
            span("uVar9", "comment"), span("undefined4", "type"), span("param_1", "parameter"),
            span("uVar1", "local"), span("in_ECX", "local"), span("Named", "local"),
            span("uVar1", "local", from: c.utf16.count - 8)
        ]
        let function = try JSONSerialization.data(withJSONObject: [
            "script_version": 9, "program": ["image_base": "0x0"],
            "functions": [["entry": "0x10", "name": "F", "c": c, "c_spans": spans,
                           "review_level": "library", "review_gaps": [String](), "instructions": [[String: String]]()],
                          ["entry": "0x20", "name": "NoSpans", "c": "uVar1;", "instructions": [[String: String]]()]]
        ])
        let artifact = try JSONDecoder().decode(CodeArtifact.self, from: function)
        XCTAssertEqual(LibraryEntryReview.temporaries(in: artifact.functions[0]), ["param_1", "uVar1", "in_ECX"])
        XCTAssertEqual(LibraryEntryReview.temporaries(in: artifact.functions[1]), [], "no spans, nothing claimed")
        XCTAssertEqual(artifact.functions[0].reviewGaps, [])
    }

    /// EDK2 types revision 5: a byte constant printed as a character before
    /// prints as `FALSE`/`TRUE` or a number, and the entry's module reprints
    /// its C over it; any other change is still a review's.
    func testAByteConstantPrintedAsANumberIsTheSamePrinting() {
        let before = "if (Notify != '\\0') { Found = '\\x01'; Mask = '\\xff'; Space = ' '; }"
        let after = "if (Notify != FALSE) { Found = TRUE; Mask = 0xff; Space = 0x20; }"
        XCTAssertTrue(LibraryProposal.samePrinting(before, after))
        XCTAssertTrue(LibraryProposal.samePrinting("CoreFindProtocolEntry(Protocol,'\\0');", "CoreFindProtocolEntry(Protocol,0);"))
        XCTAssertFalse(LibraryProposal.samePrinting("if (Notify != '\\0')", "if (Notify == FALSE)"))
        XCTAssertFalse(LibraryProposal.samePrinting("Found = '\\x01';", "Found = FALSE;"))
        XCTAssertFalse(LibraryProposal.samePrinting("Mask = '\\xff';", "Mask = 0xfe;"))
    }

    /// A short callee entering in the same publish as its caller (issue
    /// 38a7f82b): the caller records the entry the short body becomes, not
    /// the key the owner gave it, and the same review published again is no
    /// conflict with its own name.
    func testACallerRecordsTheShortCalleeEnteringWithIt() throws {
        let short = LibraryBody(size: 2, full: "2be8c4f9dbf9273a", specific: "df6943945858f55c")
        let caller = LibraryBody(size: 9, full: "fb5c0bcf6c142b04", specific: "6dbb0eb516723ab9")
        func pair(linkedTo id: String?) -> [LibraryProposal] {
            var calling = proposal("NextDevicePathNode", body: caller, address: "0x8E60")
            calling.callees = [LibraryCallee(name: "ReadUnaligned16", body: short.key, entry: id)]
            var callee = proposal("ReadUnaligned16", body: short, address: "0x9474")
            callee.callees = []
            if let id { callee.basedOn = id; callee.linked = true }
            return [calling, callee]
        }
        let added = try store.putCodedEntries(module: first, rev: 3, by: "agent", proposals: pair(linkedTo: nil))
        XCTAssertEqual(Set(added.added.map(\.name)), ["NextDevicePathNode", "ReadUnaligned16"])
        let index = try store.libraryIndex()
        let calleeID = try XCTUnwrap(added.added.first { $0.name == "ReadUnaligned16" }?.id)
        XCTAssertNotEqual(calleeID, short.key, "a short body takes an identity of its own")
        XCTAssertEqual(index.entries[caller.key]?.variants.first?.callees, [calleeID])

        let again = try store.putCodedEntries(module: first, rev: 4, by: "agent", proposals: pair(linkedTo: calleeID),
                                                dryRun: true)
        XCTAssertNil(again.nameConflicts)
        XCTAssertEqual(Set(again.unchanged.map(\.name)), ["NextDevicePathNode", "ReadUnaligned16"])
    }

    /// Two short functions of one module with the same bytes, each a jump to
    /// another function and each bound to its own entry (issue ea8b2c8d,
    /// `PciSegmentRead16` and `PciSegmentRead32`): each joins the entry it was
    /// bound to, and none joins an entry that calls something else.
    func testTwoShortFunctionsOfTheSameBytesJoinEachItsOwnEntry() throws {
        let shape = "d7d76b374d44fa6e", ids = ["2-\(shape)-aaaaaaaaaaaaaaaa", "2-\(shape)-bbbbbbbbbbbbbbbb"]
        let calls = ["15-1111111111111111-1111111111111111", "15-2222222222222222-2222222222222222"]
        /// `JMP` to the function `callee` names, at `entry`.
        func code(_ entry: UInt64, _ callee: String) throws -> Data {
            let to = "0x\(String(entry + 5 + 0x100, radix: 16))"
            return try XCTUnwrap(LibraryCode.build(
                function: ["entry": "0x\(String(entry, radix: 16))", "instructions": [[
                    "address": "0x\(String(entry, radix: 16))", "bytes": "E9 00 01 00 00", "text": "JMP \(to)",
                    "references": [["to": to, "type": "UNCONDITIONAL_CALL"]]] as [String: Any]]],
                number: { _ in callee }, inImage: { _ in true }, label: { _ in nil }))
        }
        try store.changing("the two entries") { plan in
            var index = try plan.libraryIndex()
            for (number, id) in ids.enumerated() {
                let held = LibraryBody(size: 2, full: shape, specific: String(id.suffix(16)))
                index.entries[id] = LibraryIndexEntry(
                    version: 1, entry: try plan.putObject(Data("{\"name\":\"Read\(number)\"}".utf8)), name: "Read\(number)", kind: "edk2",
                    source: LibrarySource(module: second, address: "0x1000", rev: 1, by: "agent"),
                    variants: [LibraryVariant(body: held, module: second, code: try plan.putObject(try code(0x1000, calls[number])),
                                              callees: [calls[number]])])
                index.hold(held.key, by: id)
            }
            try plan.putLibraryIndex(index)
        }
        let body = LibraryBody(size: 2, full: "1e22e70fa7276d63", specific: "bcbd7fd2691ff97e")
        func bound(_ address: UInt64, to entry: Int, calling callee: Int) throws -> LibraryProposal {
            var made = LibraryProposal(body: body, name: "Read\(entry)", kind: "edk2", address: "0x\(String(address, radix: 16))",
                                       entry: Data("{}".utf8), basedOn: ids[entry], teachesBytesOnly: true)
            made.code = try code(address, calls[callee])
            return made
        }
        let result = try store.putLibraryEntries(module: first, rev: 2, by: "agent", proposals: [
            try bound(0x2368, to: 0, calling: 0), try bound(0x2370, to: 1, calling: 1)])
        XCTAssertEqual(result.variants?.map(\.id).sorted(), ids)
        let index = try store.libraryIndex()
        for (number, id) in ids.enumerated() {
            let joined = try XCTUnwrap(index.entries[id]?.variants.first { $0.body.key == body.key })
            XCTAssertEqual(LibraryCode.callees(code: try store.object(try XCTUnwrap(joined.code))), [calls[number]])
            XCTAssertEqual(try store.libraryHistory(id: id)?.versions.last?.source.address, ["0x2368", "0x2370"][number])
        }

        let other = LibraryBody(size: 2, full: "1e22e70fa7276d64", specific: "bcbd7fd2691ff97e")
        var wrong = try bound(0x2378, to: 0, calling: 1)
        wrong.body = other
        let refused = try store.putLibraryEntries(module: first, rev: 3, by: "agent", proposals: [wrong], dryRun: true)
        XCTAssertNil(refused.variants, "it calls another function than the entry does")
        XCTAssertNil(refused.nameConflicts, "nor is it a second entry of that name")
        XCTAssertNil(refused.notLibrary)
        XCTAssertTrue(refused.added.isEmpty)

        // Two functions of the same bytes bound to one entry: one variant.
        let twice = try [bound(0x2380, to: 0, calling: 0), bound(0x2388, to: 0, calling: 0)].map { made in
            var made = made
            made.body = other
            return made
        }
        let once = try store.putLibraryEntries(module: first, rev: 4, by: "agent", proposals: twice)
        XCTAssertEqual(once.variants?.map(\.id), [ids[0]])
        XCTAssertEqual(once.became?.keys.sorted(), ["0x2380", "0x2388"])
        XCTAssertEqual(try store.libraryIndex().entries[ids[0]]?.variants.filter { $0.body.key == other.key }.count, 1)
        XCTAssertEqual(try store.libraryHistory(id: ids[0])?.versions.filter { $0.source.rev == 4 }.count, 1)
    }

    /// A dry run names a new short entry by the id the publish gives it, so a
    /// reason taken from its answer is not refused as a typo (issue ba552538).
    func testADryRunNamesTheShortEntryThePublishMakes() throws {
        let short = LibraryBody(size: 2, full: "cd8c73a1813dd097", specific: "df6943945858f55c")
        let offered = [proposal("DevicePathType", body: short, address: "0xEB8C")]
        func put(dryRun: Bool, _ reasons: [String: String] = [:]) throws -> LibraryWriteResult {
            try store.putCodedEntries(module: first, rev: 3, by: "agent", proposals: offered,
                                        take: LibraryTake.none.with(entryReasons: reasons), dryRun: dryRun)
        }
        let id = try XCTUnwrap(put(dryRun: true).added.first?.id)
        XCTAssertEqual(try put(dryRun: true).added.first?.id, id)
        XCTAssertThrowsError(try put(dryRun: true, [id: "new"])) {
            XCTAssertTrue("\($0)".contains("adds it as a new entry"), "\($0)")
        }
        XCTAssertEqual(try put(dryRun: false).added.first?.id, id)
        // The same bytes at another address are another function, and another entry.
        let other = try store.putCodedEntries(module: first, rev: 3, by: "agent", proposals: [
            proposal("DevicePathSubType", body: short, address: "0xEB90")], dryRun: true)
        XCTAssertNotEqual(other.added.first?.id, id)
    }

    /// A caller recorded before issue 38a7f82b names its short callee by the
    /// owner's key: it is read, and re-pointed, as the entry that key became.
    func testAStaleShortCalleeIsReadAsTheEntryItBecame() throws {
        let short = LibraryBody(size: 2, full: "2be8c4f9dbf9273a", specific: "df6943945858f55c")
        let caller = LibraryBody(size: 9, full: "fb5c0bcf6c142b04", specific: "6dbb0eb516723ab9")
        var callee = proposal("ReadUnaligned16", body: short, address: "0x9474")
        callee.callees = []
        let calleeID = try XCTUnwrap(try store.putCodedEntries(module: first, rev: 3, by: "agent",
                                                                 proposals: [callee]).added.first?.id)
        var calling = proposal("NextDevicePathNode", body: caller, address: "0x8E60")
        calling.callees = [LibraryCallee(name: "ReadUnaligned16", body: short.key, entry: calleeID)]
        try store.putCodedEntries(module: first, rev: 3, by: "agent", proposals: [calling])
        // What the earlier publish wrote: the owner's key.
        var index = try store.libraryIndex()
        index.entries[caller.key]?.variants[0].callees = [short.key]
        index.entries[caller.key]?.variants[0].code = try store.putObject(Data(
            #"{"base":"0x8E60","instructions":[{"address":"0x8E60","references":[{"entry":"\#(calleeID)","to":"0x9474","type":"UNCONDITIONAL_CALL"}]}]}"#.utf8))
        try store.seedIndex(index)

        let preview = try store.putCodedEntries(module: first, rev: 4, by: "agent", proposals: [calling], dryRun: true)
        XCTAssertNil(preview.nameConflicts)
        XCTAssertEqual(preview.unchanged.map(\.name), ["NextDevicePathNode"])
        try store.putCodedEntries(module: first, rev: 4, by: "agent", proposals: [calling])
        XCTAssertEqual(try store.libraryIndex().entries[caller.key]?.variants.first?.callees, [calleeID])
    }

    /// A callee not linked yet when its caller entered was recorded by its
    /// bytes, which two entries hold: SetMem for a ZeroMem. The entry's code,
    /// written later, names the one it is (issue f2573d29). The caller is its
    /// entry's, no conflict with its own name, and the record is put right.
    func testACalleeRecordedAsItsTwinIsReadAsTheOneTheCodeNames() throws {
        let twin = LibraryBody(size: 4, full: "c11c9afe2fbaa619", specific: "e6776fce5ecf1661")
        let caller = LibraryBody(size: 12, full: "a06af3ebbd151d37", specific: "7e7b85a016838054")
        func calling(_ name: String, _ body: String, _ entry: String?) -> [LibraryCallee] {
            [LibraryCallee(name: name, body: body, entry: entry)]
        }
        let inner = [LibraryBody(size: 8, full: "af871061043ba23a", specific: "af871061043ba23a"),
                     LibraryBody(size: 13, full: "9e6a13c304774602", specific: "db05e503e8d224fc")]
        var setMem = proposal("SetMem", body: twin, address: "0xDA40")
        setMem.callees = calling("InternalMemSetMem", inner[0].key, inner[0].key)
        var zeroMem = proposal("ZeroMem", body: twin, address: "0x3400")
        zeroMem.callees = calling("InternalMemZeroMem", inner[1].key, inner[1].key)
        for (body, name) in zip(inner, ["InternalMemSetMem", "InternalMemZeroMem"]) {
            var leaf = proposal(name, body: body, address: "0x480")
            leaf.callees = []
            try store.putCodedEntries(module: first, rev: 1, by: "agent", proposals: [leaf])
        }
        try store.putCodedEntries(module: first, rev: 1, by: "agent", proposals: [setMem])
        let zeroID = try XCTUnwrap(try store.putCodedEntries(module: first, rev: 2, by: "agent",
                                                               proposals: [zeroMem]).added.first?.id)
        XCTAssertNotEqual(zeroID, twin.key)

        var pool = proposal("AllocateZeroPool", body: caller, address: "0xE9E4")
        // Today the bytes of two entries name neither, and the caller waits (§7.6).
        pool.callees = calling("ZeroMem", twin.key, nil)
        XCTAssertEqual(try store.putCodedEntries(module: first, rev: 12, by: "agent", proposals: [pool]).notLibrary?.map(\.why), ["callee"])
        pool.callees = calling("ZeroMem", twin.key, zeroID)
        try store.putCodedEntries(module: first, rev: 12, by: "agent", proposals: [pool])
        // What an earlier build recorded.
        var index = try store.libraryIndex()
        index.entries[caller.key]?.variants[0].callees = [twin.key]
        let code: [String: Any] = ["base": "0xE9E4", "instructions": [
            ["address": "0xEA05", "text": "CALL 0xD3F4",
             "references": [["entry": zeroID, "to": "0xD3F4", "type": "UNCONDITIONAL_CALL"]]]]]
        index.entries[caller.key]?.variants[0].code = try store.putObject(JSONSerialization.data(withJSONObject: code))
        try store.seedIndex(index)

        pool.callees = calling("ZeroMem", twin.key, zeroID)
        pool.basedOn = caller.key
        pool.linked = true
        let preview = try store.putCodedEntries(module: first, rev: 38, by: "agent", proposals: [pool], dryRun: true)
        XCTAssertNil(preview.nameConflicts)
        XCTAssertEqual(preview.unchanged.map(\.name), ["AllocateZeroPool"])
        try store.putCodedEntries(module: first, rev: 38, by: "agent", proposals: [pool])
        XCTAssertEqual(try store.libraryIndex().entries[caller.key]?.variants.first?.callees, [zeroID])

        // A function of the same bytes that calls SetMem is still another one.
        pool.callees = calling("SetMem", twin.key, twin.key)
        XCTAssertEqual(try store.putCodedEntries(module: first, rev: 38, by: "agent", proposals: [pool],
                                                   dryRun: true).nameConflicts?.count, 1)
    }
}
