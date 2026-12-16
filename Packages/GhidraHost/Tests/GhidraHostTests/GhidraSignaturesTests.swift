import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The contract of `ghidra_signature` (`Design/TOOL_CONTRACTS.md` §15, the cases
/// of §17): what is said is set, what is not said stays, a refusal leaves the
/// prototype as it was, and the answer holds it before and after. The 8051's
/// places are tried in `GhidraHostIte8051Tests`.
final class GhidraSignaturesTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var module: SHA256Digest!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_TYPE_MODULE"] else {
            throw XCTSkip("GHIDRA_TYPE_MODULE is not set")
        }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraSignatures-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                               idle: 300, holder: "GhidraSignaturesTests"),
                          writer: store)
        module = SHA256Digest(data: image)
        _ = try await host.createCached(module: image, name: "Module")
        try await host.take(module)
    }

    override func tearDown() async throws {
        if let host, let module { await host.stop(module) }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - Calls

    private func read(_ path: String) async throws -> [String: Any] {
        let data = try await host.read(module, path)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @discardableResult
    private func post(_ path: String, _ object: [String: Any]) async throws -> [String: Any] {
        let data = try await host.write(module, path, body: try JSONSerialization.data(withJSONObject: object))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private var entry = ""

    /// A function of the module that is no thunk and has code enough to hold locals.
    private func pick() async throws {
        for function in try await read("/v1/functions")["functions"] as? [[String: Any]] ?? []
        where function["thunk"] as? Bool != true && (function["size"] as? Int ?? 0) > 60 {
            entry = try XCTUnwrap(function["entry"] as? String)
            let text = try await read("/v1/function/\(entry)")["c"] as? String ?? ""
            if !text.isEmpty { return }
        }
        throw XCTSkip("no function to sign")
    }

    @discardableResult
    private func sign(_ signature: String, _ more: [String: Any] = [:]) async throws -> [String: Any] {
        try await post("/v1/set/signature",
                       ["address": entry, "signature": signature].merging(more) { $1 })
    }

    private func refused(_ signature: String, _ more: [String: Any] = [:], _ code: String, saying words: String,
                         file: StaticString = #filePath, line: UInt = #line) async throws {
        let before = try await state()
        do {
            let answer = try await sign(signature, more)
            XCTFail("not refused: \(answer)", file: file, line: line)
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.code, code, "\(error)", file: file, line: line)
            XCTAssertTrue("\(error)".contains(words), "\(error)", file: file, line: line)
        }
        let after = try await state()
        XCTAssertEqual(after, before, "a refusal changed something", file: file, line: line)
    }

    /// The prototype and the number of writes, as a reader sees them.
    private func state() async throws -> String {
        let function = try await read("/v1/function/\(entry)")
        let writes = try await read("/v1/hello")["writes"] as? Int ?? -1
        return "\(writes) \(function["signature"] ?? "") \(function["calling_convention"] ?? "") \(places(function))"
    }

    private func places(_ prototype: Any?) -> [String] {
        ((prototype as? [String: Any])?["parameters"] as? [[String: Any]] ?? []).compactMap { $0["storage"] as? String }
    }

    private func part(_ answer: [String: Any], _ name: String, _ side: String = "after") -> Any? {
        (answer[side] as? [String: Any])?[name]
    }

    // MARK: - What is said, and what stays

    func testTheAnswerHoldsThePrototypeBeforeAndAfter() async throws {
        try await pick()
        try await sign("UINT32 __cdecl First(UINT32 One)")
        let answer = try await sign("VOID * __cdecl Second(UINT32 One, UINT16 Two)")
        XCTAssertEqual(part(answer, "name", "before") as? String, "First", "\(answer)")
        XCTAssertEqual(part(answer, "name") as? String, "Second", "\(answer)")
        XCTAssertEqual(places(answer["before"]).count, 1)
        XCTAssertEqual(places(answer["after"]).count, 2)
        XCTAssertEqual(part(answer, "return_type") as? String, "void *", "\(answer)")
        XCTAssertEqual(Set((answer["before"] as? [String: Any] ?? [:]).keys), Set((answer["after"] as? [String: Any] ?? [:]).keys))
    }

    func testTheSameSignatureAgainWritesNothing() async throws {
        try await pick()
        let text = "EFI_STATUS EFIAPI Same(IN CONST EFI_PEI_SERVICES **PeiServices, UINT64 Wide, UINT8 Last)"
        try await sign(text)
        let before = try await state()
        let again = try await sign(text)
        XCTAssertEqual(again["unchanged"] as? Bool, true, "\(again)")
        let after = try await state()
        XCTAssertEqual(after, before)
    }

    func testWhatACallDoesNotSayStays() async throws {
        try await pick()
        try await sign("UINT32 __fastcall Kept(UINT32 One)", ["unaffected": ["edx"], "no_return": true])
        let answer = try await sign("UINT32 Kept(UINT32 Renamed)")
        XCTAssertEqual(part(answer, "calling_convention") as? String, "__fastcall_keeps_EDX", "\(answer)")
        XCTAssertEqual(part(answer, "unaffected") as? [String], ["EDX"], "\(answer)")
        XCTAssertEqual(part(answer, "no_return") as? Bool, true, "\(answer)")
        // Another convention said: the registers kept were not said, so they stay.
        let other = try await sign("UINT32 EFIAPI Kept(UINT32 Renamed)", ["no_return": false])
        XCTAssertEqual(part(other, "calling_convention") as? String, "__cdecl_keeps_EDX", "\(other)")
        XCTAssertEqual(part(other, "no_return") as? Bool, false, "\(other)")
    }

    func testPlacesGivenByHandStayWhileTheShapeDoes() async throws {
        try await pick()
        let given = try await sign("UINT32 Placed(UINT32 One, UINT32 Two)", ["storage": ["ECX:4", "Stack[0x4]:4"]])
        XCTAssertEqual(places(given["after"]), ["ECX:4", "Stack[0x4]:4"], "\(given)")
        let same = try await sign("VOID * Placed(VOID *Pointer, UINT32 Count)")
        XCTAssertEqual(places(same["after"]), ["ECX:4", "Stack[0x4]:4"], "\(same)")
        XCTAssertNil(same["storage_reset"], "\(same)")
        let shaped = try await sign("VOID * Placed(VOID *Pointer, UINT32 Count, UINT32 More)")
        XCTAssertEqual(places(shaped["after"]), ["Stack[0x4]:4", "Stack[0x8]:4", "Stack[0xc]:4"], "\(shaped)")
        XCTAssertEqual(shaped["storage_reset"] as? [String], ["parameters"], "\(shaped)")
        let said = try await sign("VOID * __stdcall Placed(VOID *Pointer, UINT32 Count)", ["storage": ["EDX:4", "ECX:4"]])
        XCTAssertTrue((said["convention_dropped"] as? String ?? "").contains("__stdcall"), "\(said)")
        // The result alone by hand: the parameters are still the rule's.
        let result = try await sign("UINT32 Placed(UINT32 One)", ["return_storage": "EDX:4"])
        XCTAssertEqual(part(result, "return_storage") as? String, "EDX:4", "\(result)")
        XCTAssertEqual(places(result["after"]), ["Stack[0x4]:4"], "\(result)")
        let kept = try await sign("UINT32 Placed(UINT32 One, UINT32 Two)")
        XCTAssertEqual(part(kept, "return_storage") as? String, "EDX:4", "\(kept)")
    }

    /// §2.3, F7: signing a thunk is a write on its target, also where the target
    /// is a link to a registry entry.
    func testSigningAThunkEditsItsLinkedTarget() async throws {
        let functions = try await post("/v1/export", [:])["functions"] as? [[String: Any]] ?? []
        let thunk = try XCTUnwrap(functions.first { $0["thunk"] as? Bool == true }?["entry"] as? String)
        entry = thunk
        let first = try await sign("UINT32 ThunkName(UINT32 One)")
        let target = try XCTUnwrap((first["thunk_of"] as? [String: Any])?["entry"] as? String, "\(first)")
        entry = target
        try await sign("UINT32 TargetName(UINT32 One)", ["reason": "the test's"])
        try await post("/v1/set/comment", ["address": target, "kind": "plate", "text": "The target of a thunk."])
        _ = try await host.library(module, .init(action: .candidate, candidates: [.init(address: target, kind: "edk2")]))
        _ = try await host.publish(module, by: "agent")
        func state() async throws -> String? {
            (try await read("/v1/function/\(target)")["library_entry"] as? [String: Any])?["state"] as? String
        }
        var now = try await state()
        XCTAssertEqual(now, "entry", "the target is a link now")
        entry = thunk
        try await sign("UINT32 ThunkName(UINT32 Renamed)")
        now = try await state()
        XCTAssertEqual(now, "edited")
    }

    // MARK: - Refusals

    func testEachRefusalHasItsCodeAndChangesNothing() async throws {
        try await pick()
        try await sign("UINT32 __cdecl Refused(UINT32 One)")
        let two = "UINT32 Refused(UINT32 One, UINT32 Two)"
        try await refused(two, ["storage": ["ECX:4"]], "wrong_storage", saying: "One, Two")
        try await refused(two, ["storage": ["ECX:4", "DL:1"]], "wrong_storage", saying: "Two")
        try await refused(two, ["storage": ["ECX:4", "CX:2,DX:2"]], "wrong_storage", saying: "also that of One")
        try await refused(two, ["storage": ["ECX:4", "NOPE:4"]], "wrong_storage", saying: "NOPE")
        try await refused(two, ["return_storage": "AL:1"], "wrong_storage", saying: "the result")
        try await refused("UINT32 Refused(NoSuchType One)", [:], "invalid", saying: "NoSuchType")
        try await refused("UINT32 Refused(UINT8 xdata *One)", [:], "no_such_memory", saying: "xdata")
        try await refused("UINT32", [:], "invalid", saying: "names no function")
    }

    func testAParameterTakesNoNameALocalHolds() async throws {
        try await pick()
        let function = try await read("/v1/function/\(entry)")
        let local = try XCTUnwrap((function["locals"] as? [[String: Any]])?
            .first { ($0["storage"] as? String ?? "").hasPrefix("Stack") || $0["first_use"] != nil })
        var body: [String: Any] = ["function": entry, "storage": try XCTUnwrap(local["storage"]), "name": "HeldName"]
        if let use = local["first_use"] { body["first_use"] = use }
        try await post("/v1/rename/variable", body)
        try await refused("UINT32 Taken(UINT32 HeldName)", [:], "name_taken", saying: "HeldName")
    }
}
