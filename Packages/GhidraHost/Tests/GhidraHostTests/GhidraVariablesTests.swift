import CodeAnalysis
import Foundation
import XCTest
@testable import GhidraHost

/// The contract of `ghidra_rename_variable` and `ghidra_function_locals_reset`
/// (`Design/TOOL_CONTRACTS.md` §14, the cases of §17): a place of every kind is
/// answered with the same fields, what gives way is decided before the write,
/// and a refusal says by its code what it is and leaves everything as it was.
/// Each test makes its own project from `GHIDRA_TYPE_MODULE`.
final class GhidraVariablesTests: XCTestCase {
    private var directory: URL!
    private var host: GhidraHost!
    private var module: SHA256Digest!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["GHIDRA_TYPE_MODULE"] else {
            throw XCTSkip("GHIDRA_TYPE_MODULE is not set")
        }
        let image = try Data(contentsOf: URL(fileURLWithPath: path))
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhidraVariables-\(UUID().uuidString)", isDirectory: true)
        let store = try ContentStore(root: directory.appendingPathComponent("store"))
        host = GhidraHost(configuration: .init(projectsRoot: directory.appendingPathComponent("projects"),
                                               idle: 300, holder: "GhidraVariablesTests"),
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

    @discardableResult
    private func name(_ object: [String: Any]) async throws -> [String: Any] {
        try await post("/v1/rename/variable", object)
    }

    /// A refusal by its code, and nothing written by it.
    private func refused(_ object: [String: Any], _ code: String, path: String = "/v1/rename/variable",
                         saying words: String? = nil, file: StaticString = #filePath, line: UInt = #line) async throws {
        let before = try await writes()
        do {
            let answer = try await post(path, object)
            XCTFail("not refused: \(answer)", file: file, line: line)
        } catch let error as GhidraHostError {
            XCTAssertEqual(error.code, code, "\(error)", file: file, line: line)
            if let words { XCTAssertTrue("\(error)".contains(words), "\(error)", file: file, line: line) }
        }
        let after = try await writes()
        XCTAssertEqual(after, before, "a refused write counts as one", file: file, line: line)
    }

    private func writes() async throws -> Int {
        let hello = try await read("/v1/hello")
        return try XCTUnwrap(hello["writes"] as? Int)
    }

    // MARK: - What the module has

    private struct Local {
        let name: String, storage: String, firstUse: String?
        var size: Int { Int(storage.split(separator: ":").last ?? "") ?? 0 }
        /// The frame offset of a slot.
        var offset: Int? {
            guard storage.hasPrefix("Stack[-0x"), let end = storage.firstIndex(of: "]") else { return nil }
            return Int(storage[storage.index(storage.startIndex, offsetBy: 9)..<end], radix: 16).map { -$0 }
        }
        var place: [String: Any] {
            var place: [String: Any] = ["storage": storage]
            if let firstUse { place["first_use"] = firstUse }
            return place
        }
    }

    private func entries() async throws -> [String] {
        (try await read("/v1/functions")["functions"] as? [[String: Any]] ?? [])
            .filter { $0["thunk"] as? Bool != true }.compactMap { $0["entry"] as? String }
    }

    private func locals(_ entry: String) async throws -> [Local] {
        (try await read("/v1/function/\(entry)")["locals"] as? [[String: Any]] ?? []).compactMap { row in
            guard let name = row["name"] as? String, let storage = row["storage"] as? String else { return nil }
            return Local(name: name, storage: storage, firstUse: row["first_use"] as? String)
        }
    }

    /// The first function where a local of the kind takes the name.
    private func firstNamed(_ name: String, where fits: (Local) -> Bool) async throws
        -> (entry: String, local: Local, answer: [String: Any]) {
        for entry in try await entries() {
            for local in try await locals(entry) where fits(local) {
                let body = local.place.merging(["function": entry, "name": name]) { $1 }
                if let answer = try? await self.name(body) { return (entry, local, answer) }
            }
        }
        throw XCTSkip("no such local here")
    }

    /// A function with slots that follow one another on the frame, all named.
    private func namedSlots() async throws -> (entry: String, slots: [Local]) {
        for entry in try await entries() {
            let slots = try await locals(entry).filter { $0.offset != nil && $0.firstUse == nil }
                .sorted { $0.offset! < $1.offset! }
            guard slots.count >= 3, slots.last!.size > 1 else { continue }
            var apart = true
            for (a, b) in zip(slots, slots.dropFirst()) where a.offset! + a.size > b.offset! { apart = false }
            guard apart else { continue }
            var all = true
            for (index, slot) in slots.enumerated() where all {
                let answer = try? await name(["function": entry, "storage": slot.storage, "name": "ProbeSlot\(index)"])
                all = answer?["storage"] as? String == slot.storage
            }
            if all { return (entry, slots) }
        }
        throw XCTSkip("no function with three slots apart")
    }

    private func checkFields(_ answer: [String: Any], place: String, name: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(answer["place"] as? String, place, "\(answer)", file: file, line: line)
        XCTAssertEqual(answer["name"] as? String, name, "\(answer)", file: file, line: line)
        XCTAssertEqual(answer["shown"] as? Bool, place != "leftover", "\(answer)", file: file, line: line)
        for key in ["function", "storage", "type"] {
            XCTAssertNotNil(answer[key] as? String, "\(key): \(answer)", file: file, line: line)
        }
    }

    // MARK: - Places

    func testEveryKindOfPlaceIsAnsweredWithTheSameFields() async throws {
        let register = try await firstNamed("ProbeRegister") {
            $0.firstUse != nil && !$0.storage.hasPrefix("Stack") && !$0.storage.hasPrefix("HASH")
                && !$0.storage.hasPrefix("unique")
        }
        checkFields(register.answer, place: "register", name: "ProbeRegister")
        let slot = try await firstNamed("ProbeSlot") { $0.offset != nil && $0.firstUse == nil }
        checkFields(slot.answer, place: "slot", name: "ProbeSlot")
        let value = try await firstNamed("ProbeValue") { $0.storage.hasPrefix("HASH") && $0.firstUse != nil }
        checkFields(value.answer, place: "value", name: "ProbeValue")
        let whole = try await name(["function": slot.entry, "storage": slot.local.storage, "shared": true,
                                    "name": "ProbeWhole"])
        checkFields(whole, place: "storage", name: "ProbeWhole")
        for entry in try await entries() {
            let parameters = try await read("/v1/function/\(entry)")["parameters"] as? [[String: Any]] ?? []
            guard !parameters.isEmpty, let answer = try? await name(["function": entry, "ordinal": 0, "name": "ProbeParameter"])
            else { continue }
            checkFields(answer, place: "parameter", name: "ProbeParameter")
            break
        }
    }

    func testAPlaceThatIsNotThereIsRefusedByItsCode() async throws {
        let register = try await firstNamed("ProbeRegister") {
            $0.firstUse != nil && !$0.storage.hasPrefix("Stack") && !$0.storage.hasPrefix("HASH")
                && !$0.storage.hasPrefix("unique")
        }
        let entry = register.entry
        try await refused(["function": entry, "storage": register.local.storage, "first_use": "0x1", "name": "Wrong"],
                          "no_variable", saying: "ProbeRegister")
        try await refused(["function": entry, "storage": "Stack[-0x7ffe]:4", "name": "Wrong"], "no_variable",
                          saying: "holds nothing now")
        try await refused(["function": entry, "ordinal": 40, "name": "Wrong"], "no_variable")
        try await refused(["function": entry, "storage": "HASH:5f0000000:4", "shared": true, "name": "Wrong"],
                          "not_nameable")
        // Several locals in one register, and no first use to tell them apart.
        for entry in try await entries() {
            let count = Dictionary(grouping: try await locals(entry).filter { $0.firstUse != nil }, by: \.storage)
            guard let storage = count.first(where: { $0.value.count > 1 && !$0.key.hasPrefix("HASH") })?.key else { continue }
            try await refused(["function": entry, "storage": storage, "name": "Wrong"], "ambiguous", saying: "first_use")
            return
        }
    }

    // MARK: - What gives way

    func testASlotTakesInEverySlotInsideItAndNoOther() async throws {
        let (entry, slots) = try await namedSlots()
        let first = slots[0], last = slots[slots.count - 1]
        let place: [String: Any] = ["function": entry, "storage": first.storage]
        func typed(_ type: String) -> [String: Any] { place.merging(["type": type]) { $1 } }
        // Over a slot's edge, and down to the return address: refused, and every name stays.
        try await refused(typed("UINT8[\(last.offset! + 1 - first.offset!)]"), "overlap",
                          saying: "ProbeSlot\(slots.count - 1)")
        try await refused(typed("UINT8[\(1 - first.offset!)]"), "overlap", saying: "return address")
        var names = Set(try await locals(entry).map(\.name))
        for index in slots.indices { XCTAssertTrue(names.contains("ProbeSlot\(index)"), "\(names)") }
        // Up to the edge of the last: all the others went into it, and the last stayed.
        let grown = try await name(typed("UINT8[\(last.offset! - first.offset!)]"))
        let removed = (grown["locals_removed"] as? [[String: Any]] ?? []).filter { $0["named"] as? Bool == true }
        XCTAssertEqual(Set(removed.compactMap { $0["name"] as? String }),
                       Set(slots.indices.dropFirst().dropLast().map { "ProbeSlot\($0)" }), "\(grown)")
        XCTAssertTrue(removed.allSatisfy { $0["why"] as? String == "inside" && $0["first_use"] != nil && $0["type"] != nil },
                      "\(grown)")
        XCTAssertEqual(grown["name"] as? String, "ProbeSlot0", "a type alone keeps the name")
        // The last is still the function's; where the C drops its value, the answer says so.
        names = Set(try await locals(entry).map(\.name))
        let hidden = (grown["locals_hidden"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertNotEqual(names.contains("ProbeSlot\(slots.count - 1)"), hidden.contains("ProbeSlot\(slots.count - 1)"),
                          "\(names) \(grown)")
        // The same again writes nothing.
        let before = try await writes()
        let again = try await name(["function": entry, "storage": try XCTUnwrap(grown["storage"] as? String),
                                    "name": "ProbeSlot0", "type": "UINT8[\(last.offset! - first.offset!)]"])
        XCTAssertEqual(again["unchanged"] as? Bool, true, "\(again)")
        let after = try await writes()
        XCTAssertEqual(after, before)
        // Made smaller, it takes nothing with it.
        let smaller = try await name(["function": entry, "storage": try XCTUnwrap(grown["storage"] as? String),
                                      "type": "UINT8[\(first.size)]"])
        XCTAssertNil((smaller["locals_removed"] as? [[String: Any]])?.first { $0["named"] as? Bool == true }, "\(smaller)")
    }

    func testAnItemThatTakesInTheSlotOfALaterOneSaysSo() async throws {
        let (entry, slots) = try await namedSlots()
        let first = slots[0], last = slots[slots.count - 1]
        let answer = try await post("/v1/rename/variables", ["items": [
            ["function": entry, "storage": first.storage, "type": "UINT8[\(last.offset! + last.size - first.offset!)]"],
            ["function": entry, "storage": last.storage, "name": "ProbeLate"]
        ]])
        let rows = try XCTUnwrap(answer["items"] as? [[String: Any]])
        XCTAssertEqual(rows[0]["ok"] as? Bool, true, "\(rows[0])")
        XCTAssertEqual(rows[1]["ok"] as? Bool, false, "\(rows[1])")
        XCTAssertEqual(rows[1]["code"] as? String, "no_variable", "\(rows[1])")
        XCTAssertTrue((rows[1]["error"] as? String ?? "").contains("part of ProbeSlot0"), "\(rows[1])")
    }

    func testAValueAndAWholeStorageKeepTheirSize() async throws {
        let value = try await firstNamed("ProbeValue") { $0.storage.hasPrefix("HASH") && $0.firstUse != nil }
        let storage = try XCTUnwrap(value.answer["storage"] as? String)
        var place: [String: Any] = ["function": value.entry, "storage": storage, "type": "UINT8[\(value.local.size + 1)]"]
        if let first = value.answer["first_use"] as? String { place["first_use"] = first }
        try await refused(place, "wrong_size")
        let slot = try await firstNamed("ProbeSlot") { $0.offset != nil && $0.firstUse == nil }
        try await refused(["function": slot.entry, "storage": slot.local.storage, "shared": true, "name": "ProbeWhole",
                           "type": "UINT8[\(slot.local.size + 1)]"], "wrong_size")
    }

    // MARK: - Letting locals go

    func testAResetTakesOffTheNamedOnesOrNothing() async throws {
        let (entry, slots) = try await namedSlots()
        try await refused(["address": entry, "names": ["ProbeSlot0", "NotThere"]], "no_variable",
                          path: "/v1/clear/locals", saying: "NotThere")
        var names = Set(try await locals(entry).map(\.name))
        XCTAssertTrue(names.contains("ProbeSlot0"), "\(names)")
        let answer = try await post("/v1/clear/locals", ["address": entry, "names": ["ProbeSlot0"]])
        let row = try XCTUnwrap((answer["locals_removed"] as? [[String: Any]])?.first, "\(answer)")
        XCTAssertEqual(row["name"] as? String, "ProbeSlot0")
        XCTAssertEqual(row["storage"] as? String, slots[0].storage)
        XCTAssertEqual(row["named"] as? Bool, true)
        XCTAssertEqual(answer["decompiles"] as? Bool, true, "\(answer)")
        names = Set(try await locals(entry).map(\.name))
        XCTAssertFalse(names.contains("ProbeSlot0"), "\(names)")
        XCTAssertTrue(names.contains("ProbeSlot1"), "\(names)")
    }
}
